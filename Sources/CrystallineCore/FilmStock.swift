import Foundation

public enum FilmKind: String, Codable, CaseIterable, Sendable {
    case colorNegative, slide, blackAndWhite

    public var title: String {
        switch self {
        case .colorNegative: return "Colour negative"
        case .slide: return "Slide"
        case .blackAndWhite: return "Black & white"
        }
    }
}

/// A film emulsion described by physical-ish quantities.
///
/// Every number here was authored for this project. None is copied from another
/// simulator, and none is a measurement of a commercial product.
/// Arrays of three are ordered red-, green-, blue-sensitive layer.
public struct FilmStock: Codable, Equatable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var blurb: String
    public var kind: FilmKind
    public var iso: Int
    /// Colour temperature the film sees as neutral.
    public var balance: Double

    // Light sensitivity
    /// Peak wavelength of each layer (nm).
    public var peaks: [Double] = [640, 545, 455]
    /// Spectral width of each layer (nm, one sigma).
    public var widths: [Double] = [32, 25, 28]
    /// Exposure change per layer, in stops, that the lab does not correct (e.g. redscale).
    public var layerFilter: [Double] = [0, 0, 0]

    // Crystals
    /// Linear crystal scale in microns. Bigger means coarser grain and fewer crystals.
    public var grain: Double
    /// Mean crystals per layer in one `grain` x `grain` square. At 6, one square in 400 is empty.
    public var population: Double = 6
    /// Spread of crystal sizes (sigma of log area). Low = modern tabular, high = old cubic.
    public var sizeSpread: Double = 0.4
    /// How much smaller the slow crystals are than the fast ones, in stops of area.
    public var sizeSpeed: Double = 1.0
    /// Dye cloud radius, relative to `grain`.
    public var cloud: Double = 1.4
    /// How strongly the grain prints.
    public var grainStrength: Double = 1.0

    // Response
    /// Range of crystal speeds in each layer, in stops. More = longer latitude, lower contrast.
    public var latitude: [Double] = [8, 8, 8]
    /// How far mid grey sits above the fastest crystals' threshold, in stops.
    public var midStops: Double = 3
    public var dmax: [Double] = [2.2, 2.2, 2.2]

    // Chemistry
    /// Stops of development held back in the other layers per unit of density.
    public var coupling: Double = 0.7
    /// The same within a layer; makes edges crisper.
    public var adjacency: Double = 0.35
    /// Unwanted absorption of the dyes, 0 = perfect dyes.
    public var dyeImpurity: Double = 1.0

    /// Fraction of light bounced back off the film base into each layer.
    public var halation: [Double] = [0.02, 0.005, 0]

    // Printing
    public var contrast: Double = 1.5
    /// Per-channel contrast multipliers. Unequal values give coloured shadows/highlights.
    public var channelGamma: [Double] = [1, 1, 1]
    /// Printer offsets, in stops.
    public var tint: [Double] = [0, 0, 0]

    /// Baked-in print saturation and fade, for matched and saved stocks.
    public var saturation: Double?
    public var fade: Double?

    /// Two hex colours for the canister in the UI.
    public var swatch: [String] = ["#888888", "#444444"]
    public var isCustom: Bool = false

    public init(id: String, name: String, blurb: String, kind: FilmKind, iso: Int,
                balance: Double = 5500, grain: Double, _ edit: (inout FilmStock) -> Void = { _ in }) {
        self.id = id; self.name = name; self.blurb = blurb; self.kind = kind
        self.iso = iso; self.balance = balance; self.grain = grain
        edit(&self)
    }

    enum CodingKeys: String, CodingKey {
        case id, name, blurb, kind, iso, balance, peaks, widths, layerFilter, grain, population, sizeSpread, sizeSpeed, cloud, grainStrength
        case latitude, midStops, dmax, coupling, adjacency, dyeImpurity, halation, contrast, channelGamma, tint, saturation, fade, swatch, isCustom
    }

    public var layerCount: Int { kind == .blackAndWhite ? 1 : 3 }
}

