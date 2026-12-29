import AppKit
import CrystallineCore
import SwiftUI

@main
struct CrystallineApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("Crystalline", id: "main") {
            MainView(model: model, darkroom: model.darkroom)
                .preferredColorScheme(.dark)
                .frame(minWidth: 980, minHeight: 620)
                .onAppear { delegate.attach(model) }
        }
        .defaultSize(width: 1380, height: 880)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open…") { model.openPanel() }.keyboardShortcut("o")
                Button("Export…") { model.showExport = true }.keyboardShortcut("e").disabled(model.current == nil)
                Divider()
                Button("Import Film Stock…") { model.importStock() }
                Button("Save as Film Stock…") { model.showSaveStock = true }.disabled(model.current == nil)
                Divider()
                Button("Close Photo") { if let id = model.selection { model.close(id) } }.keyboardShortcut(.delete).disabled(model.current == nil)
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { model.undo() }.keyboardShortcut("z").disabled(!model.canUndo)
                Button("Redo") { model.redo() }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!model.canRedo)
            }
            CommandMenu("Photo") {
                Button("Previous Photo") { model.move(-1) }.keyboardShortcut("[")
                Button("Next Photo") { model.move(1) }.keyboardShortcut("]")
                Divider()
                Button("Copy Look") { model.copySettings() }.keyboardShortcut("c", modifiers: [.command, .shift]).disabled(model.current == nil)
                Button("Paste Look") { model.pasteSettings() }.keyboardShortcut("v", modifiers: [.command, .shift]).disabled(!model.canPaste)
                Button("Apply Look to All") { model.applyToAll() }.disabled(model.photos.count < 2)
                Button("Reset Adjustments") { model.resetAll() }.keyboardShortcut("r").disabled(model.current == nil)
                Divider()
                Button("Rotate Left") { model.rotate(-1) }.keyboardShortcut("l", modifiers: [.command, .shift]).disabled(model.current == nil)
                Button("Rotate Right") { model.rotate(1) }.keyboardShortcut("r", modifiers: [.command, .shift]).disabled(model.current == nil)
                Divider()
                Button(model.showSheet ? "Close Contact Sheet" : "Contact Sheet") { model.showSheet.toggle() }.keyboardShortcut("k").disabled(model.current == nil)
                Button("Match a Picture…") { model.chooseReference() }.keyboardShortcut("m", modifiers: [.command, .shift]).disabled(model.current == nil)
                Button("Surprise Double Exposure") { model.surprise() }.keyboardShortcut("d").disabled(model.photos.count < 2)
                Divider()
                Button(model.paused ? "Resume Developing" : "Pause Developing") { model.paused.toggle() }.keyboardShortcut("p")
            }
            CommandGroup(before: .toolbar) {
                Button("Zoom to Fit") { model.zoom = nil }.keyboardShortcut("0")
                Button("Actual Pixels") { model.zoom = 1 }.keyboardShortcut("1")
                Button("200%") { model.zoom = 2 }.keyboardShortcut("2")
                Button("Show Original") { model.showOriginal.toggle() }.keyboardShortcut("\\").disabled(model.current == nil)
                Button("Before and After") { model.compare.toggle() }.keyboardShortcut("\\", modifiers: [.command, .shift]).disabled(model.current == nil)
                Divider()
            }
        }
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    private var model: AppModel?
    private var waiting: [URL] = []
    @MainActor func attach(_ m: AppModel) { model = m; if !waiting.isEmpty { m.add(waiting); waiting = [] } }
    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.regular)     // also when run with `swift run`
        NSApp.activate()
    }
    @MainActor func application(_ a: NSApplication, open urls: [URL]) { if let model { model.add(urls) } else { waiting += urls } }
    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { true }
    @MainActor func applicationWillTerminate(_ n: Notification) { model?.flush() }
}

