import CoreGraphics
import CoreImage
import Foundation
import ImageIO

/// One photo's treatment, small enough for a person or an AI to write by hand.
/// Every number is a change from the film's own look, so an empty recipe is a sensible print.
public struct Recipe: Codable, Equatable, Sendable {
    /// Number of the photo this is for, counting from 1.
    public var photo: Int
    public var stock: String
    public var paper = "scan"
    public var format = "full35"
    /// How a RAW is read, `linear` or `macos`. The person chooses it, not the AI; nil leaves it as it was.
    public var raw: String?
    public var numbers: [String: Double] = [:]
    /// What the photo shows and needs, in a sentence.
    public var sees = ""
    /// Why this treatment suits it.
    public var why = ""

    public init(photo: Int, stock: String) { self.photo = photo; self.stock = stock }

    /// A control the recipe can set. Ranges are narrower than the app's, to stay in good taste.
    public struct Control: Sendable {
        public let key: String, range: ClosedRange<Double>, home: Double, help: String
        let path: WritableKeyPath<DevelopSettings, Double> & Sendable
    }

    public static let controls: [Control] = [
        .init(key: "exposure", range: -2...2, home: 0, help: "stops of light on the film, on top of the automatic meter. Positive is brighter. Use it to place the subject, not the average.", path: \.exposure),
        .init(key: "overexpose", range: -1...3, home: 0, help: "extra light printed back to normal: deeper blacks and slightly stronger grain. Below 0: greyer, flatter shadows and softer grain. Overall brightness stays. Slide film reacts much more strongly.", path: \.overexpose),
        .init(key: "push", range: -1...2, home: 0, help: "push development in stops: more contrast, stronger grain, darker shadows. Below 0 (pull): softer contrast, finer grain, more open shadows. Middle tones stay as bright.", path: \.push),
        .init(key: "brightness", range: -1.5...1.5, home: 0, help: "print brightness in stops, after the film. Positive is brighter.", path: \.printExposure),
        .init(key: "contrast", range: 0.6...1.5, home: 1, help: "print contrast multiplier.", path: \.contrast),
        .init(key: "highlights", range: -1.5...1.5, home: 0, help: "stops. Negative recovers skies, positive opens them.", path: \.highlights),
        .init(key: "shadows", range: -1.5...1.5, home: 0, help: "stops. Positive lifts shadows, negative deepens them.", path: \.shadows),
        .init(key: "fade", range: 0...0.8, home: 0, help: "lifted, matte blacks.", path: \.fade),
        .init(key: "warmth", range: -1...1, home: 0, help: "white balance of the print in stops. Positive is warmer, negative is cooler.", path: \.warmth),
        .init(key: "tint", range: -0.8...0.8, home: 0, help: "positive is magenta, negative is green.", path: \.printTint),
        .init(key: "saturation", range: 0.3...1.6, home: 1, help: "colour strength multiplier. Ignored by black and white film.", path: \.saturation),
        .init(key: "grainSize", range: 0.6...3, home: 1, help: "crystal size multiplier. Bigger is coarser.", path: \.grainSize),
        .init(key: "grainAmount", range: 0...2.5, home: 1, help: "how strongly grain prints.", path: \.grainAmount),
        .init(key: "halation", range: 0...4, home: 1, help: "glow around bright lights, relative to what this film does by itself. Usually red; some films glow in other colours, as their descriptions say. Coloured halos show best around white lights, windows and sparkling water.", path: \.halation),
        .init(key: "lightSources", range: 0...3, home: 1, help: "restores the brightness of clipped lamps and sun, which feeds halation.", path: \.lightBoost),
        .init(key: "softLens", range: 0...1.5, home: 0, help: "diffusion filter on the lens: glowing highlights, gentler detail and misty shadows. 0 is off, 0.5 is gentle, 1 is clearly soft. It lowers contrast. Suits backlight, portraits and night lamps; leave at 0 unless it helps the brief.", path: \.lensSoftness),
        .init(key: "lightLeak", range: 0...0.8, home: 0, help: "stray light from the camera's edge. Leave at 0 unless the brief asks for it.", path: \.leak),
    ]

    /// Papers worth offering; the flat one is for grading elsewhere.
    static let papers = PrintPaper.all.filter { $0.id != "flat" }