public extension FilmStock {
    static let builtIn: [FilmStock] = [
        FilmStock(id: "harbor400", name: "Harbor 400", blurb: "Soft portrait negative. Gentle contrast, warm skin.",
                  kind: .colorNegative, iso: 400, grain: 0.8) {
            $0.latitude = [8.6, 8.4, 8.2]; $0.coupling = 0.62; $0.contrast = 1.36
            $0.channelGamma = [1.0, 1.0, 0.95]; $0.tint = [0.05, 0, -0.05]
            $0.swatch = ["#E9B872", "#5C7A89"]
        },
        FilmStock(id: "meridian100", name: "Meridian 100", blurb: "Fine-grained daylight negative with vivid colour.",
                  kind: .colorNegative, iso: 100, grain: 0.7) {
            $0.latitude = [7, 7, 7]; $0.coupling = 0.85; $0.adjacency = 0.5; $0.contrast = 1.6
            $0.sizeSpread = 0.3; $0.grainStrength = 0.7
            $0.channelGamma = [1.03, 1.0, 1.0]
            $0.swatch = ["#D8432F", "#1F6F8B"]
        },
        FilmStock(id: "sunday200", name: "Sunday 200", blurb: "Corner-shop holiday film. Golden and a bit punchy.",
                  kind: .colorNegative, iso: 200, grain: 0.8) {
            $0.latitude = [7.4, 7.6, 8.2]; $0.coupling = 0.75; $0.contrast = 1.55; $0.sizeSpread = 0.5
            $0.channelGamma = [1.02, 1.0, 0.9]; $0.tint = [0.13, 0.03, -0.16]
            $0.swatch = ["#F4B400", "#C6402B"]
        },
        FilmStock(id: "fern400", name: "Fern 400", blurb: "Cool greens, clean shadows, restrained reds.",
                  kind: .colorNegative, iso: 400, grain: 0.8) {
            $0.latitude = [8, 8.2, 8]; $0.coupling = 0.75; $0.contrast = 1.48
            $0.peaks = [630, 540, 458]
            $0.channelGamma = [1.04, 0.98, 0.99]; $0.tint = [-0.1, 0.06, 0.02]
            $0.swatch = ["#4E9F63", "#D9E4C7"]
        },
        FilmStock(id: "stagelight500t", name: "Stagelight 500T", blurb: "Tungsten cinema negative. Long latitude, quiet halation.",
                  kind: .colorNegative, iso: 500, balance: 3200, grain: 0.8) {
            $0.latitude = [9.2, 9.2, 9.2]; $0.coupling = 0.65; $0.contrast = 1.42
            $0.channelGamma = [0.98, 1.0, 1.03]; $0.tint = [-0.03, 0, 0.04]
            $0.halation = [0.03, 0.006, 0]
            $0.swatch = ["#2B4C7E", "#E3A857"]
        },
        FilmStock(id: "neon800", name: "Neon 800", blurb: "Tungsten film with no backing layer. Lights glow red.",
                  kind: .colorNegative, iso: 800, balance: 3200, grain: 0.95) {
            $0.latitude = [8.8, 8.8, 8.8]; $0.coupling = 0.75; $0.contrast = 1.5; $0.sizeSpread = 0.5
            $0.channelGamma = [0.97, 1.0, 1.04]; $0.tint = [-0.05, 0, 0.08]
            $0.halation = [0.24, 0.045, 0.006]
            $0.swatch = ["#E0245E", "#123C69"]
        },
        FilmStock(id: "lantern500t", name: "Lantern 500T", blurb: "Cinema negative with its backing washed off. Soft, faded colour and orange halos.",
                  kind: .colorNegative, iso: 500, balance: 3200, grain: 0.85) {
            $0.latitude = [9.4, 9.4, 9.4]; $0.coupling = 0.5; $0.contrast = 1.28
            $0.channelGamma = [0.98, 1.0, 0.95]; $0.tint = [0.07, 0.01, -0.06]
            $0.halation = [0.38, 0.12, 0.01]
            $0.swatch = ["#F08A3C", "#6B5D52"]
        },
        // The next four, and Anglerfish below, glow in colours a normal film can't: light coming back
        // off the base meets the red layer first, so only red and orange halos are natural.
        // Blue-sensitive layers that glow also see some green, or warm lamps would leave no halo.
        FilmStock(id: "gilt200", name: "Gilt 200", blurb: "Golden highlights over inky shadows. Lights wear a gold halo, like a painted saint.",
                  kind: .colorNegative, iso: 200, balance: 5000, grain: 0.8) {
            $0.peaks = [632, 548, 455]; $0.latitude = [7.4, 7.4, 8.4]; $0.coupling = 0.85; $0.contrast = 1.56
            $0.channelGamma = [1.03, 1.0, 0.88]; $0.tint = [0.05, 0.01, -0.06]
            $0.halation = [0.4, 0.23, 0]
            $0.swatch = ["#E8B52A", "#1D2433"]
        },
        FilmStock(id: "pilotlight800", name: "Pilot Light 800", blurb: "Warm and punchy, but lights burn with a blue rim like a gas flame. No normal film does this.",
                  kind: .colorNegative, iso: 800, balance: 3200, grain: 0.95) {
            $0.peaks = [640, 548, 490]; $0.widths = [32, 25, 40]
            $0.latitude = [8, 8, 8.6]; $0.coupling = 1.05; $0.contrast = 1.55; $0.sizeSpread = 0.5
            $0.channelGamma = [1.05, 1.0, 0.95]; $0.tint = [0.07, 0, -0.04]
            $0.halation = [0, 0.04, 0.9]
            $0.swatch = ["#1F4BFF", "#D9793A"]
        },
        FilmStock(id: "glowworm400", name: "Glowworm 400", blurb: "Muted, mossy colour. Lights glow green, which no real film would dare.",
                  kind: .colorNegative, iso: 400, balance: 4300, grain: 0.85) {
            $0.peaks = [640, 555, 460]; $0.widths = [32, 30, 28]
            $0.latitude = [8.8, 8.8, 8.8]; $0.coupling = 0.6; $0.contrast = 1.36
            $0.channelGamma = [0.95, 1.02, 0.95]; $0.tint = [-0.03, 0.03, -0.09]
            $0.halation = [0.03, 0.34, 0.03]
            $0.swatch = ["#3BD16F", "#3A4030"]
        },
        FilmStock(id: "nightshade800", name: "Nightshade 800", blurb: "Plum shadows and violet halos. Not possible, but very good at parties.",
                  kind: .colorNegative, iso: 800, balance: 4000, grain: 1.0) {
            $0.peaks = [640, 540, 482]; $0.widths = [32, 25, 38]
            $0.latitude = [8, 8, 8]; $0.coupling = 0.9; $0.contrast = 1.5; $0.sizeSpread = 0.55
            $0.channelGamma = [0.96, 1.04, 0.94]; $0.tint = [0.04, -0.06, 0.07]
            $0.halation = [0.18, 0, 0.6]
            $0.swatch = ["#B23BE0", "#2A1836"]
        },
        FilmStock(id: "ember", name: "Ember Redscale", blurb: "Film loaded backwards: amber, rust and deep red.",
                  kind: .colorNegative, iso: 200, grain: 0.9) {
            $0.latitude = [8, 7.5, 7]; $0.coupling = 0.4; $0.contrast = 1.45; $0.sizeSpread = 0.5
            $0.layerFilter = [0.55, -0.75, -2.6]; $0.halation = [0.12, 0.05, 0.01]
            $0.swatch = ["#B3261E", "#F28C28"]
        },
        FilmStock(id: "alpine50", name: "Alpine 50", blurb: "Saturated landscape slide. Deep blacks, little forgiveness.",
                  kind: .slide, iso: 50, grain: 0.7) {
            $0.latitude = [3.6, 3.6, 3.6]; $0.dmax = [3.4, 3.4, 3.4]; $0.coupling = 0.62; $0.adjacency = 0.15
            $0.sizeSpread = 0.35; $0.sizeSpeed = 0.3; $0.dyeImpurity = 0.6; $0.contrast = 1.5; $0.grainStrength = 0.6
            $0.halation = [0.008, 0.002, 0]
            $0.swatch = ["#1E7F4F", "#6A1B9A"]
        },
        FilmStock(id: "gallery100", name: "Gallery 100", blurb: "Neutral slide film. Crisp, clean, faithful.",
                  kind: .slide, iso: 100, grain: 0.75) {
            $0.latitude = [4.4, 4.4, 4.4]; $0.dmax = [3.1, 3.1, 3.1]; $0.coupling = 0.32; $0.adjacency = 0.15
            $0.sizeSpread = 0.35; $0.sizeSpeed = 0.3; $0.dyeImpurity = 0.6; $0.contrast = 1.5; $0.grainStrength = 0.75
            $0.halation = [0.008, 0.002, 0]; $0.tint = [-0.02, 0, 0.04]
            $0.swatch = ["#2F6DB5", "#E8E8E8"]
        },
        FilmStock(id: "anglerfish100", name: "Anglerfish 100", blurb: "Cool, deep slide. Lights shine cyan out of the black, as nothing on dry land does.",
                  kind: .slide, iso: 100, balance: 4800, grain: 0.75) {
            $0.peaks = [640, 552, 478]; $0.widths = [32, 30, 36]
            $0.latitude = [4.2, 4.2, 4.2]; $0.dmax = [3.3, 3.3, 3.3]; $0.coupling = 0.6; $0.adjacency = 0.15
            $0.sizeSpread = 0.35; $0.sizeSpeed = 0.3; $0.dyeImpurity = 0.6; $0.contrast = 1.5; $0.grainStrength = 0.75
            $0.halation = [0, 0.29, 0.4]; $0.tint = [-0.08, 0.02, 0.06]
            $0.swatch = ["#19C8E6", "#07141C"]
        },
        FilmStock(id: "pressroom400", name: "Pressroom 400", blurb: "Classic reportage black and white with bitey grain.",
                  kind: .blackAndWhite, iso: 400, grain: 1.05) {
            $0.population = 8; $0.sizeSpread = 0.6; $0.cloud = 1.1; $0.latitude = [7.5, 7.5, 7.5]
            $0.adjacency = 0.6; $0.contrast = 1.6; $0.halation = [0.02, 0, 0]
            $0.swatch = ["#1C1C1C", "#C9C9C9"]
        },
        FilmStock(id: "slate100", name: "Slate 100", blurb: "Smooth modern black and white, almost grainless.",
                  kind: .blackAndWhite, iso: 100, grain: 0.7) {
            $0.population = 8; $0.sizeSpread = 0.3; $0.cloud = 1.1; $0.latitude = [8, 8, 8]
            $0.adjacency = 0.5; $0.contrast = 1.5; $0.halation = [0.008, 0, 0]
            $0.swatch = ["#5E6A71", "#E4E7EA"]
        },
        FilmStock(id: "soot3200", name: "Soot 3200", blurb: "Very fast, very coarse. For bad light.",
                  kind: .blackAndWhite, iso: 3200, grain: 1.75) {
            $0.population = 8; $0.sizeSpread = 0.75; $0.cloud = 1.1; $0.latitude = [6.8, 6.8, 6.8]
            $0.adjacency = 0.5; $0.contrast = 1.6; $0.halation = [0.03, 0, 0]
            $0.swatch = ["#000000", "#7A7A7A"]
        },
        FilmStock(id: "ortho50", name: "Tintype Ortho 50", blurb: "Blind to red. Dark lips, pale skies, antique mood.",
                  kind: .blackAndWhite, iso: 50, grain: 0.8) {
            $0.population = 8; $0.sizeSpread = 0.45; $0.cloud = 1.1; $0.latitude = [6.4, 6.4, 6.4]
            $0.peaks = [480, 480, 480]; $0.widths = [48, 48, 48]
            $0.adjacency = 0.7; $0.contrast = 1.7; $0.halation = [0.04, 0, 0]; $0.tint = [0.05, 0, -0.07]
            $0.swatch = ["#8A7B66", "#E9DFCB"]
        },
    ]
}

