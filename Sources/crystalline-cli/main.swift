import CoreGraphics
import Foundation
import CrystallineCore

/// What is wrong with a JSON file, without Swift's own wording.
func explain(_ e: Error) -> String {
    func at(_ c: DecodingError.Context) -> String { c.codingPath.isEmpty ? "" : " at “\(c.codingPath.map { $0.intValue.map { "\($0 + 1)" } ?? $0.stringValue }.joined(separator: "."))”" }
    switch e as? DecodingError {
    case .keyNotFound(let k, let c)?: return "“\(k.stringValue)” is missing\(at(c))."
    case .typeMismatch(_, let c)?, .valueNotFound(_, let c)?: return "there is a value of the wrong kind\(at(c))."
    case .dataCorrupted(let c)?: return c.codingPath.isEmpty ? "it isn't valid JSON." : "\(c.debugDescription)\(at(c))."
    default: return e.localizedDescription
    }
}

func fail(_ m: String) -> Never { FileHandle.standardError.write(Data((m + "\n").utf8)); exit(1) }

let usage = """
usage: crystalline-cli INPUT -o OUTPUT [--stock ID] [--paper ID] [--format half|full35|medium645|medium67|large45|pocket110]
                   [--size LONG_EDGE] [--settings FILE.json] [--set key=number ...]
                   [--border edge|bleed|carrier] [--with SECOND_PHOTO] [--match PICTURE ...] [--soft 0-2]
                   [--raw linear|macos] [--proof]
       crystalline-cli --sheet INPUT ... -o OUTPUT      one photo on every film, or several on one contact sheet
       crystalline-cli --list
  --set accepts any number in the settings file, e.g. grainSize=1.5 halation=2 contrast=1.1
  --soft puts a diffusion filter on the lens; 1 is normal
  --raw macos lets macOS finish a RAW before the film sees it; linear, the normal way, uses the sensor's own light
  --proof skips the crystals (fast, no grain)
"""
var args = Array(CommandLine.arguments.dropFirst())
if args.isEmpty || args.contains("--help") || args.contains("-h") { print(usage + "\n" + Auto.usage); exit(0) }
if ["auto", "look", "develop", "taste"].contains(args[0]) {
    do { try Auto.run(args[0], Array(args.dropFirst())); exit(0) } catch { fail(error.localizedDescription) }
}
if args.contains("--list") {
    for s in FilmStock.builtIn { print("\(s.id.padding(toLength: 16, withPad: " ", startingAt: 0)) \(s.name) – \(s.blurb)") }
    print("papers: " + PrintPaper.all.map(\.id).joined(separator: ", ")); exit(0)
}
// The settings file goes underneath the other options, wherever it was typed.
var settings = DevelopSettings()
if let i = args.firstIndex(of: "--settings") {
    guard i + 1 < args.count else { fail("--settings needs a value") }
    guard let d = try? Data(contentsOf: URL(fileURLWithPath: args[i + 1])) else { fail("I can't open \(args[i + 1]).") }
    do { settings = try JSONDecoder().decode(DevelopSettings.self, from: d) } catch { fail("\(args[i + 1]) isn't a settings file I can read: \(explain(error))") }
    args.removeSubrange(i...i + 1)
}
var input: String?, output: String?, proof = false
var numbers: [(String, Double)] = [], references: [URL] = [], inputs: [URL] = [], sheet = false
while !args.isEmpty {
    let a = args.removeFirst()
    func next() -> String { if args.isEmpty { fail("\(a) needs a value") }; return args.removeFirst() }
    switch a {
    case "-o": output = next()
    case "--stock":
        let id = next()
        guard let s = FilmStock.builtIn.first(where: { $0.id == id }) else { fail("Unknown stock \(id). Try --list.") }
        settings.stock = s
    case "--paper":
        let id = next()
        guard PrintPaper.all.contains(where: { $0.id == id }) else { fail("Unknown paper \(id). Try --list.") }
        settings.paperID = id
    case "--format": guard let f = FilmFormat(rawValue: next()) else { fail("Unknown format.") }; settings.format = f
    case "--border": guard let b = FilmBorder(rawValue: next()) else { fail("Unknown border.") }; settings.border = b
    case "--with": settings.second = SecondExposure(path: URL(fileURLWithPath: next()).path)
    case "--soft": guard let v = Double(next()), (0...2).contains(v) else { fail("--soft wants a number from 0 to 2") }; settings.lensSoftness = v
    case "--raw": guard let r = RawMode(rawValue: next()) else { fail("--raw wants linear or macos") }; settings.rawMode = r
    case "--match": references.append(URL(fileURLWithPath: next()))
    case "--size": guard let n = Int(next()), (16...20000).contains(n) else { fail("--size wants a number of pixels from 16 to 20000") }; settings.scanSize = n
    case "--set":
        let kv = next().split(separator: "=")
        guard kv.count == 2, let v = Double(kv[1]) else { fail("--set wants key=number") }
        numbers.append((String(kv[0]), v))
    case "--proof": proof = true
    case "--sheet": sheet = true
    default:
        if a.hasPrefix("-") { fail("Unknown option \(a).\n\(usage)") }
        input = a; inputs.append(URL(fileURLWithPath: a))
    }
}
guard let input, let output else { fail(usage) }
guard let format: ExportFormat = ["jpg": .jpeg, "jpeg": .jpeg, "png": .png, "tif": .tiff, "tiff": .tiff, "heic": .heic][URL(fileURLWithPath: output).pathExtension.lowercased()] else { fail("The output has to end in .jpg, .heic, .png or .tif.") }
if !sheet, inputs.count > 1 { fail("One photo at a time, or use --sheet for a contact sheet.") }
do { try Exporter.check(URL(fileURLWithPath: output), source: nil) } catch { fail(error.localizedDescription) }
for u in inputs + references + [settings.second.map { URL(fileURLWithPath: $0.path) }].compactMap({ $0 }) where URL(fileURLWithPath: output).isSameFile(as: u) {
    fail("That would replace your photo \(u.lastPathComponent). Choose another name for the output.")
}
do {
    if !numbers.isEmpty {
        var d = try JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as! [String: Any]
        for (k, v) in numbers { guard d[k] is NSNumber else { fail("Unknown setting \(k)") }; d[k] = v }
        settings = try JSONDecoder().decode(DevelopSettings.self, from: JSONSerialization.data(withJSONObject: d))
    }
    let gpu = try GPU.shared.get()
    let src = URL(fileURLWithPath: input), dst = URL(fileURLWithPath: output)
    if sheet {
        let shots = inputs.count == 1 ? FilmStock.builtIn.map { s -> SheetFrame in
            var look = settings; look.stock = s; return SheetFrame(id: s.id, url: src, settings: look, number: 1)
        } : inputs.map { SheetFrame(id: $0.path, url: $0, settings: settings, number: 1) }
        let widths = shots.map { FilmFrame.stripWidth(aspect: ContactSheet.aspect(of: $0.url, $0.settings) ?? 1.5) }
        let (rects, size) = ContactSheet.layout(widths), engine = FilmEngine(gpu: gpu), height = 700
        var loader = try PhotoLoader(url: src), done: [(image: CGImage, rect: CGRect, mark: GreaseMark, seed: Int, label: String?)] = []
        for (i, shot) in shots.enumerated() {
            var f = shot; f.number = i + 1
            if loader.url != f.url { loader = try PhotoLoader(url: f.url) }
            let image = try ContactSheet.render(f, offset: rects[i].minX - ContactSheet.margin, height: height, engine: engine, loader: loader)
            done.append((image, rects[i], .none, i, nil))
        }
        let title = inputs.count == 1 ? src.deletingPathExtension().lastPathComponent + ", every film" : settings.stock.name
        guard let image = ContactSheet.compose(done, size: size, title: title, scale: Double(height) / ContactSheet.rowHeight) else { fail("Couldn't make the sheet.") }
        var o = ExportOptions(); o.format = format
        try ContactSheet.write(image, to: dst, options: o)
        print("\(done.count) frames, \(image.width)×\(image.height)"); exit(0)
    }
    if !references.isEmpty {
        let m = try LookMatch.fit(photo: src, settings: settings, to: references.map(LookStats.read))
        settings = m.applied(to: settings, strength: 1, colour: true, tone: true, grain: true)
        print(String(format: "matched: brightness %+.2f contrast %.2f fade %.2f highlights %+.2f shadows %+.2f warmth %+.2f tint %+.2f saturation %.2f grain %.2fx %.0f%%", settings.printExposure, settings.contrast, settings.fade, settings.highlights, settings.shadows, settings.warmth, settings.printTint, settings.saturation, settings.grainSize, settings.grainAmount * 100))
    }
    let engine = FilmEngine(gpu: gpu)
    let scene = try PhotoLoader(url: src).scene(settings)
    try engine.load(scene)
    let t = Date()
    try engine.render(settings, crystals: !proof)
    let secs = Date().timeIntervalSince(t)
    var o = ExportOptions()
    o.format = format
    try Exporter.save(engine, source: src, to: dst, options: o, settings: settings)
    let n = proof ? "no crystals" : String(format: "%.1f billion crystals", engine.crystalCount(settings) / 1e9)
    print(String(format: "%@: %d×%d, %@, %.2f s, meter %+.2f stops", settings.stock.name, engine.size.width, engine.size.height, n, secs, scene.meter))
} catch { fail(error.localizedDescription) }
