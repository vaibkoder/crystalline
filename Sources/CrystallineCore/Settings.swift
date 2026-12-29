import Foundation

public enum WhiteBalanceMode: String, Codable, CaseIterable, Sendable {
    case asShot, film, custom
    public var title: String {
        switch self {
        case .asShot: return "As shot"
        case .film: return "Film's own"
        case .custom: return "Custom"
        }
    }
}

/// How a RAW file becomes a picture before any film. Finished pictures ignore it.
public enum RawMode: String, Codable, CaseIterable, Sendable {
    /// The sensor's own light, with nothing added.
    case linear
    /// Apple's finished look, with its tone curve, sharpening and local contrast.
    case macos
    public var title: String { self == .linear ? "Linear RAW" : "macOS RAW" }
}

public enum CropAspect: String, Codable, CaseIterable, Sendable {
    case original, r32, r43, r11, r169, pano
    public var title: String {
        switch self {
        case .original: return "Original"
        case .r32: return "3:2"
        case .r43: return "4:3"
        case .r11: return "1:1"
        case .r169: return "16:9"
        case .pano: return "65:24"
        }
    }
    /// Long side over short side.
    public var ratio: Double? {
        switch self {
        case .original: return nil
        case .r32: return 3.0 / 2
        case .r43: return 4.0 / 3
        case .r11: return 1
        case .r169: return 16.0 / 9
        case .pano: return 65.0 / 24
        }
    }
}

public enum FilmBorder: String, Codable, CaseIterable, Sendable {
    case none, edge, bleed, carrier
    public var title: String {
        switch self {
        case .none: return "None"
        case .edge: return "Film edge"
        case .bleed: return "Through the sprockets"
        case .carrier: return "Filed carrier"
        }
    }
}

/// Another photo on the same piece of film.
public struct SecondExposure: Codable, Equatable, Sendable {
    public var path: String
    /// Light moved from the first photo (negative) to the second (positive), in stops.
    public var balance: Double = 0
    /// Give each photo about half the light, so the frame isn't overexposed.
    public var halve = true
    public var scale: Double = 1
    public var x: Double = 0
    public var y: Double = 0
    public var rotation: Double = 0
    public var flip = false
    public init(path: String) { self.path = path }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(path: try c.decode(String.self, forKey: .path))
        func get(_ k: CodingKeys, _ into: inout Double, _ r: ClosedRange<Double>) { if let v = try? c.decode(Double.self, forKey: k) { into = v.held(r) } }
        get(.balance, &balance, -8...8); get(.scale, &scale, 0.05...20); get(.x, &x, -10...10); get(.y, &y, -10...10); get(.rotation, &rotation, -3600...3600)
        halve = (try? c.decode(Bool.self, forKey: .halve)) ?? halve; flip = (try? c.decode(Bool.self, forKey: .flip)) ?? flip
    }
}

/// Everything the user can change about one photo. Film controls multiply the
/// chosen stock's own values, so switching stock keeps the adjustments.
public struct DevelopSettings: Codable, Equatable, Sendable {
    public var stock: FilmStock = FilmStock.builtIn[0]

    // Camera
    public var rawMode: RawMode = .linear
    public var whiteBalance: WhiteBalanceMode = .asShot
    public var temperature: Double = 5500
    public var tint: Double = 0
    public var autoMeter = true
    public var exposure: Double = 0
    public var lightBoost: Double = 1

    // Frame
    public var format: FilmFormat = .full35
    public var aspect: CropAspect = .original
    public var quarterTurns = 0
    /// Long edge of the scan in pixels; 0 = same as the photo.
    public var scanSize = 0

    public var border: FilmBorder = .none
    /// Number printed on the film edge; nil takes one from the file name.
    public var frameNumber: Int?

    /// A diffusion filter on the lens. `softness` keeps its value while the filter is off.
    public var softLens = false
    public var softness: Double = 1

    // More light
    public var second: SecondExposure?
    public var leak: Double = 0
    public var leakSeed: UInt32 = 1