    private struct Key: CodingKey {
        var stringValue: String; var intValue: Int? { nil }
        init(_ s: String) { stringValue = s }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: Key.self)
        photo = try c.decode(Int.self, forKey: Key("photo")); stock = try c.decode(String.self, forKey: Key("stock"))
        paper = try c.decodeIfPresent(String.self, forKey: Key("paper")) ?? paper
        format = try c.decodeIfPresent(String.self, forKey: Key("format")) ?? format
        raw = try c.decodeIfPresent(String.self, forKey: Key("raw"))
        sees = try c.decodeIfPresent(String.self, forKey: Key("sees")) ?? ""
        why = try c.decodeIfPresent(String.self, forKey: Key("why")) ?? ""
        for k in Self.controls { if let v = try c.decodeIfPresent(Double.self, forKey: Key(k.key)) { numbers[k.key] = v } }
    }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: Key.self)
        try c.encode(photo, forKey: Key("photo")); try c.encode(sees, forKey: Key("sees")); try c.encode(why, forKey: Key("why"))
        try c.encode(stock, forKey: Key("stock")); try c.encode(paper, forKey: Key("paper")); try c.encode(format, forKey: Key("format"))
        try c.encodeIfPresent(raw, forKey: Key("raw"))
        for k in Self.controls { try c.encode((value(k) * 1000).rounded() / 1000, forKey: Key(k.key)) }
    }
    /// A control's value, held inside its range.
    public func value(_ c: Control) -> Double {
        let v = numbers[c.key] ?? c.home
        return v.isFinite ? min(c.range.upperBound, max(c.range.lowerBound, v)) : c.home
    }

    /// Lays the recipe over `base`, which carries choices the recipe doesn't make (crop, scan size, border).
    public func settings(stocks: [FilmStock], base: DevelopSettings = DevelopSettings()) throws -> DevelopSettings {
        guard let film = stocks.first(where: { $0.id == stock }) else { throw EngineError("Photo \(photo): there is no film called “\(stock)”.") }
        guard PrintPaper.all.contains(where: { $0.id == paper }) else { throw EngineError("Photo \(photo): there is no paper called “\(paper)”.") }
        guard let size = FilmFormat(rawValue: format) else { throw EngineError("Photo \(photo): there is no film size called “\(format)”.") }
        var s = base
        s.stock = film; s.paperID = paper; s.format = size
        if let raw {
            guard let mode = RawMode(rawValue: raw) else { throw EngineError("Photo \(photo): there is no RAW mode called “\(raw)”.") }
            s.rawMode = mode
        }
        for c in Self.controls { s[keyPath: c.path] = value(c) }
        return s
    }

    /// The controls that differ from the film's own look, for people to read.
    public var summary: String {
        Self.controls.compactMap { c in
            let v = value(c)
            return abs(v - c.home) < 0.005 ? nil : "\(c.key) \(c.home == 0 && v > 0 ? "+" : "")\(String(format: "%.2f", v))"
        }.joined(separator: ", ")
    }
}

/// Recipes for a set of photos that belong together.
public struct Plan: Codable, Equatable, Sendable {
    /// The look that ties the set together.
    public var look: String
    public var recipes: [Recipe]
    /// Where the photos are; only in saved plans, never sent to an AI.
    public var files: [String]?
    public init(look: String, recipes: [Recipe], files: [String]? = nil) { self.look = look; self.recipes = recipes; self.files = files }

    /// Exactly one usable recipe for every photo, in order.
    public func checked(for photos: ClosedRange<Int>, stocks: [FilmStock]) throws -> Plan {
        var out = self
        out.recipes = try photos.map { n in
            let r = recipes.filter { $0.photo == n }
            guard r.count == 1 else { throw EngineError(r.isEmpty ? "Photo \(n) has no recipe." : "Photo \(n) has \(r.count) recipes.") }
            _ = try r[0].settings(stocks: stocks)
            return r[0]
        }
        return out
    }

    /// JSON Schema for the part an AI writes.
    public static func schema(stocks: [FilmStock]) -> [String: Any] {
        var p: [String: Any] = [
            "photo": ["type": "integer", "description": "Number of the photo, as labelled."],
            "sees": ["type": "string", "description": "What the photo shows, how it is lit, and what matters most in it. One sentence."],
            "why": ["type": "string", "description": "Why this treatment suits it. One sentence."],
            "stock": ["type": "string", "enum": stocks.map(\.id)],
            "paper": ["type": "string", "enum": Recipe.papers.map(\.id)],
            "format": ["type": "string", "enum": FilmFormat.allCases.map(\.rawValue), "description": "Film size. Smaller film shows more grain."],
        ]
        for c in Recipe.controls { p[c.key] = ["type": "number", "description": "\(c.range.lowerBound) to \(c.range.upperBound), normally \(c.home). \(c.help)"] }
        let order = ["photo", "sees", "why", "stock", "paper", "format"] + Recipe.controls.map(\.key)
        let recipe: [String: Any] = ["type": "object", "properties": p, "required": order, "additionalProperties": false]
        return ["type": "object", "additionalProperties": false, "required": ["look", "recipes"], "properties": [
            "look": ["type": "string", "description": "The look that ties the set together, in one or two sentences."],
            "recipes": ["type": "array", "items": recipe, "description": "Exactly one for every photo."]]]
    }
}

