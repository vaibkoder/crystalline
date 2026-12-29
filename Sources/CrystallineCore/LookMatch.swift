import CoreImage
import Foundation

/// What a picture looks like, apart from what it shows: tone, casts, colourfulness and grain.
public struct LookStats: Equatable, Sendable {
    var tone: [Double]          // lightness at the 5, 25, 50, 75 and 95th percentiles
    var cast: [Double]          // a, b in shadows, mids and highlights, mostly from near-greys
    var chroma: Double
    /// Pixel noise in stops, at a picture 1200 pixels long.
    var grain: Double
    var isMono: Bool { chroma < 0.022 }

    static func average(_ all: [LookStats]) -> LookStats {
        let n = Double(all.count)
        func mean(_ f: (LookStats) -> [Double]) -> [Double] { all.map(f).reduce([Double](repeating: 0, count: f(all[0]).count)) { zip($0, $1).map(+) }.map { $0 / n } }
        return LookStats(tone: mean { $0.tone }, cast: mean { $0.cast }, chroma: mean { [$0.chroma] }[0], grain: mean { [$0.grain] }[0])
    }

    /// `px` is linear Display P3, RGBA.
    static func measure(_ px: [Float], grain: Double = 0) -> LookStats {
        var lab: [(L: Double, a: Double, b: Double)] = []
        lab.reserveCapacity(px.count / 4)
        for i in stride(from: 0, to: px.count, by: 4) {
            let p = (Double(max(px[i], 0)), Double(max(px[i + 1], 0)), Double(max(px[i + 2], 0)))
            let r = 1.2249 * p.0 - 0.2247 * p.1, g = -0.0420 * p.0 + 1.0419 * p.1, b = -0.0197 * p.0 - 0.0786 * p.1 + 1.0979 * p.2
            let l = cbrt(max(0, 0.4122 * r + 0.5363 * g + 0.0515 * b)), m = cbrt(max(0, 0.2119 * r + 0.6807 * g + 0.1074 * b)), s = cbrt(max(0, 0.0883 * r + 0.2817 * g + 0.6300 * b))
            lab.append((0.2105 * l + 0.7936 * m - 0.0041 * s, 1.9780 * l - 2.4286 * m + 0.4506 * s, 0.0259 * l + 0.7828 * m - 0.8087 * s))
        }
        let sorted = lab.map(\.L).sorted(), n = sorted.count
        func q(_ f: Double) -> Double { sorted[min(n - 1, Int(f * Double(n)))] }
        let lo = q(0.33), hi = q(0.67)
        var sum = [Double](repeating: 0, count: 6), weight = [Double](repeating: 1e-9, count: 3)
        for c in lab {
            let band = c.L < lo ? 0 : (c.L < hi ? 1 : 2), k = (c.a * c.a + c.b * c.b) / (0.07 * 0.07)
            let w = exp(-k) + 0.02
            sum[band * 2] += w * c.a; sum[band * 2 + 1] += w * c.b; weight[band] += w
        }
        let chromas = lab.map { ($0.a * $0.a + $0.b * $0.b).squareRoot() }.sorted()
        return LookStats(tone: [q(0.05), q(0.25), q(0.5), q(0.75), q(0.95)], cast: (0..<6).map { sum[$0] / weight[$0 / 2] },
                         chroma: chromas[Int(0.75 * Double(n - 1))], grain: grain)
    }

