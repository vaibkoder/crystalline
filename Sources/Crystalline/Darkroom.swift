import CoreImage
import Foundation
import CrystallineCore
import Metal
import simd

/// Runs the open photo through the engine off the main thread. A change first shows
/// a grain-free proof, then crystals fill in, starting where the user is looking.
final class Darkroom: ObservableObject {
    @Published private(set) var progress: Double = 1
    @Published private(set) var status = ""
    @Published private(set) var error: String?
    @Published private(set) var imageSize = CGSize.zero
    /// Called on the main thread when there is something new to draw.
    var onFrame: (() -> Void)?

    struct Frame { var print: MTLTexture; var scene: MTLTexture; var gain: Double; var original: Originals.Key }

    /// The undeveloped photo, made beside the print so comparing is instant.
    let originals = Originals()

    private struct Job { var url: URL; var settings: DevelopSettings }
    private let queue = DispatchQueue(label: "crystalline.darkroom", qos: .userInitiated)
    private let lock = NSLock()
    private var generation = 0
    private var focus = SIMD2(0.5, 0.5)
    private var visible = 1.0
    private var frameValue: Frame?
    private var pausedValue = false

    // Touched only on `queue`.
    private var engine: FilmEngine?
    private var loader: PhotoLoader?
    private var sceneKey: DevelopSettings?, negativeKey: DevelopSettings?
    private var pending: [Block] = [], total = 0, count = 0.0, started = Date()

    var frame: Frame? { lock.withLock { frameValue } }

    func look(at point: SIMD2<Double>, visible fraction: Double) {
        lock.withLock { focus = point; visible = fraction }
    }

    func setPaused(_ p: Bool, url: URL?, settings: DevelopSettings) {
        lock.withLock { pausedValue = p }
        if let url { develop(url, settings) }
    }

    func clear() {
        let g = bump()
        queue.async { [self] in
            guard current(g) else { return }
            engine = nil; loader = nil; sceneKey = nil; negativeKey = nil; pending = []
            lock.withLock { frameValue = nil }
            report { $0.progress = 1; $0.status = ""; $0.error = nil; $0.imageSize = .zero; $0.onFrame?() }
        }
    }

    func develop(_ url: URL, _ settings: DevelopSettings) {
        let g = bump()
        queue.async { [self] in
            guard current(g) else { return }
            do { try run(Job(url: url, settings: settings), g) } catch {
                sceneKey = nil; negativeKey = nil; pending = []
                let message = error.localizedDescription
                report { $0.error = message; $0.progress = 1; $0.status = "" }
            }
        }
    }

    private func bump() -> Int { lock.withLock { generation += 1; return generation } }
    private func current(_ g: Int) -> Bool { lock.withLock { generation == g } }
    private func report(_ f: @escaping (Darkroom) -> Void) { DispatchQueue.main.async { f(self) } }

    private func publish(_ e: FilmEngine, _ key: Originals.Key) {
        guard let p = e.print, let s = e.scene else { return }
        lock.withLock { frameValue = Frame(print: p, scene: s, gain: e.sceneGain, original: key) }
        let size = CGSize(width: e.size.width, height: e.size.height)
        report { if $0.imageSize != size { $0.imageSize = size }; $0.onFrame?() }
    }

    private func run(_ job: Job, _ g: Int) throws {
        let engine = try self.engine ?? FilmEngine(gpu: GPU.shared.get())
        self.engine = engine
        let s = job.settings, key = Originals.Key(job.url, s)
        report { $0.error = nil }

        if loader?.url != job.url {
            report { $0.status = "Reading \(job.url.lastPathComponent)…" }
            loader = nil; sceneKey = nil
            loader = try PhotoLoader(url: job.url)
        }
        if sceneKey != s.sceneKey {
            negativeKey = nil; sceneKey = nil
            let scene = try loader!.scene(s)
            guard current(g) else { return }
            try engine.load(scene)
            sceneKey = s.sceneKey
        }
        var fresh = false
        if negativeKey != s.negativeKey {
            negativeKey = nil
            try engine.expose(s)
            negativeKey = s.negativeKey
            pending = engine.blocks(focus: SIMD2(0.5, 0.5)); total = pending.count
            count = engine.crystalCount(s); fresh = true; started = Date()
        }
        try engine.makePrint(s)
        publish(engine, key)
        reportProgress()
        if pending.isEmpty { return }

        // Let sliders settle before spending seconds on crystals, unless only a small area shows.
        if fresh, lock.withLock({ visible }) > 0.3 {
            for _ in 0..<12 { usleep(25_000); if !current(g) { return } }
        }
        var lastMips = Date(), dirty = false
        while !pending.isEmpty {
            if !current(g) { break }
            if lock.withLock({ pausedValue }) { break }
            let f = lock.withLock { focus }
            let fx = f.x * Double(engine.size.width), fy = f.y * Double(engine.size.height)
            let i = pending.indices.min { distance(pending[$0], fx, fy) < distance(pending[$1], fx, fy) }!
            let b = pending[i]
            try engine.develop(b)
            pending.remove(at: i)
            let flush = Date().timeIntervalSince(lastMips) > 0.12 || pending.isEmpty
            try engine.makePrint(s, block: b, mips: flush)
            dirty = !flush
            if flush { lastMips = Date(); publish(engine, key); reportProgress() }
        }
        if dirty { try engine.makePrint(s); publish(engine, key) }
        reportProgress()
    }