/// The paper or scan the negative ends up on.
public struct PrintPaper: Codable, Equatable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var contrast: Double
    /// Deepest black the paper reaches, as density.
    public var black: Double
    public var white: Double
    public var channelGamma: [Double]
    public var tint: [Double]
    public var saturation: Double

    public static let all: [PrintPaper] = [
        .init(id: "scan", name: "Lab scan", contrast: 1.0, black: 2.6, white: 0.0, channelGamma: [1, 1, 1], tint: [0, 0, 0], saturation: 1),
        .init(id: "gloss", name: "Glossy print", contrast: 1.12, black: 2.35, white: 0.03, channelGamma: [1.02, 1, 0.98], tint: [0.03, 0, -0.03], saturation: 1.05),
        .init(id: "matte", name: "Matte print", contrast: 0.92, black: 1.6, white: 0.05, channelGamma: [1, 1, 0.97], tint: [0.04, 0, -0.05], saturation: 0.92),
        .init(id: "cinema", name: "Cinema print", contrast: 1.22, black: 3.0, white: 0.02, channelGamma: [1.07, 1, 0.93], tint: [0.0, 0.0, 0.0], saturation: 1.05),
        .init(id: "flat", name: "Flat scan (for grading)", contrast: 0.68, black: 2.0, white: 0.0, channelGamma: [1, 1, 1], tint: [0, 0, 0], saturation: 0.95),
    ]
    public static func find(_ id: String) -> PrintPaper { all.first { $0.id == id } ?? all[0] }
}

