import AppKit
import CrystallineCore
import SwiftUI
import UniformTypeIdentifiers

struct Photo: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    var settings: DevelopSettings
    var thumbnail: NSImage?
    var mark: GreaseMark = .none
    var isRaw: Bool { PhotoLoader.isRawFile(url) }
    static func == (a: Photo, b: Photo) -> Bool { a.id == b.id && a.settings == b.settings && a.thumbnail === b.thumbnail && a.mark == b.mark }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var photos: [Photo] = []
    @Published var selection: UUID? { didSet { if selection != oldValue { opened() } } }
    @Published var customStocks: [FilmStock] = []
    @Published var proofs: [String: NSImage] = [:]
    @Published var showOriginal = false { didSet { compare.changed?() } }
    @Published var paused = false { didSet { darkroom.setPaused(paused, url: current?.url, settings: settings) } }
    @Published var zoom: Double?          // nil = fit
    @Published var showExport = false
    @Published var showSheet = false { didSet { if showSheet { sheet.open(self) } } }
    @Published private(set) var matches: [UUID: MatchState] = [:]
    @Published private(set) var matching = false
    @Published var showSaveStock = false
    @Published var exportState: ExportState?
    @Published var alert: String?
    @Published var exportOptions = ExportOptions() { didSet { try? JSONEncoder().encode(exportOptions).write(to: Self.folder.appendingPathComponent("export.json"), options: .atomic) } }

    struct ExportState { var index: Int; var count: Int; var progress: Double; var name: String }

    /// A picture being matched, and how much of it to use.
    struct MatchState {
        var references: [URL]; var stats: [LookStats]; var thumbnail: NSImage?
        var match: LookMatch
        var strength = 1.0, colour = true, tone = true, grain = true
    }

    let sheet = SheetModel()
    let darkroom = Darkroom()
    let compare = Compare()
    private let proofMaker = Proofs()
    private var clipboard: Photo?
    private var edits: [String: DevelopSettings] = [:]
    private var marks: [String: GreaseMark] = [:]
    private var undoStack: [UUID: [DevelopSettings]] = [:], redoStack: [UUID: [DevelopSettings]] = [:]
    private var lastEdit = Date.distantPast
    private var unsaved = Set<String>(), saveFailed = false
    private var saveTask: Task<Void, Never>?
    private var exportCancel = CancelFlag()

    init() {
        customStocks = open(Self.stocksFile, "saved films")
        edits = Dictionary(open(Self.editsFile, "edits")) { $1 }
        marks = Dictionary(open(Self.marksFile, "marks")) { $1 }
        exportOptions = (try? JSONDecoder().decode(ExportOptions.self, from: Data(contentsOf: Self.folder.appendingPathComponent("export.json")))) ?? ExportOptions()
        if case .failure(let e) = GPU.shared { alert = e.localizedDescription }
    }

    var stocks: [FilmStock] { FilmStock.builtIn + customStocks }
    var index: Int? { photos.firstIndex { $0.id == selection } }
    var current: Photo? { index.map { photos[$0] } }

    var settings: DevelopSettings {
        get { current?.settings ?? DevelopSettings() }
        set { change(newValue) }
    }

    func binding<T>(_ path: WritableKeyPath<DevelopSettings, T>) -> Binding<T> {
        Binding(get: { self.settings[keyPath: path] }, set: { self.settings[keyPath: path] = $0 })
    }

    // MARK: Edits

    private func change(_ s: DevelopSettings, undoable: Bool = true) {
        guard let i = index, photos[i].settings != s else { return }
        let id = photos[i].id
        if undoable {
            // One slider drag is one undo step.
            if Date().timeIntervalSince(lastEdit) > 0.8 || undoStack[id]?.isEmpty != false {
                undoStack[id, default: []].append(photos[i].settings)
                if undoStack[id]!.count > 100 { undoStack[id]!.removeFirst() }
            }
            redoStack[id] = []
            lastEdit = Date()
        }
        photos[i].settings = s
        remember(photos[i])
        refresh()
    }

    private func remember(_ p: Photo) {
        edits[p.url.path] = p.settings; unsaved.insert(p.url.path)
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled else { return }
            self.flush()
        }
    }

    /// Writes the edits that changed, and nothing else.
    func flush() {
        guard !unsaved.isEmpty else { return }
        if save(unsaved.map { ($0, edits[$0]) }, Self.editsFile) { unsaved = [] }
    }

    func undo() { step(from: &undoStack, to: &redoStack) }
    func redo() { step(from: &redoStack, to: &undoStack) }
    var canUndo: Bool { selection.map { undoStack[$0]?.isEmpty == false } ?? false }
    var canRedo: Bool { selection.map { redoStack[$0]?.isEmpty == false } ?? false }
    private func step(from: inout [UUID: [DevelopSettings]], to: inout [UUID: [DevelopSettings]]) {
        guard let id = selection, let s = from[id]?.popLast() else { return }
        to[id, default: []].append(settings)
        lastEdit = .distantPast
        change(s, undoable: false)
    }

    func resetAll() { var s = DevelopSettings(); s.stock = settings.stock; settings = s }
    /// Whether anything in the frame is a RAW, so the RAW mode matters.
    var usesRaw: Bool { current.map { $0.isRaw || $0.settings.second.map { PhotoLoader.isRawFile(URL(fileURLWithPath: $0.path)) } == true } ?? false }
    /// One photo's look for another, which keeps its own turn and double exposure. The RAW mode only
    /// goes from RAW to RAW: a finished picture has no control for it, so it shouldn't pass one on.
    private func look(of a: Photo, for b: Photo) -> DevelopSettings {
        var s = a.settings; s.quarterTurns = b.settings.quarterTurns; s.second = b.settings.second
        if !a.isRaw || !b.isRaw { s.rawMode = b.settings.rawMode }
        return s
    }
    func copySettings() { clipboard = current }
    var canPaste: Bool { clipboard != nil && current != nil }
    func pasteSettings() { if let c = clipboard, let p = current { settings = look(of: c, for: p) } }
    func applyToAll() {
        guard let source = current else { return }
        for i in photos.indices where photos[i].id != selection {
            undoStack[photos[i].id, default: []].append(photos[i].settings)
            redoStack[photos[i].id] = []
            photos[i].settings = look(of: source, for: photos[i]); remember(photos[i])
        }
    }
    func rotate(_ turns: Int) { settings.quarterTurns = (settings.quarterTurns + turns + 4) % 4 }

    private func opened() {
        zoom = nil; showOriginal = false; compare.held = false; proofs = [:]
        if current == nil { darkroom.originals.clear() }
        lastEdit = .distantPast
        if current == nil { darkroom.clear() } else { refresh() }
    }

    private func refresh() {
        guard let p = current else { return }
        darkroom.develop(p.url, p.settings)
        darkroom.originals.request(p.url, p.settings) { [weak self] in self?.compare.changed?() }

        // Previews don't depend on the loaded film, and recent ones are kept, so picking a film,
        // undo and redo show the right ones at once.
        let key = PreviewKey(photo: p.id, look: p.settings.previewKey)
        let missing = stocks.filter { previews[key]?[$0.id] == nil }
        if let known = previews[key] { proofs = known }
        if key == previewKey, previewsWanted == missing.map(\.id) { return }       // already on their way
        previewKey = key; previewsWanted = missing.map(\.id)
        recent.removeAll { $0 == key }; recent.append(key)
        while recent.count > 6 { previews[recent.removeFirst()] = nil }
        if missing.isEmpty { proofMaker.cancel(); return }
        // The loaded film first.
        let order = missing.filter { $0.id == p.settings.stock.id } + missing.filter { $0.id != p.settings.stock.id }
        proofMaker.request(p.url, settings: p.settings, stocks: order) { [weak self] images in
            guard let self, self.previewKey == key else { return }
            let new = images.mapValues { NSImage(cgImage: $0, size: .zero) }
            self.previews[key, default: [:]].merge(new) { $1 }
            self.previewsWanted.removeAll { new[$0] != nil }
            self.proofs.merge(new) { $1 }
        }
    }

    private struct PreviewKey: Hashable {
        var photo: UUID, look: DevelopSettings
        static func == (a: Self, b: Self) -> Bool { a.photo == b.photo && a.look == b.look }
        func hash(into h: inout Hasher) { h.combine(photo) }
    }
    private var previews: [PreviewKey: [String: NSImage]] = [:], recent: [PreviewKey] = []
    private var previewKey: PreviewKey?, previewsWanted: [String] = []

    // MARK: Marks

    func setMark(_ id: UUID, _ m: GreaseMark) {
        guard let i = photos.firstIndex(where: { $0.id == id }) else { return }
        let path = photos[i].url.path
        photos[i].mark = m; marks[path] = m == .none ? nil : m
        save([(path, marks[path])], Self.marksFile)
    }
    var circled: [Photo] { photos.filter { $0.mark == .circle } }

    // MARK: Match a picture

    var match: MatchState? { selection.flatMap { matches[$0] } }

    func chooseReference() {
        let p = NSOpenPanel(); p.allowedContentTypes = [.image]; p.allowsMultipleSelection = true
        p.message = "Choose a picture whose look you like. Several from the same roll work even better."
        if p.runModal() == .OK { matchLook(of: p.urls) }
    }

    func matchLook(of urls: [URL]) {
        guard let photo = current, !matching, !urls.isEmpty else { return }
        let old = match
        var start = old?.match.original ?? photo.settings; start.rawMode = photo.settings.rawMode
        matching = true
        Task.detached(priority: .userInitiated) {
            let result = Result { [start] () throws -> MatchState in
                let stats = try urls.map(LookStats.read)
                let m = try LookMatch.fit(photo: photo.url, settings: start, to: stats)
                let thumb = PhotoLoader.thumbnail(urls[0], size: 240).map { NSImage(cgImage: $0, size: .zero) }
                return MatchState(references: urls, stats: stats, thumbnail: thumb, match: m)
            }
            await MainActor.run {
                self.matching = false
                switch result {
                case .success(let m): self.matches[photo.id] = m; self.applyMatch(to: photo.id)
                case .failure(let e): self.alert = e.localizedDescription
                }
            }
        }
    }

    func updateMatch(_ edit: (inout MatchState) -> Void) {
        guard let id = selection, var m = matches[id] else { return }
        edit(&m); matches[id] = m; applyMatch(to: id)
    }
    func removeMatch() {
        guard let id = selection, let m = matches.removeValue(forKey: id) else { return }
        settings = m.match.applied(to: settings, strength: 0, colour: false, tone: false, grain: false)
    }
    private func applyMatch(to id: UUID) {
        guard let m = matches[id], let i = photos.firstIndex(where: { $0.id == id }) else { return }
        let s = m.match.applied(to: photos[i].settings, strength: m.strength, colour: m.colour, tone: m.tone, grain: m.grain)
        if id == selection { settings = s } else { photos[i].settings = s; remember(photos[i]) }
    }

    // MARK: Double exposure

    func addSecond(_ url: URL) {
        var x = settings.second ?? SecondExposure(path: url.path); x.path = url.path
        settings.second = x
    }
    func chooseSecond() {
        let p = NSOpenPanel(); p.allowedContentTypes = [.rawImage, .image]; p.message = "Choose a photo to expose on the same frame"
        if p.runModal() == .OK, let u = p.url { addSecond(u) }
    }
    /// A happy accident: another photo from the strip, loaded any old way. Dark pictures come up
    /// more often, because the other photo shows through their shadows.
    func surprise() {
        guard let c = current else { return }
        let others = photos.filter { $0.id != c.id && $0.url.path != settings.second?.path }.shuffled()
        let pool = others.isEmpty ? photos.filter { $0.id != c.id } : others
        guard let other = pool.prefix(2).min(by: { Self.brightness($0.thumbnail) < Self.brightness($1.thumbnail) }) else { return }
        var x = SecondExposure(path: other.url.path)
        x.balance = .random(in: -0.6...0.6); x.flip = .random()
        x.x = .random(in: -0.12...0.12); x.y = .random(in: -0.12...0.12)
        x.rotation = [0, 0, 0, 0, 180].randomElement()! + .random(in: -4...4)
        let a = ContactSheet.aspect(of: c.url, settings) ?? 1.5, b = ContactSheet.aspect(of: other.url, DevelopSettings()) ?? 1.5
        x.scale = min(3, PhotoLoader.coveringScale(frame: a, second: b, x) * .random(in: 1...1.25))
        settings.second = x
    }
    private static func brightness(_ i: NSImage?) -> Double {
        guard let cg = i?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let c = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return 255 }
        c.interpolationQuality = .medium; c.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let p = c.data!.assumingMemoryBound(to: UInt8.self)
        return (Double(p[0]) + 2 * Double(p[1]) + Double(p[2])) / 4
    }

    // MARK: Files

    func openPanel() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true; p.canChooseDirectories = true
        p.allowedContentTypes = [.rawImage, .image]
        p.message = "Choose RAW photos, images or a folder"
        if p.runModal() == .OK { add(p.urls) }
    }

    func add(_ urls: [URL]) {
        var files: [URL] = []
        for u in urls {
            var dir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &dir) else { continue }
            if dir.boolValue {
                let inside = (try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
                files += inside.filter(PhotoLoader.isSupported).sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            } else if PhotoLoader.isSupported(u) { files.append(u) }
        }
        if files.isEmpty { if !urls.isEmpty { alert = "No photos Crystalline can open were found there." }; return }
        var first: UUID?
        for f in files {
            if let known = photos.first(where: { $0.url == f }) { first = first ?? known.id; continue }
            let p = Photo(url: f, settings: edits[f.path] ?? DevelopSettings(), mark: marks[f.path] ?? .none)
            photos.append(p); first = first ?? p.id
            let id = p.id
            Task.detached(priority: .utility) {
                guard let cg = PhotoLoader.thumbnail(f, size: 200) else { return }
                await MainActor.run {
                    if let i = self.photos.firstIndex(where: { $0.id == id }) { self.photos[i].thumbnail = NSImage(cgImage: cg, size: .zero) }
                }
            }
        }
        selection = first
    }

    func close(_ id: UUID) {
        guard let i = photos.firstIndex(where: { $0.id == id }) else { return }
        photos.remove(at: i); undoStack[id] = nil; redoStack[id] = nil; matches[id] = nil
        if selection == id { selection = photos.isEmpty ? nil : photos[min(i, photos.count - 1)].id }
    }

    func move(_ by: Int) {
        guard let i = index, photos.indices.contains(i + by) else { return }
        selection = photos[i + by].id
    }

    // MARK: Stocks

    func saveStock(named name: String) {
        let s = settings.bakedStock(name: name)
        customStocks.append(s); save([(s.id, s)], Self.stocksFile)
        var n = settings; n.resetBaked(); n.stock = s; settings = n
    }
    func deleteStock(_ s: FilmStock) { customStocks.removeAll { $0.id == s.id }; save([(s.id, FilmStock?.none)], Self.stocksFile) }

    func exportStock(_ s: FilmStock) {
        let p = NSSavePanel(); p.nameFieldStringValue = "\(s.name.fileSafe).filmstock.json"; p.allowedContentTypes = [.json]
        guard p.runModal() == .OK, let u = p.url else { return }
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        do { try e.encode(s).write(to: u) } catch { alert = error.localizedDescription }
    }
    func importStock() {
        let p = NSOpenPanel(); p.allowedContentTypes = [.json]; p.allowsMultipleSelection = true
        guard p.runModal() == .OK else { return }
        var new: [FilmStock] = []
        for u in p.urls {
            do {
                var s = try JSONDecoder().decode(FilmStock.self, from: Data(contentsOf: u))
                guard s.isValid else { throw CocoaError(.fileReadCorruptFile) }
                s.id = "custom-" + UUID().uuidString; s.isCustom = true
                new.append(s)
            } catch { alert = "\(u.lastPathComponent) isn't a Crystalline film stock." }
        }
        customStocks += new; save(new.map { ($0.id, $0) }, Self.stocksFile); refresh()
    }

    // MARK: Export

    enum Scope { case one, circled, all }
    func export(_ scope: Scope) {
        let all = scope != .one
        let jobs = scope == .all ? photos : (scope == .circled ? circled : current.map { [$0] } ?? [])
        guard !jobs.isEmpty, exportState == nil else { return }
        let options = exportOptions, ext = options.format.fileExtension
        func name(_ p: Photo) -> String { "\(p.url.deletingPathExtension().lastPathComponent) – \(p.settings.stock.name)".fileSafe }
        var targets: [(Photo, URL)] = []
        if all {
            let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
            p.prompt = "Export Here"
            guard p.runModal() == .OK, let dir = p.url else { return }
            var used = Set<String>()
            for j in jobs {
                var n = name(j), k = 2
                while used.contains(n) || FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(n).\(ext)").path) { n = "\(name(j)) \(k)"; k += 1 }
                used.insert(n); targets.append((j, dir.appendingPathComponent("\(n).\(ext)")))
            }
        } else {
            let p = NSSavePanel(); p.nameFieldStringValue = "\(name(jobs[0])).\(ext)"; p.allowedContentTypes = [options.format.type]
            guard p.runModal() == .OK, let u = p.url else { return }
            targets = [(jobs[0], u)]
        }
        showExport = false
        let cancel = CancelFlag(); exportCancel = cancel
        exportState = ExportState(index: 1, count: targets.count, progress: 0, name: targets[0].1.lastPathComponent)
        let wasPaused = paused
        paused = true   // give the whole GPU to the export
        Task.detached(priority: .userInitiated) {
            var failures: [String] = []
            for (i, (photo, url)) in targets.enumerated() where !cancel.isSet {
                do {
                    try Exporter.export(photo.url, settings: photo.settings, to: url, options: options) { p in
                        Task { @MainActor in self.exportState = self.exportState.map { _ in ExportState(index: i + 1, count: targets.count, progress: p, name: url.lastPathComponent) } }
                        return !cancel.isSet
                    }
                } catch is CancellationError {} catch { failures.append("\(photo.url.lastPathComponent): \(error.localizedDescription)") }
            }
            let bad = failures
            await MainActor.run {
                self.exportState = nil; self.paused = wasPaused
                if !bad.isEmpty { self.alert = bad.joined(separator: "\n") }
                else if !cancel.isSet { NSWorkspace.shared.activateFileViewerSelecting(targets.map(\.1)) }
            }
        }
    }
    func cancelExport() { exportCancel.set() }

    // MARK: Storage

    /// Tests point this somewhere else, so they never touch real edits.
    static var testFolder: URL?
    private static let folder: URL = {
        if let testFolder { return testFolder }
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Crystalline")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    private static let editsFile = Shelf(folder.appendingPathComponent("edits.json")), marksFile = Shelf(folder.appendingPathComponent("marks.json"))
    private static let stocksFile = Shelf(folder.appendingPathComponent("stocks.json"), list: true)

    private func open<T: Decodable>(_ shelf: Shelf, _ what: String) -> [(String, T)] {
        func say(_ s: String) { alert = [alert, s].compactMap { $0 }.joined(separator: "\n\n") }
        do {
            let c = try shelf.load(T.self)
            if let u = c.setAside { say("Your \(what) couldn't be read, so Crystalline is starting fresh. The old file is kept as “\(u.lastPathComponent)” in \(u.deletingLastPathComponent().path).") }
            else if c.unread > 0 { say("\(c.unread) of your \(what) couldn't be read by this version. They are still in \(shelf.url.path).") }
            return c.items.map { ($0.key, $0.value) }
        } catch { say("Your \(what) couldn't be opened: \(error.localizedDescription)"); return [] }
    }
    private func open(_ shelf: Shelf, _ what: String) -> [FilmStock] { (open(shelf, what) as [(String, FilmStock)]).map(\.1) }
    @discardableResult
    private func save<T: Encodable>(_ changes: [(String, T?)], _ shelf: Shelf) -> Bool {
        do { try shelf.save(changes.map { (key: $0.0, value: $0.1) }); saveFailed = false; return true } catch {
            if !saveFailed { alert = "Your changes couldn't be saved: \(error.localizedDescription)" }     // once, not every second
            saveFailed = true; return false
        }
    }
}

final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock(); private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
