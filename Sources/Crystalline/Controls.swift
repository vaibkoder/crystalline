import CrystallineCore
import SwiftUI

extension Color {
    init(hex: String) {
        let v = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0x888888
        self.init(red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
    }
}

enum Units { case stops, percent, times, kelvin, plain
    func text(_ v: Double) -> String {
        switch self {
        case .stops: return abs(v) < 0.005 ? "0" : String(format: "%+.2f", v)
        case .percent: return "\(Int((v * 100).rounded()))%"
        case .times: return String(format: "%.2f×", v)
        case .kelvin: return "\(Int(v)) K"
        case .plain: return abs(v) < 0.5 ? "0" : String(format: "%+.0f", v)
        }
    }
}

/// Slider with a live value. Double-click the label to reset; the value is typed by clicking it.
struct Dial: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var home: Double
    var units: Units = .plain
    var tip = ""

    init(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, home: Double, _ units: Units, tip: String = "") {
        self.title = title; _value = value; self.range = range; self.home = home; self.units = units; self.tip = tip
    }

    var body: some View {
        VStack(spacing: 1) {
            HStack {
                Text(title).foregroundStyle(value == home ? .secondary : .primary)
                Spacer()
                Text(units.text(value)).monospacedDigit().foregroundStyle(value == home ? .tertiary : .primary)
            }
            .font(.system(size: 11)).contentShape(Rectangle())
            .onTapGesture(count: 2) { value = home }
            Slider(value: $value, in: range).controlSize(.mini).labelsHidden()
                .accessibilityLabel(title).accessibilityValue(units.text(value))
        }
        .help(tip.isEmpty ? "Double-click the name to reset" : tip + "\nDouble-click the name to reset.")
    }
}

struct Group_<Content: View>: View {
    let title: String
    @AppStorage private var open: Bool
    @ViewBuilder let content: Content
    init(_ title: String, open: Bool = true, @ViewBuilder content: () -> Content) {
        self.title = title; self.content = content()
        _open = AppStorage(wrappedValue: open, "section.\(title)")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Button { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } } label: {
                HStack {
                    Text(title).font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary).rotationEffect(.degrees(open ? 90 : 0))
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if open { content }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        Divider()
    }
}

struct Choice<T: Hashable>: View {
    let title: String
    @Binding var value: T
    let options: [(T, String)]
    var body: some View {
        HStack {
            Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
            Spacer()
            Picker(title, selection: $value) { ForEach(options, id: \.0) { Text($0.1).tag($0.0) } }
                .labelsHidden().controlSize(.small).frame(maxWidth: 160)
        }
    }
}