public enum FilmFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case half, full35, medium645, medium67, large45, pocket110
    public var id: String { rawValue }
    /// Long side of the frame in microns.
    public var longSide: Double {
        switch self {
        case .pocket110: return 17_000
        case .half: return 24_000
        case .full35: return 36_000
        case .medium645: return 56_000
        case .medium67: return 70_000
        case .large45: return 120_000
        }
    }
    public var title: String {
        switch self {
        case .pocket110: return "110 pocket"
        case .half: return "35mm half-frame"
        case .full35: return "35mm"
        case .medium645: return "120 (645)"
        case .medium67: return "120 (6×7)"
        case .large45: return "4×5 sheet"
        }
    }
}

public extension FilmStock {
    /// Every number inside the range the engine can work with.
    var held: FilmStock {
        var s = self
        func each(_ p: WritableKeyPath<FilmStock, [Double]>, _ r: ClosedRange<Double>) { s[keyPath: p] = s[keyPath: p].map { $0.held(r) } }
        func one(_ p: WritableKeyPath<FilmStock, Double>, _ r: ClosedRange<Double>) { s[keyPath: p] = s[keyPath: p].held(r) }
        each(\.peaks, 380...720); each(\.widths, 5...200); each(\.layerFilter, -8...8); each(\.latitude, 1...16)
        each(\.dmax, 0.25...4.9); each(\.halation, 0...20); each(\.channelGamma, 0.1...5); each(\.tint, -8...8)
        one(\.grain, 0.25...12); one(\.population, 0.5...16); one(\.sizeSpread, 0...2); one(\.sizeSpeed, 0...4); one(\.cloud, 0.1...8)
        one(\.grainStrength, 0...20); one(\.midStops, -4...10); one(\.coupling, 0...5); one(\.adjacency, 0...5)
        one(\.dyeImpurity, 0...4); one(\.contrast, 0.1...10); one(\.balance, 1500...20000)
        s.saturation = s.saturation?.held(0...5); s.fade = s.fade?.held(0...1); s.iso = s.iso.held(1...1_000_000)
        return s
    }
    /// Safe for the engine.
    var isValid: Bool {
        let triples = [peaks, widths, layerFilter, latitude, dmax, halation, channelGamma, tint]
        return triples.allSatisfy { $0.count == 3 && $0.allSatisfy(\.isFinite) } && swatch.count == 2 && held == self
    }