struct MainView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var darkroom: Darkroom
    @State private var dropping = false
    @State private var stockName = ""

    var body: some View {
        HStack(spacing: 0) {
            if !model.showSheet { FilmShelf(model: model); Divider() }
            if model.showSheet { SheetView(model: model, sheet: model.sheet) } else {
            VStack(spacing: 0) {
                ZStack {
                    Color(white: 0.09)
                    CanvasView(model: model)
                    if model.current == nil { welcome }
                    if let e = darkroom.error {
                        Label(e, systemImage: "exclamationmark.triangle").padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                    }
                    if model.current != nil { CompareOverlay(compare: model.compare, original: model.showOriginal) }
                    if dropping { Rectangle().strokeBorder(Color.accentColor, lineWidth: 3) }
                }
                .clipped()
                if model.current != nil { statusBar }
                if model.photos.count > 1 { Divider(); FilmStrip(model: model) }
            }
            Divider()
            Inspector(model: model)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in model.add(urls); return true } isTargeted: { dropping = $0 }
        .toolbar { toolbar }
        .sheet(isPresented: $model.showExport) { ExportSheet(model: model) }
        .sheet(isPresented: Binding(get: { model.exportState != nil }, set: { _ in })) { ExportProgress(model: model) }
        .alert("Save as Film Stock", isPresented: $model.showSaveStock) {
            TextField("Name", text: $stockName)
            Button("Save") { model.saveStock(named: stockName.isEmpty ? "My Film" : stockName); stockName = "" }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Keeps the film, grain, contrast and colour balance you've set as a new stock.") }
        .alert("Crystalline", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) { Button("OK") {} } message: { Text(model.alert ?? "") }
    }

    private var welcome: some View {
        VStack(spacing: 14) {
            Image(systemName: "film").font(.system(size: 44, weight: .thin)).foregroundStyle(.secondary)
            Text("Drop a RAW photo here").font(.title2)
            Text("iPhone DNG and ProRAW work best. Other RAW, HEIC, JPEG and TIFF files open too.").foregroundStyle(.secondary)
            Button("Open…") { model.openPanel() }.controlSize(.large).buttonStyle(.borderedProminent)
        }
    }

    private var statusBar: some View {
        HStack(spacing: 10) {
            Button { model.paused.toggle() } label: { Image(systemName: model.paused ? "play.fill" : "pause.fill") }
                .buttonStyle(.plain).help(model.paused ? "Resume developing" : "Pause developing").opacity(darkroom.progress < 1 ? 1 : 0)
                .accessibilityLabel(model.paused ? "Resume developing" : "Pause developing").disabled(darkroom.progress >= 1)
            if darkroom.progress < 1 { ProgressView(value: darkroom.progress).frame(width: 120).controlSize(.small) }
            Text(darkroom.status).monospacedDigit()
            Spacer()
            Text("\(Int(darkroom.imageSize.width)) × \(Int(darkroom.imageSize.height))").monospacedDigit()
            Text(model.zoom.map { "\(Int(($0 * 100).rounded()))%" } ?? "Fit").monospacedDigit().frame(width: 44, alignment: .trailing)
        }
        .font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 12).frame(height: 26).background(Color(white: 0.125))
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) { Button { model.openPanel() } label: { Label("Open", systemImage: "folder") }.help("Open photos (⌘O)") }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { model.rotate(1) } label: { Label("Rotate", systemImage: "rotate.right") }.help("Rotate right").disabled(model.current == nil)
            CompareButton(compare: model.compare).disabled(model.current == nil)
            Button { model.zoom = model.zoom == nil ? 1 : nil } label: { Label("Zoom", systemImage: model.zoom == nil ? "plus.magnifyingglass" : "arrow.up.left.and.arrow.down.right") }
                .help("Switch between fit and 100%").disabled(model.current == nil)
            Toggle(isOn: $model.showSheet) { Label("Contact Sheet", systemImage: "square.grid.3x2") }.help("Contact sheet (⌘K)").disabled(model.current == nil)
            Button { model.showExport = true } label: { Label("Export", systemImage: "square.and.arrow.up") }.help("Export (⌘E)").disabled(model.current == nil)
        }
    }
}