struct Inspector: View {
    @ObservedObject var model: AppModel
    private var s: DevelopSettings { model.settings }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                Group_("Light") {
                    Choice(title: "White balance", value: model.binding(\.whiteBalance), options: WhiteBalanceMode.allCases.map { ($0, $0 == .film ? "Film's (\(Int(s.stock.balance)) K)" : $0.title) })
                    if s.whiteBalance == .custom {
                        Dial("Temperature", model.binding(\.temperature), 2000...12000, home: 5500, .kelvin, tip: "The colour of light that should look neutral.")
                        Dial("Tint", model.binding(\.tint), -100...100, home: 0, .plain)
                    }
                    Toggle("Meter automatically", isOn: model.binding(\.autoMeter)).font(.system(size: 11)).controlSize(.small)
                    Dial("Exposure", model.binding(\.exposure), -4...4, home: 0, .stops, tip: "Light reaching the film, in stops.")
                    Dial("Light sources", model.binding(\.lightBoost), 0...4, home: 1, .percent, tip: "Restores brightness the sensor clipped, which feeds halation.")
                    Dial("Soft lens", model.binding(\.lensSoftness), 0...2, home: 0, .percent, tip: "A diffusion filter on the lens. Highlights glow, detail softens and shadows turn misty, whichever film you use.")
                }
                Group_("Grain") {
                    Dial("Amount", model.binding(\.grainAmount), 0...3, home: 1, .percent, tip: "How strongly grain prints. Instant.")
                    Dial("Crystal size", model.binding(\.grainSize), 0.6...4, home: 1, .times, tip: "Bigger crystals are coarser and quicker to simulate.")
                    if s.stock.layerCount == 3 {
                        Dial("Colour in grain", model.binding(\.colorGrain), 0...1.5, home: 1, .percent, tip: "0% makes the grain grey, like black and white film.")
                    }
                    Dial("Softness", model.binding(\.grainSoftness), 0.5...1.6, home: 1, .percent, tip: "Size of the dye cloud around each crystal.")
                    Dial("Irregularity", model.binding(\.grainVariation), 0...2, home: 1, .percent, tip: "Low is modern, even crystals. High is old-fashioned and clumpy.")
                    Button("New Grain Pattern") { model.settings.seed &+= 1 }.controlSize(.small)
                }
                Group_("Film") {
                    Dial("Overexpose", model.binding(\.overexpose), -2...4, home: 0, .stops, tip: "Give the film more light and print it back to normal. Finer grain and softer colour.")
                    Dial("Push / pull", model.binding(\.push), -2...3, home: 0, .stops, tip: "Underexpose and develop longer: more contrast and grain, fewer shadows.")
                    Dial("Halation", model.binding(\.halation), 0...6, home: 1, .percent, tip: "Light bouncing off the back of the film.")
                    Dial("Halation spread", model.binding(\.halationSize), 0.4...4, home: 1, .times)
                    if s.stock.layerCount == 3 {
                        Dial("Colour separation", model.binding(\.coupling), 0...2, home: 1, .percent, tip: "Chemistry between layers that makes colour purer.")
                    }
                    Dial("Edge effect", model.binding(\.adjacency), 0...3, home: 1, .percent, tip: "Developer running out along edges, which adds bite.")
                }
                Group_("Match a picture") { MatchPanel(model: model) }
                Group_("More light") { MoreLight(model: model) }
                Group_("Colour") {
                    Dial("Warmth", model.binding(\.warmth), -1.5...1.5, home: 0, .stops)
                    Dial("Green – magenta", model.binding(\.printTint), -1.5...1.5, home: 0, .stops)
                    if s.stock.layerCount == 3 { Dial("Saturation", model.binding(\.saturation), 0...2, home: 1, .percent) }
                    Dial("Red light", model.binding(\.red), -1...1, home: 0, .stops, tip: "Printer lights, in stops.")
                    Dial("Green light", model.binding(\.green), -1...1, home: 0, .stops)
                    Dial("Blue light", model.binding(\.blue), -1...1, home: 0, .stops)
                }
                Group_("Print") {
                    Choice(title: "Paper", value: model.binding(\.paperID), options: PrintPaper.all.map { ($0.id, $0.name) })
                    Dial("Brightness", model.binding(\.printExposure), -3...3, home: 0, .stops)
                    Dial("Contrast", model.binding(\.contrast), 0.4...2, home: 1, .percent)
                    Dial("Highlights", model.binding(\.highlights), -2...2, home: 0, .stops)
                    Dial("Shadows", model.binding(\.shadows), -2...2, home: 0, .stops)
                    Dial("Fade", model.binding(\.fade), 0...1, home: 0, .percent)
                    Dial("Scan sharpening", model.binding(\.sharpen), 0...1, home: 0.15, .percent)
                }
                Group_("Frame and scan") {
                    Choice(title: "Film size", value: model.binding(\.format), options: FilmFormat.allCases.map { ($0, $0.title) })
                    Choice(title: "Border", value: model.binding(\.border), options: FilmBorder.allCases.map { ($0, $0.title) })
                    Choice(title: "Crop", value: model.binding(\.aspect), options: CropAspect.allCases.map { ($0, $0.title) })
                    Choice(title: "Scan size", value: model.binding(\.scanSize), options: [(0, "Same as photo"), (2048, "2048 px"), (3000, "3000 px"), (4000, "4000 px"), (6000, "6000 px"), (8000, "8000 px")])
                    Text("Bigger film means finer grain and more crystals to develop.").font(.system(size: 10)).foregroundStyle(.tertiary).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .disabled(model.current == nil)
        .frame(width: 268)
        .background(Color(white: 0.125))
    }
}