/// What Crystalline can measure about a photo, to go with looking at it.
public struct PhotoReading: Sendable {
    public var isRaw: Bool
    /// How the RAW was read for these measurements.
    public var rawMode: RawMode
    public var width: Int, height: Int
    /// Stops the automatic meter adds.
    public var meter: Double
    /// Scene brightness in stops from middle grey after metering, at the 5, 50 and 95th percentiles.
    public var shadows: Double, middle: Double, highlights: Double
    /// Share of the frame brighter than film white and darker than film black.
    public var bright: Double, dark: Double

    public init(_ loader: PhotoLoader, raw: RawMode = .linear) throws {
        var s = DevelopSettings(); s.rawMode = raw
        let scene = try loader.scene(s, maxLong: 400)
        let (px, w, h) = try GPU.shared.get().pixels(scene.image, long: 400)
        let k = exp2(scene.meter)
        var stops = [Double](); stops.reserveCapacity(w * h)
        for i in stride(from: 0, to: px.count, by: 4) {
            let y = 0.229 * Double(px[i]) + 0.692 * Double(px[i + 1]) + 0.079 * Double(px[i + 2])
            stops.append(log2(max(1e-4, y * k) / 0.18))
        }
        stops.sort()
        func q(_ f: Double) -> Double { stops[min(stops.count - 1, Int(f * Double(stops.count)))] }
        loader.forget()
        isRaw = loader.isRaw; rawMode = raw; width = Int(loader.nativeSize.width); height = Int(loader.nativeSize.height); meter = scene.meter
        shadows = q(0.05); middle = q(0.5); highlights = q(0.95)
        bright = Double(stops.filter { $0 > 2.5 }.count) / Double(stops.count); dark = Double(stops.filter { $0 < -5 }.count) / Double(stops.count)
    }

    public var text: String {
        String(format: "%@, %d×%d. After metering (%+.1f stops), shadows sit at %+.1f, the middle at %+.1f and highlights at %+.1f stops from middle grey. %.0f%% of the frame is near white, %.0f%% near black.",
               isRaw ? (rawMode == .linear ? "RAW" : "RAW finished by macOS first, so like a finished JPEG it already has a camera look") : "finished JPEG or similar, so it already has a camera look", width, height, meter, shadows, middle, highlights, bright * 100, dark * 100)
    }
}

/// Small pictures for looking at. They carry no metadata: no location, date, camera or file name.
public enum Preview {
    public static func jpeg(_ image: CGImage, quality: Double = 0.85) throws -> Data {
        // Redrawing keeps the pixels and nothing else.
        guard let c = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw EngineError("Couldn't make a preview.") }
        c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = NSMutableData()
        guard let plain = c.makeImage(), let d = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { throw EngineError("Couldn't make a preview.") }
        CGImageDestinationAddImage(d, plain, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(d) else { throw EngineError("Couldn't make a preview.") }
        return data as Data
    }

    /// The photo as the camera shows it.
    public static func original(_ url: URL, long: Int) throws -> CGImage {
        guard let i = PhotoLoader.thumbnail(url, size: long) else { throw EngineError("Can't read \(url.lastPathComponent).") }
        return i
    }

    /// The photo developed by the real engine, small. Grain can't be seen at this size, so it is
    /// left out; `detail` shows it.
    public static func developed(_ loader: PhotoLoader, _ settings: DevelopSettings, engine: FilmEngine, long: Int) throws -> CGImage {
        var s = settings; s.scanSize = 0
        try engine.load(loader.scene(s, maxLong: long)); try engine.render(s, crystals: false)
        return try image(engine)
    }

    /// The middle of the finished print at full size, crystals and all.
    public static func detail(_ loader: PhotoLoader, _ settings: DevelopSettings, engine: FilmEngine, side: Int) throws -> CGImage {
        var s = settings; s.border = .none; s.leak = 0
        var scene = try loader.scene(s)
        let e = scene.image.extent, w = min(Double(side), e.width), h = min(Double(side), e.height)
        let r = CGRect(x: (e.midX - w / 2).rounded(.down), y: (e.midY - h / 2).rounded(.down), width: w.rounded(.down), height: h.rounded(.down))
        scene.microns = s.format.longSide / Double(max(e.width, e.height))
        scene.image = scene.image.cropped(to: r).transformed(by: CGAffineTransform(translationX: -r.minX, y: -r.minY))
        try engine.load(scene); try engine.render(s)
        return try image(engine)
    }