    /// Files from other versions may miss keys, and hand-edited ones may hold numbers that would
    /// crash or hang the engine. Missing keys get defaults and numbers are held in range.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(String.self, forKey: .id), name: try c.decode(String.self, forKey: .name), blurb: "",
                  kind: try c.decode(FilmKind.self, forKey: .kind), iso: 100, grain: try c.decode(Double.self, forKey: .grain))
        func get<T: Decodable>(_ k: CodingKeys, _ into: inout T) throws { if let v = try c.decodeIfPresent(T.self, forKey: k) { into = v } }
        func three(_ k: CodingKeys, _ into: inout [Double]) throws {
            try get(k, &into)
            if into.count != 3 { throw DecodingError.dataCorruptedError(forKey: k, in: c, debugDescription: "needs three numbers") }
        }
        try get(.blurb, &blurb); try get(.iso, &iso); try get(.balance, &balance)
        try three(.peaks, &peaks); try three(.widths, &widths); try three(.layerFilter, &layerFilter); try three(.latitude, &latitude)
        try three(.dmax, &dmax); try three(.halation, &halation); try three(.channelGamma, &channelGamma); try three(.tint, &tint)
        try get(.population, &population); try get(.sizeSpread, &sizeSpread); try get(.sizeSpeed, &sizeSpeed)
        try get(.cloud, &cloud); try get(.grainStrength, &grainStrength); try get(.midStops, &midStops)
        try get(.coupling, &coupling); try get(.adjacency, &adjacency); try get(.dyeImpurity, &dyeImpurity); try get(.contrast, &contrast)
        saturation = try c.decodeIfPresent(Double.self, forKey: .saturation); fade = try c.decodeIfPresent(Double.self, forKey: .fade)
        let plain = swatch; try get(.swatch, &swatch); if swatch.count != 2 { swatch = plain }
        try get(.isCustom, &isCustom)
        self = held
    }
}
