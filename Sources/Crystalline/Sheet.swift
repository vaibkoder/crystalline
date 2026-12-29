import AppKit
import CrystallineCore
import SwiftUI

/// The contact sheet: one photo on every film, or the whole shoot.
@MainActor
final class SheetModel: ObservableObject {
    enum Mode: String, CaseIterable { case films = "This photo on every film", shoot = "All photos", oneFilm = "All photos on this film" }

    struct Item: Identifiable {
        var frame: SheetFrame
        var rect: CGRect
        var image: CGImage?
        var photo: UUID?
        var stock: FilmStock?
        var id: String { frame.id }
    }

    @Published var mode: Mode = .films { didSet { if mode != oldValue { rebuild() } } }
    @Published var title = "" { didSet { if title != auto { edited = true } } }
    @Published private(set) var items: [Item] = []
    @Published private(set) var size = CGSize(width: 246, height: 60)
    @Published private(set) var busy = false
    /// Marks on the every-film sheet; marks on photos live with the photo.
    @Published private var filmMarks: [String: GreaseMark] = [:]

    private weak var model: AppModel?
    private var auto = "", edited = false
    private var generation = 0
    private let queue = DispatchQueue(label: "crystalline.sheet", qos: .userInitiated)
    private nonisolated static let pixels = 700

    func open(_ m: AppModel) {
        model = m
        if m.photos.count < 2 { mode = .films }
        rebuild()
    }

    func mark(_ i: Item) -> GreaseMark {
        if let p = i.photo { return model?.photos.first { $0.id == p }?.mark ?? .none }
        return filmMarks[i.id] ?? .none
    }
    func setMark(_ i: Item, _ m: GreaseMark) {
        if let p = i.photo { model?.setMark(p, m); objectWillChange.send() } else { filmMarks[i.id] = m }
    }

    func rebuild() {
        guard let model, let current = model.current else { return }
        generation += 1
        let g = generation, mode = self.mode
        var frames: [(SheetFrame, UUID?, FilmStock?)] = []
        if mode == .films {
            for (n, stock) in model.stocks.enumerated() {
                var s = current.settings; s.stock = stock
                frames.append((SheetFrame(id: "\(current.id)-\(stock.id)", url: current.url, settings: s, number: n + 1), nil, stock))
            }
        } else {
            for (n, p) in model.photos.enumerated() {
                var s = p.settings
                if mode == .oneFilm { let turns = s.quarterTurns; let raw = s.rawMode; s = current.settings; s.quarterTurns = turns; s.second = nil; if !current.isRaw || !p.isRaw { s.rawMode = raw } }
                frames.append((SheetFrame(id: p.id.uuidString, url: p.url, settings: s, number: n + 1), p.id, nil))
            }
        }
        if !edited {
            auto = mode == .films ? "\(current.url.deletingPathExtension().lastPathComponent), every film"
                : "\(current.url.deletingLastPathComponent().lastPathComponent), \(Date().formatted(date: .abbreviated, time: .omitted))"
            title = auto
        }
        busy = true
        let old = Dictionary(items.map { ($0.id, $0.image) }, uniquingKeysWith: { a, _ in a })
        queue.async { [weak self] in
            // Shapes first, so the sheet appears at once and fills in.
            var aspects: [String: Double] = [:]
            let widths = frames.map { f -> Double in
                let key = "\(f.0.url.path)|\(f.0.settings.aspect)|\(f.0.settings.quarterTurns)"
                let a = aspects[key] ?? ContactSheet.aspect(of: f.0.url, f.0.settings) ?? 1.5
                aspects[key] = a
                return FilmFrame.stripWidth(aspect: a)
            }
            let (rects, size) = ContactSheet.layout(widths)
            DispatchQueue.main.async {
                guard let self, self.generation == g else { return }
                self.size = size
                self.items = zip(frames, rects).map { Item(frame: $0.0, rect: $1, image: old[$0.0.id] ?? nil, photo: $0.1, stock: $0.2) }
            }
            guard let gpu = try? GPU.shared.get() else { return }
            let engine = FilmEngine(gpu: gpu)
            var loader: PhotoLoader?
            for (f, r) in zip(frames, rects) {
                var stale = false
                DispatchQueue.main.sync { stale = self?.generation != g }
                if stale { return }
                let image: CGImage? = autoreleasepool {
                    if loader?.url != f.0.url { loader = try? PhotoLoader(url: f.0.url) }
                    guard let loader else { return nil }
                    return try? ContactSheet.render(f.0, offset: r.minX - ContactSheet.margin, height: Self.pixels, engine: engine, loader: loader)
                }
                DispatchQueue.main.async {
                    guard let self, self.generation == g, let i = self.items.firstIndex(where: { $0.id == f.0.id }) else { return }
                    self.items[i].image = image
                }
            }
            DispatchQueue.main.async { if self?.generation == g { self?.busy = false } }
        }
    }