/// Drop in a picture and the film, darkroom and grain settings move to resemble it.
struct MatchPanel: View {
    @ObservedObject var model: AppModel
    @State private var over = false
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let m = model.match {
                HStack(alignment: .top, spacing: 10) {
                    if let t = m.thumbnail { Image(nsImage: t).resizable().aspectRatio(contentMode: .fit).frame(maxWidth: 96, maxHeight: 96).clipShape(RoundedRectangle(cornerRadius: 4)) }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(m.references.count > 1 ? "\(m.references.count) pictures" : m.references[0].lastPathComponent).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
                        Text("Closest film: \(m.match.target.stock.name)").font(.system(size: 10)).foregroundStyle(.secondary)
                        Toggle("Colour", isOn: flag(\.colour)); Toggle("Tone", isOn: flag(\.tone)); Toggle("Grain", isOn: flag(\.grain))
                    }.font(.system(size: 11)).controlSize(.mini)
                }
                Dial("Strength", Binding(get: { m.strength }, set: { v in model.updateMatch { $0.strength = v } }), 0...1.5, home: 1, .percent, tip: "How far to go towards the picture.")
                HStack {
                    Button("Save as Film…") { model.showSaveStock = true }
                    Button("Another…") { model.chooseReference() }
                    Button("Remove") { model.removeMatch() }
                }.controlSize(.small)
            } else {
                Button { model.chooseReference() } label: {
                    VStack(spacing: 5) {
                        Image(systemName: "eyedropper.halffull").font(.system(size: 17))
                        Text("Drop a picture you like here").font(.system(size: 11))
                    }
                    .foregroundStyle(over ? .primary : .secondary).frame(maxWidth: .infinity).padding(.vertical, 14)
                    .background(RoundedRectangle(cornerRadius: 7).strokeBorder(over ? Color.accentColor : Color(white: 0.32), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).help("Finds the closest film and adjusts it to resemble the picture. It copies the look, not the exact film.")
            }
            if model.matching { HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Trying every film…").font(.system(size: 11)).foregroundStyle(.secondary) } }
        }
        .dropDestination(for: URL.self) { urls, _ in model.matchLook(of: urls); return true } isTargeted: { over = $0 }
    }
    private func flag(_ k: WritableKeyPath<AppModel.MatchState, Bool>) -> Binding<Bool> {
        Binding(get: { model.match?[keyPath: k] ?? true }, set: { v in model.updateMatch { $0[keyPath: k] = v } })
    }
}

/// Light the film sees besides the photo itself.
struct MoreLight: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let x = model.settings.second {
                HStack {
                    Text(URL(fileURLWithPath: x.path).lastPathComponent).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Remove") { model.settings.second = nil }.controlSize(.small)
                }
                Dial("Balance", part(\.balance), -4...4, home: 0, .stops, tip: "Left favours this photo, right favours the second.")
                Dial("Size", part(\.scale), 0.3...3, home: 1, .times)
                Dial("Across", part(\.x), -1...1, home: 0, .percent, tip: "Or hold ⌥ and drag the photo.")
                Dial("Up and down", part(\.y), -1...1, home: 0, .percent, tip: "Or hold ⌥ and drag the photo.")
                Dial("Turn", part(\.rotation), -180...180, home: 0, .plain)
                HStack {
                    Toggle("Flip", isOn: part(\.flip))
                    Toggle("Halve exposure", isOn: part(\.halve)).help("Gives each photo half the light, as you would in a camera, so the frame isn't washed out.")
                }.font(.system(size: 11)).controlSize(.small)
            } else {
                Text("Double exposure").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            HStack {
                Menu(model.settings.second == nil ? "Add Photo" : "Change Photo") {
                    ForEach(model.photos.filter { $0.id != model.selection }) { p in Button(p.url.lastPathComponent) { model.addSecond(p.url) } }
                    Divider()
                    Button("Choose File…") { model.chooseSecond() }
                }.fixedSize()
                Button("Surprise Me") { model.surprise() }.disabled(model.photos.count < 2).help("Double-exposes a random photo from the strip")
            }.controlSize(.small)
            Dial("Light leak", model.binding(\.leak), 0...1, home: 0, .percent, tip: "Stray light through the back of the camera. It reaches the film before development, so it gets grain and halation too.")
            if model.settings.leak > 0 { Button("New Leak") { model.settings.leakSeed &+= 1 }.controlSize(.small) }
        }
    }
    private func part<T>(_ k: WritableKeyPath<SecondExposure, T>) -> Binding<T> {
        Binding(get: { (model.settings.second ?? SecondExposure(path: ""))[keyPath: k] }, set: { v in if var x = model.settings.second { x[keyPath: k] = v; model.settings.second = x } })
    }
}