struct FilmShelf: View {
    @ObservedObject var model: AppModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                if !model.customStocks.isEmpty { section("My films", model.customStocks) }
                ForEach(FilmKind.allCases, id: \.self) { k in section(k.title, FilmStock.builtIn.filter { $0.kind == k }) }
            }.padding(8).frame(width: 236, alignment: .leading)
        }
        .scrollIndicators(.never)
        .frame(width: 236).background(Color(white: 0.125)).disabled(model.current == nil)
    }
    @ViewBuilder private func section(_ title: String, _ stocks: [FilmStock]) -> some View {
        Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.horizontal, 6).padding(.top, 10).padding(.bottom, 2)
        ForEach(stocks) { row($0) }
    }
    private func row(_ s: FilmStock) -> some View {
        let on = model.current != nil && model.settings.stock.id == s.id
        return Button { model.settings.stock = s } label: {
            HStack(spacing: 9) {
                ZStack {
                    LinearGradient(colors: s.swatch.map { Color(hex: $0) }, startPoint: .topLeading, endPoint: .bottomTrailing)
                    if let p = model.proofs[s.id] { Image(nsImage: p).resizable().aspectRatio(contentMode: .fill) }
                }
                .frame(width: 66, height: 48).clipShape(RoundedRectangle(cornerRadius: 4))
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Text(s.blurb).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(5).background(on ? Color.accentColor.opacity(0.35) : .clear, in: RoundedRectangle(cornerRadius: 7)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(s.blurb).accessibilityAddTraits(on ? .isSelected : [])
        .contextMenu {
            Button("Share Film Stock…") { model.exportStock(s) }
            if s.isCustom { Button("Delete", role: .destructive) { model.deleteStock(s) } }
        }
    }
}

struct FilmStrip: View {
    @ObservedObject var model: AppModel
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 6) {
                    ForEach(model.photos) { p in
                        Button { model.selection = p.id } label: {
                            ZStack {
                                Color(white: 0.2)
                                if let t = p.thumbnail { Image(nsImage: t).resizable().aspectRatio(contentMode: .fill) }
                            }
                            .frame(width: 84, height: 62).clipShape(RoundedRectangle(cornerRadius: 4))
                            .overlay {
                                if p.mark != .none { Path(p.mark.path(in: CGRect(x: 4, y: 4, width: 76, height: 54), seed: 3)).stroke(SheetView.red, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)) }
                                RoundedRectangle(cornerRadius: 4).strokeBorder(p.id == model.selection ? Color.accentColor : .clear, lineWidth: 2)
                            }
                        }
                        .buttonStyle(.plain).help(p.url.lastPathComponent).accessibilityLabel(p.url.lastPathComponent).id(p.id)
                        .contextMenu {
                            Button(p.mark == .circle ? "Rub Out Circle" : "Circle") { model.setMark(p.id, p.mark == .circle ? .none : .circle) }
                            if p.id != model.selection { Button("Double-Expose with Open Photo") { model.addSecond(p.url) } }
                            Divider()
                            Button("Close") { model.close(p.id) }; Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([p.url]) } }
                    }
                }.padding(8)
            }
            .onChange(of: model.selection) { _, id in if let id { withAnimation { proxy.scrollTo(id) } } }
        }
        .frame(height: 78).background(Color(white: 0.125))
    }
}

struct ExportSheet: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Export").font(.headline)
            Form {
                Picker("Format", selection: $model.exportOptions.format) { ForEach(ExportFormat.allCases, id: \.self) { Text($0.title).tag($0) } }
                    .help("JPEG and HEIC are small and easy to share. PNG and TIFF are much bigger and keep every tone for more editing.")
                if [.jpeg, .heic].contains(model.exportOptions.format) {
                    Slider(value: $model.exportOptions.quality, in: 0.5...1) { Text("Quality") }.help("Higher keeps more of the grain and makes a bigger file.")
                }
                Picker("Colour", selection: $model.exportOptions.displayP3) { Text("Display P3").tag(true); Text("sRGB").tag(false) }
                    .help("Display P3 has richer colours and suits Apple screens. sRGB is the safe choice for older screens and some websites and print shops.")
                Toggle("Keep camera details", isOn: $model.exportOptions.keepMetadata).help("Keeps the date, camera, lens and exposure from the original photo.")
                Toggle("Include location", isOn: $model.exportOptions.keepLocation).help("Keeps where the photo was taken. Leave it off if you're sharing it publicly.").disabled(!model.exportOptions.keepMetadata)
            }
            HStack {
                if model.photos.count > 1 { Button("Export All \(model.photos.count)…") { model.export(.all) } }
                if !model.circled.isEmpty { Button("Export Circled \(model.circled.count)…") { model.export(.circled) } }
                Spacer()
                Button("Cancel") { model.showExport = false }.keyboardShortcut(.cancelAction)
                Button("Export…") { model.export(.one) }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 470)
    }
}

struct ExportProgress: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let e = model.exportState {
                Text(e.count > 1 ? "Developing \(e.index) of \(e.count)" : "Developing").font(.headline)
                Text(e.name).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                ProgressView(value: e.progress)
            }
            HStack { Spacer(); Button("Cancel") { model.cancelExport() }.keyboardShortcut(.cancelAction) }
        }.padding(20).frame(width: 360)
    }
}