    private func distance(_ b: Block, _ x: Double, _ y: Double) -> Double {
        let dx = Double(b.x) + Double(b.w) / 2 - x, dy = Double(b.y) + Double(b.h) / 2 - y
        return dx * dx + dy * dy
    }

    private func reportProgress() {
        let p = total == 0 ? 1 : 1 - Double(pending.count) / Double(total)
        let billions = String(format: "%.1f billion crystals", count / 1e9)
        let paused = lock.withLock { pausedValue }
        let text = p >= 1 ? billions : (paused ? "Paused · \(billions)" : "Developing \(billions)")
        report { $0.progress = p; $0.status = text }
    }
}

/// Decodes the open photo the way the Mac normally shows it.
final class Originals {
    private let queue = DispatchQueue(label: "crystalline.originals", qos: .userInitiated)
    private let lock = NSLock()
    /// The newest, plus the last one shown until the new print is ready to go beside it.
    private var wanted: Key?, made: [(key: Key, texture: MTLTexture)] = []
    private var loader: PhotoLoader?          // touched only on `queue`
    struct Key: Equatable {
        var url: URL, look: DevelopSettings
        init(_ url: URL, _ s: DevelopSettings) { self.url = url; look = s.geometryKey }
    }

    /// The original of the photo and framing a print was made from, if it's ready.
    func texture(for key: Key) -> MTLTexture? {
        lock.withLock {
            guard let hit = made.first(where: { $0.key == key }) else { return nil }
            if key == wanted { made = [hit] }
            return hit.texture
        }
    }

    func clear() { lock.withLock { wanted = nil; made = [] } }

    func request(_ url: URL, _ s: DevelopSettings, ready: @escaping () -> Void) {
        let key = Key(url, s)
        let known = lock.withLock { () -> Bool in
            if wanted == key { return true }
            wanted = key
            return made.contains { $0.key == key }
        }
        if known { return }
        queue.async { [self] in
            func stale() -> Bool { lock.withLock { wanted != key } }
            if stale() { return }
            autoreleasepool {
                do {
                    if loader?.url != url { loader = try PhotoLoader(url: url) }
                    let t = try GPU.shared.get().texture(loader!.before(key.look))
                    let use = lock.withLock { () -> Bool in if wanted == key { made = Array(made.suffix(1)) + [(key, t)]; return true }; return false }
                    if use { DispatchQueue.main.async(execute: ready) }
                } catch {}                    // the plain rendering of the scene stands in
            }
        }
    }
}

/// Small grain-free proofs of the open photo on every stock, for the film list.
final class Proofs {
    private let queue = DispatchQueue(label: "crystalline.proofs", qos: .utility)
    private let lock = NSLock()
    private var generation = 0
    private var engine: FilmEngine?
    private var loader: PhotoLoader?

    func cancel() { lock.withLock { generation += 1 } }

    /// Hands over previews in small groups, in the order of `stocks`, so the first show quickly.
    func request(_ url: URL, settings: DevelopSettings, stocks: [FilmStock], some: @escaping ([String: CGImage]) -> Void) {
        let g = lock.withLock { generation += 1; return generation }
        queue.asyncAfter(deadline: .now() + 0.25) { [self] in
            func stale() -> Bool { lock.withLock { generation != g } }
            if stale() { return }
            guard let gpu = try? GPU.shared.get() else { return }
            if loader?.url != url { loader = try? PhotoLoader(url: url) }
            guard let loader else { return }
            let engine = self.engine ?? FilmEngine(gpu: gpu); self.engine = engine
            var out: [String: CGImage] = [:], key: DevelopSettings?
            for stock in stocks {
                if stale() { return }
                var s = settings; s.stock = stock; s.scanSize = 0; s.border = .none
                do {
                    if key != s.sceneKey {
                        try engine.load(loader.scene(s, maxLong: 260)); key = s.sceneKey
                    }
                    try engine.render(s, crystals: false)
                } catch { continue }
                if let i = engine.image(), let cg = gpu.ci.createCGImage(i, from: i.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!) { out[stock.id] = cg }
                if out.count >= 6, !stale() { let group = out; out = [:]; DispatchQueue.main.async { some(group) } }
            }
            if !stale(), !out.isEmpty { let group = out; DispatchQueue.main.async { some(group) } }
        }
    }
}