    func export() {
        guard let model, !busy else { return }
        let p = NSSavePanel()
        p.nameFieldStringValue = "Contact sheet.\(model.exportOptions.format.fileExtension)"
        p.allowedContentTypes = [model.exportOptions.format.type]
        guard p.runModal() == .OK, let url = p.url else { return }
        let frames = items.compactMap { i in i.image.map { (image: $0, rect: i.rect, mark: mark(i), seed: i.frame.number, label: String?.none) } }
        do {
            guard let sheet = ContactSheet.compose(frames, size: size, title: title, scale: Double(Self.pixels) / ContactSheet.rowHeight) else { throw CocoaError(.fileWriteUnknown) }
            try ContactSheet.write(sheet, to: url, options: model.exportOptions)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch { model.alert = error.localizedDescription }
    }
}

struct SheetView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var sheet: SheetModel
    static let red = Color(red: 0.90, green: 0.15, blue: 0.10)

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("Show", selection: $sheet.mode) {
                    ForEach(SheetModel.Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().frame(width: 220).disabled(model.photos.count < 2)
                if sheet.busy { ProgressView().controlSize(.small) }
                Spacer()
                Text("Click to circle or cross out. Double-click to \(sheet.mode == .films ? "use that film" : "open").")
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                Button("Export Sheet…") { sheet.export() }.disabled(sheet.busy)
                Button("Done") { model.showSheet = false }.keyboardShortcut(.cancelAction)
            }.padding(10).background(Color(white: 0.125))
            GeometryReader { g in
                let k = max(1, (g.size.width - 40) / sheet.size.width)
                ScrollView {
                    ZStack(alignment: .topLeading) {
                        Color(white: 0.05)
                        TextField("Title", text: $sheet.title).textFieldStyle(.plain)
                            .font(.custom("BradleyHandITCTT-Bold", size: 8.5 * k)).foregroundStyle(Color(white: 0.92))
                            .frame(width: (sheet.size.width - 20) * k).offset(x: 10 * k, y: 6 * k)
                        ForEach(sheet.items) { item(($0), k) }
                    }
                    .frame(width: sheet.size.width * k, height: sheet.size.height * k)
                    .compositingGroup().shadow(radius: 12).padding(20).frame(maxWidth: .infinity)
                }
            }.background(Color(white: 0.17))
        }
    }

    private func item(_ i: SheetModel.Item, _ k: Double) -> some View {
        let w = i.rect.width * k, h = i.rect.height * k, mark = sheet.mark(i)
        let name = i.stock?.name ?? i.frame.url.lastPathComponent
        return ZStack {
            Color(white: 0.09)
            if let c = i.image { Image(decorative: c, scale: 1).resizable().interpolation(.high) }
            if mark != .none {
                Path(mark.path(in: CGRect(x: w * 0.03, y: h * 0.12, width: w * 0.94, height: h * 0.76), seed: i.frame.number))
                    .stroke(Self.red.opacity(0.92), style: StrokeStyle(lineWidth: 1.25 * k, lineCap: .round, lineJoin: .round))
                    .scaleEffect(x: 1, y: -1)
            }
        }
        .frame(width: w, height: h).contentShape(Rectangle())
        .gesture(TapGesture(count: 2).onEnded { open(i) }.exclusively(before: TapGesture().onEnded { sheet.setMark(i, mark.next) }))
        .contextMenu {
            Button(i.stock == nil ? "Open" : "Use \(name)") { open(i) }
            Divider()
            Button("Circle") { sheet.setMark(i, .circle) }
            Button("Cross Out") { sheet.setMark(i, .cross) }
            Button("Rub Out") { sheet.setMark(i, .none) }
        }
        .help(name)
        .accessibilityElement().accessibilityLabel("Frame \(i.frame.number), \(name)").accessibilityValue(mark == .none ? "" : (mark == .circle ? "circled" : "crossed out"))
        .accessibilityAddTraits(.isButton).accessibilityAction { sheet.setMark(i, mark.next) }.accessibilityAction(named: "Open") { open(i) }
        .offset(x: i.rect.minX * k, y: i.rect.minY * k)
    }

    private func open(_ i: SheetModel.Item) {
        if let p = i.photo { model.selection = p } else if let s = i.stock { model.settings.stock = s }
        model.showSheet = false
    }
}