    private static func image(_ engine: FilmEngine) throws -> CGImage {
        guard let i = engine.image(), let cg = try GPU.shared.get().ci.createCGImage(i, from: i.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) else { throw EngineError("Couldn't make a test print.") }
        return cg
    }

    /// Pictures side by side on dark grey, all the same height.
    public static func row(_ pictures: [CGImage], height: Int) -> CGImage? {
        let widths = pictures.map { max(1, $0.width * height / $0.height) }, gap = max(4, height / 60), W = widths.reduce(0, +) + gap * (pictures.count - 1)
        guard let c = CGContext(data: nil, width: W, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.setFillColor(gray: 0.16, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: W, height: height)); c.interpolationQuality = .high
        var x = 0
        for (p, w) in zip(pictures, widths) { c.draw(p, in: CGRect(x: x, y: 0, width: w, height: height)); x += w + gap }
        return c.makeImage()
    }

    /// The original, the print, and optionally a piece of the print at full size.
    public static func comparison(_ url: URL, _ loader: PhotoLoader, _ settings: DevelopSettings, engine: FilmEngine, height: Int, detail zoom: Bool) throws -> CGImage {
        var all = [try original(url, long: 1000), try developed(loader, settings, engine: engine, long: 1000)]
        if zoom { all.append(try detail(loader, settings, engine: engine, side: height)) }
        guard let out = row(all, height: height) else { throw EngineError("Couldn't make a comparison.") }
        return out
    }

    /// Before-and-after pairs in two columns.
    public static func overview(_ pairs: [CGImage]) -> CGImage? {
        let cols = pairs.count > 3 ? 2 : 1, gap = 24, w = pairs.map(\.width).max() ?? 1, h = pairs.map(\.height).max() ?? 1, rows = (pairs.count + cols - 1) / cols
        let W = cols * (w + gap) + gap, H = rows * (h + gap) + gap
        guard let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.setFillColor(gray: 0.16, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: W, height: H))
        for (i, p) in pairs.enumerated() {
            c.draw(p, in: CGRect(x: gap + (i % cols) * (w + gap) + (w - p.width) / 2, y: H - (i / cols + 1) * (h + gap) + (h - p.height) / 2, width: p.width, height: p.height))
        }
        return c.makeImage()
    }
}

/// The person's lasting preferences: what they wrote, and what they did in the app.
public struct Taste: Sendable {
    public static var folder: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Crystalline") }
    public static var file: URL { folder.appendingPathComponent("taste.md") }

    public static func notes(_ url: URL = file) -> String {
        ((try? String(contentsOf: url, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    public static func remember(_ line: String, in url: URL = file) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // An unreadable file must not look like an empty one, or this line would replace it.
        let old = FileManager.default.fileExists(atPath: url.path) ? try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) : ""
        try ((old.isEmpty ? "" : old + "\n") + "- " + line.trimmingCharacters(in: .whitespacesAndNewlines) + "\n").write(to: url, atomically: true, encoding: .utf8)
    }
    /// Films the person made or saved in the app.
    public static func customStocks(_ folder: URL = folder) -> [FilmStock] {
        ((try? Shelf(folder.appendingPathComponent("stocks.json"), list: true).load(FilmStock.self, lookOnly: true))?.items ?? []).map(\.value)
    }
    /// How they have developed photos by hand. Only settings: no file names or places.
    public static func habits(_ folder: URL = folder) -> [String] {
        let all = (try? Shelf(folder.appendingPathComponent("edits.json")).load(DevelopSettings.self, lookOnly: true))?.items ?? []
        return all.map(\.value).compactMap { s in
            let changed = Recipe.controls.compactMap { c in abs(s[keyPath: c.path] - c.home) > 0.01 ? "\(c.key) \(String(format: "%.2f", s[keyPath: c.path]))" : nil }
            // The app's starting point says nothing about taste.
            if changed.isEmpty, s.stock.id == FilmStock.builtIn[0].id, s.paperID == "scan" { return nil }
            return ([s.stock.name, s.paperID == "scan" ? nil : "\(s.paperID) paper"].compactMap { $0 } + changed).joined(separator: ", ")
        }.sorted()
    }
}
