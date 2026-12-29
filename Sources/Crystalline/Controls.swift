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
    let tip: String

    init(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, home: Double, _ units: Units, tip: String) {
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
        .help(tip + "\nDouble-click the name to reset.")
    }
}

struct Group_<Content: View>: View {
    let title: String
    let tip: String, note: String?
    @AppStorage private var open: Bool
    @ViewBuilder let content: Content
    /// `note` shows beside the title while the section is closed.
    init(_ title: String, open: Bool = true, tip: String, note: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title; self.tip = tip; self.note = note; self.content = content()
        _open = AppStorage(wrappedValue: open, "section.\(title)")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Button { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } } label: {
                HStack {
                    Text(title).font(.system(size: 12, weight: .semibold))
                    Spacer()
                    if let note, !open { Text(note).font(.system(size: 11)).foregroundStyle(.secondary) }
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary).rotationEffect(.degrees(open ? 90 : 0))
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(tip)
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
    let tip: String
    var body: some View {
        HStack {
            Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
            Spacer()
            Picker(title, selection: $value) { ForEach(options, id: \.0) { Text($0.1).tag($0.0) } }
                .labelsHidden().controlSize(.small).frame(maxWidth: 160)
        }
        .contentShape(Rectangle()).help(tip)
    }
}

struct Inspector: View {
    @ObservedObject var model: AppModel
    private var s: DevelopSettings { model.settings }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                Group_("Light", tip: "The light that reaches the film, before any film is involved.") {
                    Choice(title: "White balance", value: model.binding(\.whiteBalance), options: WhiteBalanceMode.allCases.map { ($0, $0 == .film ? "Film's (\(Int(s.stock.balance)) K)" : $0.title) },
                           tip: "Which light counts as white.\nAs shot: what your camera chose.\nFilm's: the light this film was made for, so other light keeps its colour, as it would on real film.\nCustom: set it yourself.")
                    if s.whiteBalance == .custom {
                        Dial("Temperature", model.binding(\.temperature), 2000...12000, home: 5500, .kelvin, tip: "The colour of light that should look neutral. Right makes the photo warmer, left cooler.")
                        Dial("Tint", model.binding(\.tint), -100...100, home: 0, .plain, tip: "Corrects a green or magenta cast in the light. Right is more magenta, left more green.")
                    }
                    Toggle("Meter automatically", isOn: model.binding(\.autoMeter)).font(.system(size: 11)).controlSize(.small)
                        .help("Picks a starting exposure from the photo, like a camera's light meter. Exposure then adds to it. Turn it off to use the light exactly as recorded, for example to keep a series consistent.")
                    Dial("Exposure", model.binding(\.exposure), -4...4, home: 0, .stops, tip: "Makes the photo brighter or darker by changing the light that reaches the film, in stops. Start here if a photo is too dark or too bright.\nOverexpose, under Film, changes the film's character but keeps the brightness. Brightness, under Print, works after the film.")
                    Dial("Light sources", model.binding(\.lightBoost), 0...4, home: 1, .percent, tip: "Cameras cut off very bright lights. This gives lamps, sun and reflections their strength back, so they glow on film. It mostly shows through halation.")
                    Dial("Soft lens", model.binding(\.lensSoftness), 0...2, home: 0, .percent, tip: "A diffusion filter on the lens. Highlights glow, detail softens and shadows turn misty, whichever film you use.\nSoftness, under Grain, only changes the grain.")
                }
                Group_("Grain", tip: "The crystals that make up the picture.") {
                    Dial("Amount", model.binding(\.grainAmount), 0...3, home: 1, .percent, tip: "How strongly the grain shows. The crystals stay the same size. For coarser grain, use Crystal size.")
                    Dial("Crystal size", model.binding(\.grainSize), 0.6...4, home: 1, .times, tip: "Bigger crystals make coarser grain, like a faster film, and are quicker to develop. For the same grain but fainter or stronger, use Amount.")
                    if s.stock.layerCount == 3 {
                        Dial("Colour in grain", model.binding(\.colorGrain), 0...1.5, home: 1, .percent, tip: "0% makes the grain grey, like black and white film.")
                    }
                    Dial("Softness", model.binding(\.grainSoftness), 0.5...1.6, home: 1, .percent, tip: "Size of the dye cloud around each crystal. Low is a little crisper, high a little smoother. Judge it at 100%.")
                    Dial("Irregularity", model.binding(\.grainVariation), 0...2, home: 1, .percent, tip: "How much the crystals vary in size. Low is modern and even. High is old-fashioned and clumpy.")
                    Button("New Grain Pattern") { model.settings.seed &+= 1 }.controlSize(.small).help("Scatters the crystals differently, like the next frame on the roll. The look stays the same.")
                }
                Group_("Film", tip: "How the film is exposed and developed.") {
                    Dial("Overexpose", model.binding(\.overexpose), -2...4, home: 0, .stops, tip: "Gives the film more light, then prints it back to normal, so the photo stays about as bright. Right gives deeper blacks and slightly stronger grain. Left gives greyer, flatter shadows and softer grain. Slide film reacts much more strongly.\nTo make the photo brighter or darker, use Exposure, under Light.")
                    Dial("Push / pull", model.binding(\.push), -2...3, home: 0, .stops, tip: "Right is pushing: the film gets less light and develops for longer, for more contrast, stronger grain and darker shadows. Left is pulling: softer contrast, finer grain and more open shadows. The middle tones stay about as bright.\nContrast, under Print, leaves the film itself alone.")
                    Dial("Halation", model.binding(\.halation), 0...6, home: 1, .percent, tip: "The glow around bright things, from light bouncing off the back of the film. Its colour and strength depend on the film.\nSoft lens, under Light, glows the same way on any film.")
                    Dial("Halation spread", model.binding(\.halationSize), 0.4...4, home: 1, .times, tip: "How far the glow reaches. Halation sets how strong it is.")
                    if s.stock.layerCount == 3 {
                        Dial("Colour separation", model.binding(\.coupling), 0...2, home: 1, .percent, tip: "Chemistry between the film's layers that makes colours purer. It acts while the film develops. Saturation, under Colour, acts evenly on the finished print.")
                    }
                    Dial("Edge effect", model.binding(\.adjacency), 0...3, home: 1, .percent, tip: "Developer running out along edges, which adds bite. Scan sharpening, under Print, is finer and sharpens the grain too.")
                }
                Group_("Match a picture", tip: "Copy the look of a picture you like.") { MatchPanel(model: model) }
                Group_("More light", tip: "Light the film sees besides the photo: a second photo or a leak.") { MoreLight(model: model) }
                Group_("Colour", tip: "Colour balance of the print, after the film is developed.") {
                    Dial("Warmth", model.binding(\.warmth), -1.5...1.5, home: 0, .stops, tip: "Right is more golden, left is bluer. This tints the finished print. White balance, under Light, changes what the film sees.")
                    Dial("Green – magenta", model.binding(\.printTint), -1.5...1.5, home: 0, .stops, tip: "Left is greener, right is more magenta. Handy for a cast that Warmth can't fix.")
                    if s.stock.layerCount == 3 { Dial("Saturation", model.binding(\.saturation), 0...2, home: 1, .percent, tip: "How strong the colours are. 0% is black and white.") }
                    Dial("Red light", model.binding(\.red), -1...1, home: 0, .stops, tip: "Fine control of one colour. Right adds red, left adds cyan. Try Warmth first.")
                    Dial("Green light", model.binding(\.green), -1...1, home: 0, .stops, tip: "Fine control of one colour. Right adds green, left adds magenta.")
                    Dial("Blue light", model.binding(\.blue), -1...1, home: 0, .stops, tip: "Fine control of one colour. Right adds blue, left adds yellow.")
                }
                Group_("Print", tip: "How the developed film becomes a picture.") {
                    Choice(title: "Paper", value: model.binding(\.paperID), options: PrintPaper.all.map { ($0.id, $0.name) }, tip: "What the film is printed on. Each has its own contrast, colour and depth of black.")
                    Dial("Brightness", model.binding(\.printExposure), -3...3, home: 0, .stops, tip: "Makes the finished print brighter or darker. The film has already been developed, so this is like printing it lighter or darker. Exposure, under Light, changes what the film records.")
                    Dial("Contrast", model.binding(\.contrast), 0.4...2, home: 1, .percent, tip: "The difference between light and dark in the print. Higher also makes grain stand out.")
                    Dial("Highlights", model.binding(\.highlights), -2...2, home: 0, .stops, tip: "Only the bright parts. Left brings back a pale sky, right brightens it.")
                    Dial("Shadows", model.binding(\.shadows), -2...2, home: 0, .stops, tip: "Only the dark parts. Right opens them up, left deepens them.")
                    Dial("Fade", model.binding(\.fade), 0...1, home: 0, .percent, tip: "Turns blacks grey and whites slightly dull, like an old print.")
                    Dial("Scan sharpening", model.binding(\.sharpen), 0...1, home: 0.15, .percent, tip: "Sharpens the finished scan, grain included.")
                }
                Group_("Frame and scan", tip: "The piece of film, and the picture you get from it.") {
                    Choice(title: "Film size", value: model.binding(\.format), options: FilmFormat.allCases.map { ($0, $0.title) }, tip: "How big the piece of film is. The same photo on bigger film has finer grain and takes longer to develop. Your photo isn't cropped.")
                    Choice(title: "Border", value: model.binding(\.border), options: FilmBorder.allCases.map { ($0, $0.title) }, tip: "Shows the edge of the film around the photo.")
                    Choice(title: "Crop", value: model.binding(\.aspect), options: CropAspect.allCases.map { ($0, $0.title) }, tip: "Shape of the photo, cut from the middle.")
                    Choice(title: "Scan size", value: model.binding(\.scanSize), options: [(0, "Same as photo"), (2048, "2048 px"), (3000, "3000 px"), (4000, "4000 px"), (6000, "6000 px"), (8000, "8000 px")], tip: "Long side of the finished picture. The grain on the film stays the same, but a bigger scan shows it in more detail.")
                    Text("Bigger film means finer grain and more crystals to develop.").font(.system(size: 10)).foregroundStyle(.tertiary).frame(maxWidth: .infinity, alignment: .leading)
                }
                if model.usesRaw {
                    Group_("Advanced", open: false, tip: "How RAW photos are read. Most photos never need this.", note: s.rawMode == .linear ? nil : s.rawMode.title) {
                        Picker("RAW", selection: model.binding(\.rawMode)) { ForEach(RawMode.allCases, id: \.self) { Text($0.title).tag($0) } }
                            .pickerStyle(.segmented).labelsHidden().controlSize(.small).contentShape(Rectangle())
                            .help("""
                                Who handles a RAW photo before the film does.
                                Linear RAW, the normal one: the film gets the camera's own light, untouched. It's closest to real film, but very bright skies can burn out to white.
                                macOS RAW: Apple finishes the photo first. It calms bright skies, lifts shadows and sharpens, then the film goes on top.
                                Sliders set for one mode rarely suit the other, so expect to adjust them after switching.
                                """)
                    }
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
                        Toggle("Colour", isOn: flag(\.colour)).help("Take the picture's colours.")
                        Toggle("Tone", isOn: flag(\.tone)).help("Take its brightness and contrast.")
                        Toggle("Grain", isOn: flag(\.grain)).help("Take its grain.")
                    }.font(.system(size: 11)).controlSize(.mini)
                }
                Dial("Strength", Binding(get: { m.strength }, set: { v in model.updateMatch { $0.strength = v } }), 0...1.5, home: 1, .percent, tip: "How far to go towards the picture. Past 100% exaggerates its look.")
                HStack {
                    Button("Save as Film…") { model.showSaveStock = true }.help("Keeps this look as a film of your own, in the list on the left.")
                    Button("Another…") { model.chooseReference() }.help("Match a different picture instead.")
                    Button("Remove") { model.removeMatch() }.help("Takes the match off again. Your other changes stay.")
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
                Dial("Size", part(\.scale), 0.3...3, home: 1, .times, tip: "How big the second photo is on the frame.")
                Dial("Across", part(\.x), -1...1, home: 0, .percent, tip: "Or hold ⌥ and drag the photo.")
                Dial("Up and down", part(\.y), -1...1, home: 0, .percent, tip: "Or hold ⌥ and drag the photo.")
                Dial("Turn", part(\.rotation), -180...180, home: 0, .plain, tip: "Rotates the second photo, in degrees.")
                HStack {
                    Toggle("Flip", isOn: part(\.flip)).help("Mirrors the second photo left to right.")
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
                }.fixedSize().help("Puts a second photo on the same piece of film. Its light adds to this one's, so it shows best in the dark parts.")
                Button("Surprise Me") { model.surprise() }.disabled(model.photos.count < 2).help("Double-exposes a random photo from the strip")
            }.controlSize(.small)
            Dial("Light leak", model.binding(\.leak), 0...1, home: 0, .percent, tip: "Stray light through the back of the camera. It reaches the film before development, so it gets grain and halation too.")
            if model.settings.leak > 0 { Button("New Leak") { model.settings.leakSeed &+= 1 }.help("Lets the light in somewhere else.").controlSize(.small) }
        }
    }
    private func part<T>(_ k: WritableKeyPath<SecondExposure, T>) -> Binding<T> {
        Binding(get: { (model.settings.second ?? SecondExposure(path: ""))[keyPath: k] }, set: { v in if var x = model.settings.second { x[keyPath: k] = v; model.settings.second = x } })
    }
}