    /// Noise in the smoothest mid-tone parts of a picture. Areas near the picture's own black
    /// and white are skipped, because grain is squashed there. `flat` is for a plain grey patch.
    static func noise(_ px: [Float], width w: Int, height h: Int, flat: Bool = false) -> Double {
        func l(_ x: Int, _ y: Int) -> Double { let i = (y * w + x) * 4; return log2(max(0.003, 0.23 * Double(px[i]) + 0.69 * Double(px[i + 1]) + 0.08 * Double(px[i + 2]))) }
        var blocks: [(mean: Double, noise: Double)] = []
        for by in stride(from: 1, to: h - 13, by: 12) {
            for bx in stride(from: 1, to: w - 13, by: 12) {
                var sum = 0.0, mean = 0.0
                for y in by..<(by + 12) { for x in bx..<(bx + 12) {
                    let c = l(x, y), d = c - 0.25 * (l(x - 1, y) + l(x + 1, y) + l(x, y - 1) + l(x, y + 1))
                    sum += d * d; mean += c
                } }
                mean /= 144
                blocks.append((mean, (sum / 144).squareRoot()))
            }
        }
        if !flat {
            let means = blocks.map(\.mean).sorted()
            guard let lo = means.first, let hi = means.last else { return 0 }
            let low = max(-6, lo + 0.3 * (hi - lo)), high = lo + 0.85 * (hi - lo)
            blocks = blocks.filter { $0.mean > low && $0.mean < high }
        }
        if blocks.count < 8 { return 0 }
        return blocks.map(\.noise).sorted()[flat ? blocks.count / 2 : blocks.count / 25]
    }

    public static func read(_ url: URL) throws -> LookStats {
        let gpu = try GPU.shared.get()
        guard let full = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]), full.extent.width > 60, full.extent.height > 60 else { throw EngineError("Can't read \(url.lastPathComponent).") }
        // Skip the outer edge: scans often have a border.
        let e = full.extent, inner = full.cropped(to: e.insetBy(dx: e.width * 0.06, dy: e.height * 0.06))
        let (small, _, _) = gpu.pixels(inner, long: 200)
        let (big, w, h) = gpu.pixels(inner, long: 1056)
        return measure(small, grain: noise(big, width: w, height: h))
    }
}

extension GPU {
    /// Reads an image back, shrunk to at most `long` pixels. Linear Display P3, RGBA.
    func pixels(_ image: CIImage, long: Double) -> ([Float], Int, Int) {
        let e = image.extent, k = min(1, long / max(e.width, e.height))
        var i = image.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
        if k < 1 { i = i.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: k, kCIInputAspectRatioKey: 1]) }
        let w = max(1, Int(e.width * k)), h = max(1, Int(e.height * k))
        var out = [Float](repeating: 0, count: w * h * 4)
        ci.render(i, toBitmap: &out, rowBytes: w * 16, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBAf, colorSpace: GPU.linearP3)
        return (out, w, h)
    }
}

/// A film and print recipe that makes one photo resemble another picture.
public struct LookMatch: Equatable, Sendable {
    public var original: DevelopSettings
    public var target: DevelopSettings