    // Film
    public var overexpose: Double = 0
    public var push: Double = 0
    public var halation: Double = 1
    public var halationSize: Double = 1
    public var coupling: Double = 1
    public var adjacency: Double = 1

    // Grain
    public var grainSize: Double = 1
    public var grainAmount: Double = 1
    public var colorGrain: Double = 1
    public var grainSoftness: Double = 1
    public var grainVariation: Double = 1
    public var seed: UInt32 = 1

    // Print
    public var paperID = "scan"
    public var printExposure: Double = 0
    public var contrast: Double = 1
    public var highlights: Double = 0
    public var shadows: Double = 0
    public var fade: Double = 0
    public var warmth: Double = 0
    public var printTint: Double = 0
    public var saturation: Double = 1
    public var red: Double = 0
    public var green: Double = 0
    public var blue: Double = 0
    public var sharpen: Double = 0.15

    public init() {}

    /// The soft lens as one number: 0 is off.
    public var lensSoftness: Double {
        get { softLens ? softness : 0 }
        set { softLens = newValue > 0; softness = newValue > 0 ? newValue : 1 }
    }

    // Old or hand-edited files may miss keys; fall back to defaults. A film that is there but can't be
    // read is an error, because quietly using another one would lose it at the next save.
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ k: CodingKeys, _ into: inout T) { if let v = try? c.decode(T.self, forKey: k) { into = v } }
        stock = try c.decodeIfPresent(FilmStock.self, forKey: .stock) ?? stock
        get(.rawMode, &rawMode); get(.whiteBalance, &whiteBalance); get(.temperature, &temperature); get(.tint, &tint)
        get(.autoMeter, &autoMeter); get(.exposure, &exposure); get(.lightBoost, &lightBoost)
        get(.softLens, &softLens); get(.softness, &softness)
        get(.format, &format); get(.aspect, &aspect); get(.quarterTurns, &quarterTurns); get(.scanSize, &scanSize)
        get(.border, &border); get(.frameNumber, &frameNumber); get(.second, &second); get(.leak, &leak); get(.leakSeed, &leakSeed)
        get(.overexpose, &overexpose); get(.push, &push); get(.halation, &halation); get(.halationSize, &halationSize)
        get(.coupling, &coupling); get(.adjacency, &adjacency)
        get(.grainSize, &grainSize); get(.grainAmount, &grainAmount); get(.colorGrain, &colorGrain)
        get(.grainSoftness, &grainSoftness); get(.grainVariation, &grainVariation); get(.seed, &seed)
        get(.paperID, &paperID); get(.printExposure, &printExposure); get(.contrast, &contrast)
        get(.highlights, &highlights); get(.shadows, &shadows); get(.fade, &fade)
        get(.warmth, &warmth); get(.printTint, &printTint); get(.saturation, &saturation)
        get(.red, &red); get(.green, &green); get(.blue, &blue); get(.sharpen, &sharpen)
        hold()
    }

    /// Numbers from a file stay where the engine can work, a little beyond the app's own sliders.
    private mutating func hold() {
        func one(_ p: WritableKeyPath<DevelopSettings, Double>, _ r: ClosedRange<Double>) { self[keyPath: p] = self[keyPath: p].held(r) }
        one(\.temperature, 1500...20000); one(\.tint, -200...200); one(\.exposure, -10...10); one(\.lightBoost, 0...10); one(\.softness, 0...2)
        one(\.leak, 0...4); one(\.overexpose, -8...8); one(\.push, -4...6); one(\.halation, 0...20); one(\.halationSize, 0.1...10)
        one(\.coupling, 0...5); one(\.adjacency, 0...5); one(\.grainSize, 0.25...8); one(\.grainAmount, 0...10); one(\.colorGrain, 0...3)
        one(\.grainSoftness, 0.2...4); one(\.grainVariation, 0...4); one(\.printExposure, -10...10); one(\.contrast, 0.1...5)
        one(\.highlights, -6...6); one(\.shadows, -6...6); one(\.fade, 0...1); one(\.warmth, -6...6); one(\.printTint, -6...6)
        one(\.saturation, 0...5); one(\.red, -6...6); one(\.green, -6...6); one(\.blue, -6...6); one(\.sharpen, 0...3)
        scanSize = scanSize.held(0...20000); quarterTurns = ((quarterTurns % 4) + 4) % 4
    }

    /// Only what changes the decoded scene.
    public var sceneKey: DevelopSettings {
        var k = DevelopSettings()
        k.rawMode = rawMode; k.whiteBalance = whiteBalance; k.autoMeter = autoMeter
        if whiteBalance == .custom { k.temperature = temperature; k.tint = tint }
        if whiteBalance == .film { k.stock.balance = stock.balance }
        k.aspect = aspect; k.quarterTurns = quarterTurns; k.scanSize = scanSize; k.second = second
        k.border = border; k.lensSoftness = lensSoftness
        if border != .none { k.format = format; k.frameNumber = frameNumber; k.stock.name = stock.name; k.stock.kind = stock.kind }
        return k
    }

    /// Only what changes where the photo sits in the frame. Its undeveloped version depends on nothing else.
    public var geometryKey: DevelopSettings {
        var k = sceneKey
        let d = DevelopSettings()
        k.rawMode = d.rawMode; k.whiteBalance = d.whiteBalance; k.temperature = d.temperature; k.tint = d.tint; k.autoMeter = d.autoMeter
        k.stock.balance = d.stock.balance; k.second = nil; k.lensSoftness = 0
        return k
    }

    /// What the film list's previews depend on, whichever film is loaded.
    public var previewKey: DevelopSettings {
        var k = self
        let d = DevelopSettings()
        k.stock = d.stock; k.scanSize = 0; k.border = .none; k.frameNumber = nil
        if !softLens { k.softness = d.softness }
        return k
    }

    /// Only what changes the negative: everything except printing controls.
    public var negativeKey: DevelopSettings {
        var k = self
        let d = DevelopSettings()
        k.paperID = d.paperID; k.printExposure = 0; k.contrast = 1; k.highlights = 0; k.shadows = 0; k.fade = 0
        k.warmth = 0; k.printTint = 0; k.saturation = 1; k.red = 0; k.green = 0; k.blue = 0; k.sharpen = 0
        k.grainAmount = 1; k.colorGrain = 1
        if !softLens { k.softness = 1 }
        k.stock.saturation = nil; k.stock.fade = nil
        k.stock.name = ""; k.stock.blurb = ""; k.stock.id = ""; k.stock.isCustom = false; k.stock.swatch = []
        k.stock.tint = [0, 0, 0]; k.stock.channelGamma = [1, 1, 1]; k.stock.contrast = 1; k.stock.grainStrength = 1
        return k
    }

    /// Fold the film and grain adjustments into a new stock.
    public func bakedStock(name: String) -> FilmStock {
        var s = stock
        s.id = "custom-" + UUID().uuidString
        s.name = name
        s.blurb = "Based on \(stock.name)."
        s.isCustom = true
        s.grain *= grainSize
        s.grainStrength *= grainAmount
        s.cloud *= grainSoftness
        s.sizeSpread *= grainVariation
        s.halation = s.halation.map { $0 * halation }
        s.coupling *= coupling
        s.adjacency *= adjacency
        s.contrast *= contrast
        s.saturation = (s.saturation ?? 1) * saturation
        s.fade = min(1, (s.fade ?? 0) + fade)
        s.tint = [s.tint[0] + red + warmth * 0.5, s.tint[1] + green - printTint * 0.5, s.tint[2] + blue - warmth * 0.5]
        return s.held
    }

    /// Reset the controls that `bakedStock` absorbed.
    public mutating func resetBaked() {
        let d = DevelopSettings()
        grainSize = d.grainSize; grainAmount = d.grainAmount; grainSoftness = d.grainSoftness; grainVariation = d.grainVariation
        halation = d.halation; coupling = d.coupling; adjacency = d.adjacency; contrast = d.contrast
        saturation = 1; fade = 0
        red = 0; green = 0; blue = 0; warmth = 0; printTint = 0
    }
}