    /// Blend the match into `now`, leaving everything it doesn't cover alone.
    public func applied(to now: DevelopSettings, strength k: Double, colour: Bool, tone: Bool, grain: Bool) -> DevelopSettings {
        var s = now
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * k }
        let from = colour ? target : original
        s.stock = from.stock
        if colour, let base = FilmStock.builtIn.first(where: { $0.id == target.stock.id }) {
            s.stock.channelGamma = zip(base.channelGamma, target.stock.channelGamma).map(mix)
        }
        s.warmth = colour ? mix(0, target.warmth) : original.warmth
        s.printTint = colour ? mix(0, target.printTint) : original.printTint
        s.saturation = colour ? mix(1, target.saturation) : original.saturation
        s.red = colour ? 0 : original.red; s.green = colour ? 0 : original.green; s.blue = colour ? 0 : original.blue
        s.printExposure = tone ? mix(original.printExposure, target.printExposure) : original.printExposure
        s.contrast = tone ? mix(original.contrast, target.contrast) : original.contrast
        s.fade = tone ? mix(original.fade, target.fade) : original.fade
        s.highlights = tone ? mix(original.highlights, target.highlights) : original.highlights
        s.shadows = tone ? mix(original.shadows, target.shadows) : original.shadows
        s.grainSize = grain ? mix(original.grainSize, target.grainSize) : original.grainSize
        s.grainAmount = grain ? mix(original.grainAmount, target.grainAmount) : original.grainAmount
        return s
    }

    /// Try every stock, then fit the darkroom controls to the reference. Changes are kept
    /// modest on purpose, so the subject of the reference doesn't end up in the film.
    public static func fit(photo: URL, settings: DevelopSettings, to references: [LookStats]) throws -> LookMatch {
        guard !references.isEmpty else { throw EngineError("Choose a picture to match.") }
        let goal = LookStats.average(references)
        let gpu = try GPU.shared.get(), engine = FilmEngine(gpu: gpu), loader = try PhotoLoader(url: photo)
        var start = settings
        start.border = .none; start.leak = 0; start.scanSize = 0; start.sharpen = 0
        start.printExposure = 0; start.contrast = 1; start.fade = 0; start.highlights = 0; start.shadows = 0
        start.warmth = 0; start.printTint = 0; start.saturation = 1; start.red = 0; start.green = 0; start.blue = 0; start.paperID = "scan"

        let mono = goal.isMono
        // Films with strong or impossible halos are for choosing on purpose.
        let stocks = FilmStock.builtIn.filter { $0.halation.max()! <= 0.3 && ($0.layerCount == 1) == mono && (mono || $0.layerFilter == [0, 0, 0]) }
        let sigma = [0.45, 0.16, 0.35, 0.6, 0.6, 0.5, 0.4, 0.09, 0.09, 0.3]
        func apply(_ t: [Double], _ s: DevelopSettings) -> DevelopSettings {
            var r = s
            r.printExposure = min(2, max(-2, t[0])); r.contrast = min(1.8, max(0.5, exp(t[1]))); r.fade = min(1, max(0, t[2]))
            r.highlights = min(2, max(-2, t[3])); r.shadows = min(2, max(-2, t[4]))
            r.warmth = min(1.2, max(-1.2, t[5])); r.printTint = min(1, max(-1, t[6]))
            r.stock.channelGamma[0] *= min(1.25, max(0.8, exp(t[7]))); r.stock.channelGamma[2] *= min(1.25, max(0.8, exp(t[8])))
            r.saturation = mono ? 1 : min(1.8, max(0.3, exp(t[9])))
            return r
        }
        func residual(_ t: [Double], _ s: DevelopSettings) throws -> [Double] {
            try engine.makePrint(apply(t, s), mips: false)
            let m = LookStats.measure(gpu.pixels(engine.image()!, long: 200).0)
            // Endpoints and spread describe the film; the middle depends more on the subject.
            let w = [1.3, 0.7, 0.5, 0.7, 1.3]
            var r = (0..<5).map { w[$0] * (m.tone[$0] - goal.tone[$0]) / 0.055 }
            r += (0..<6).map { (m.cast[$0] - goal.cast[$0]) / 0.010 }
            if !mono { r.append((m.chroma - goal.chroma) / 0.025) }
            r += zip(t, sigma).map { $0 / $1 }
            return r
        }
        func cost(_ r: [Double]) -> Double { r.reduce(0) { $0 + $1 * $1 } }
        func improve(_ t0: [Double], _ s: DevelopSettings, steps: Int) throws -> ([Double], Double) {
            var t = t0, r = try residual(t, s), c = cost(r), lambda = 0.1
            for _ in 0..<steps {
                var J: [[Double]] = []
                for k in t.indices {
                    var u = t; let h = sigma[k] * 0.15; u[k] += h
                    J.append(zip(try residual(u, s), r).map { ($0 - $1) / h })
                }
                var moved = false
                for _ in 0..<3 {
                    var A = t.indices.map { i in t.indices.map { j in zip(J[i], J[j]).reduce(0) { $0 + $1.0 * $1.1 } } }
                    for i in t.indices { A[i][i] *= 1 + lambda }
                    let step = solve(A, J.map { zip($0, r).reduce(0) { $0 - $1.0 * $1.1 } })
                    let u = zip(t, step).map(+), ru = try residual(u, s), cu = cost(ru)
                    if cu < c { moved = c - cu > 0.01 * c; t = u; r = ru; c = cu; lambda *= 0.3; break }
                    lambda *= 5
                }
                if !moved { break }
            }
            return (t, c)
        }

        var tries: [(DevelopSettings, [Double], Double)] = []
        var key: DevelopSettings?
        for stock in stocks {
            var s = start; s.stock = stock
            if key != s.sceneKey { try engine.load(loader.scene(s, maxLong: 200)); key = s.sceneKey }
            try engine.expose(s)
            let (t, c) = try improve([Double](repeating: 0, count: sigma.count), s, steps: 2)
            tries.append((s, t, c))
        }
        // Grain: develop a scrap of grey film at the same scale and compare its noise.
        let grey = CIImage(color: CIColor(red: 0.18, green: 0.18, blue: 0.18, colorSpace: GPU.linearP3)!).cropped(to: CGRect(x: 0, y: 0, width: 160, height: 160))
        func grainRatio(_ look: DevelopSettings) throws -> Double {
            var s = look; s.grainSize = 1; s.grainAmount = 1; s.sharpen = settings.sharpen
            try engine.load(grey, meterStops: 0, microns: settings.format.longSide / 1200); key = nil
            try engine.render(s)
            let (px, w, h) = gpu.pixels(engine.image()!, long: 160)
            let own = LookStats.noise(px, width: w, height: h, flat: true)
            return own > 0 && goal.grain > 0 ? goal.grain / own : 1
        }
        // A film whose own grain is close beats one that has to be pushed there.
        func grainCost(_ ratio: Double) -> Double { pow(log(min(8, max(0.125, ratio))) / 0.5, 2) }
        for i in tries.indices { tries[i].2 += grainCost(try grainRatio(apply(tries[i].1, tries[i].0))) }
        tries.sort { $0.2 < $1.2 }
        var best: (DevelopSettings, Double, Double)?
        for (s, t, _) in tries.prefix(3) {
            if key != s.sceneKey { try engine.load(loader.scene(s, maxLong: 200)); key = s.sceneKey }
            try engine.expose(s)
            let (u, c) = try improve(t, s, steps: 7), look = apply(u, s), ratio = try grainRatio(look)
            if c + grainCost(ratio) < best?.2 ?? .infinity { best = (look, ratio, c + grainCost(ratio)) }
        }
        var target = best!.0
        // Noise grows with crystal size, so size explains it first and strength the rest.
        let ratio = min(6, best!.1)
        target.grainSize = min(3, max(0.8, ratio)); target.grainAmount = min(3, max(0.2, ratio / target.grainSize))
        target.sharpen = settings.sharpen
        return LookMatch(original: settings, target: target)
    }

    private static func solve(_ a: [[Double]], _ b: [Double]) -> [Double] {
        var m = a, v = b; let n = b.count
        for i in 0..<n {
            let p = (i..<n).max { abs(m[$0][i]) < abs(m[$1][i]) }!
            m.swapAt(i, p); v.swapAt(i, p)
            guard abs(m[i][i]) > 1e-12 else { continue }
            for j in (i + 1)..<max(n, i + 1) {
                let f = m[j][i] / m[i][i]
                for k in i..<n { m[j][k] -= f * m[i][k] }
                v[j] -= f * v[i]
            }
        }
        var x = [Double](repeating: 0, count: n)
        for i in stride(from: n - 1, through: 0, by: -1) {
            guard abs(m[i][i]) > 1e-12 else { continue }
            x[i] = (v[i] - ((i + 1)..<max(n, i + 1)).reduce(0) { $0 + m[i][$1] * x[$1] }) / m[i][i]
        }
        return x
    }
}
