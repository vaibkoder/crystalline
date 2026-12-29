import CoreImage
import XCTest
@testable import CrystallineCore

/// Borders, double exposures, light leaks, contact sheets and picture matching.
final class ExtrasTests: XCTestCase {
    private var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("crystalline-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: dir) }

    /// Flat colour with an optional bright square in the top left quarter.
    private func picture(_ name: String, _ w: Int, _ h: Int, grey: CGFloat, square: CGFloat? = nil) throws -> URL {
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.setFillColor(CGColor(srgbRed: grey, green: grey, blue: grey, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        if let s = square { c.setFillColor(CGColor(srgbRed: s, green: s, blue: s, alpha: 1)); c.fill(CGRect(x: 0, y: h / 2, width: w / 2, height: h / 2)) }
        let url = dir.appendingPathComponent(name)
        var o = ExportOptions(); o.format = .png
        try ContactSheet.write(c.makeImage()!, to: url, options: o)
        return url
    }
    private func pixels(_ i: CIImage) throws -> ([Float], Int, Int) { try GPU.shared.get().pixels(i, long: 1e6) }

    func testBordersKeepPhotoAndCutHoles() throws {
        let url = try picture("IMG_0005.png", 360, 240, grey: 0.5)
        let loader = try PhotoLoader(url: url)
        XCTAssertEqual(FilmFrame.number(for: url), 6)
        for border in FilmBorder.allCases {
            for format in FilmFormat.allCases {
                var s = DevelopSettings(); s.border = border; s.format = format
                let scene = try loader.scene(s)
                let (px, w, h) = try pixels(scene.image)
                XCTAssertEqual(px[((h / 2) * w + w / 2) * 4 + 3], 1, accuracy: 0.01, "film under the photo, \(border) \(format)")
                XCTAssertEqual(scene.hasHoles, border != .none)
                if border == .none { XCTAssertEqual(w, 360) }
                if border == .edge { XCTAssertGreaterThan(w, 360) }
                if border != .none { XCTAssertNotNil(scene.microns) }
            }
        }
        var s = DevelopSettings(); s.border = .edge
        let (px, w, h) = try pixels(loader.scene(s).image)
        let clear = (0..<(w * h)).filter { px[$0 * 4 + 3] < 0.01 }.count
        XCTAssertGreaterThan(clear, w * h / 50, "there should be sprocket holes")
    }

    func testEveryFilmNameCanBePrintedOnTheEdge() throws {
        let loader = try PhotoLoader(url: picture("a.png", 120, 80, grey: 0.5))
        var names = FilmStock.builtIn.map(\.name)
        names += ["", "🎞️ 我的胶片", String(repeating: "A very long film name ", count: 40)]
        for name in names {
            for border in FilmBorder.allCases {
                for number in [-5, 0, 36, Int.max] {
                    var s = DevelopSettings(); s.stock.name = name; s.border = border; s.frameNumber = number
                    XCTAssertGreaterThan(try loader.scene(s).image.extent.width, 0)
                }
            }
        }
    }

    func testSoftLensMovesLightWithoutAddingAny() throws {
        let loader = try PhotoLoader(url: picture("a.png", 480, 320, grey: 0.1, square: 0.95))
        func scene(_ soft: Double, long: Int? = nil, border: FilmBorder = .none) throws -> ([Float], Int, Int) {
            var s = DevelopSettings(); s.autoMeter = false; s.lensSoftness = soft; s.border = border
            return try pixels(loader.scene(s, maxLong: long).image)
        }
        func mean(_ p: ([Float], Int, Int)) -> Float { stride(from: 1, to: p.0.count, by: 4).reduce(Float(0)) { $0 + p.0[$1] } / Float(p.1 * p.2) }
        let off = try scene(0), one = try scene(1), two = try scene(2)
        XCTAssertEqual(one.1, 480); XCTAssertEqual(one.2, 320)
        XCTAssertEqual(mean(one), mean(off), accuracy: mean(off) * 0.03, "exposure stays put")
        XCTAssertTrue(stride(from: 3, to: one.0.count, by: 4).allSatisfy { abs(one.0[$0] - 1) < 0.01 }, "no holes in the film")
        // A flat picture has nothing to scatter, so it must not change, right up to its edges.
        let flat = try PhotoLoader(url: picture("flat.png", 480, 320, grey: 0.4))
        var f = DevelopSettings(); f.autoMeter = false; f.lensSoftness = 2
        let even = try pixels(flat.scene(f).image).0.enumerated().filter { $0.offset % 4 == 1 }.map(\.element)
        XCTAssertEqual(even.min()!, even.max()!, accuracy: even.max()! * 0.02)
        // The dark part lifts, more so with a stronger filter.
        func dark(_ p: ([Float], Int, Int)) -> Float { stride(from: 1, to: p.0.count, by: 4).map { p.0[$0] }.sorted()[p.1 * p.2 / 2] }
        XCTAssertGreaterThan(dark(one), dark(off) * 1.2); XCTAssertGreaterThan(dark(two), dark(one))
        // A thumbnail shows what the export will look like.
        let small = try scene(1, long: 240)
        XCTAssertEqual(dark(small), dark(one), accuracy: dark(one) * 0.06); XCTAssertEqual(mean(small), mean(one), accuracy: mean(one) * 0.03)
        // The filter is on the lens, so the film's own edge stays clean.
        let plain = try scene(0, border: .edge), soft = try scene(2, border: .edge)
        XCTAssertEqual(plain.1, soft.1)
        for x in stride(from: 0, to: plain.1, by: 7) { XCTAssertEqual(plain.0[(plain.1 + x) * 4 + 1], soft.0[(plain.1 + x) * 4 + 1], accuracy: 0.01) }
    }

    func testOriginalIsThePhotoItselfInTheSamePlace() throws {
        let url = try picture("a.png", 480, 320, grey: 0.4, square: 0.8), other = try picture("b.png", 300, 300, grey: 0.9)
        let loader = try PhotoLoader(url: url)
        var s = DevelopSettings()
        let plain = try pixels(loader.before(s)).0
        XCTAssertEqual(plain[(300 * 480 + 400) * 4 + 1], pow((0.4 + 0.055) / 1.055, 2.4), accuracy: 0.01, "exactly the file's own grey")
        // The look must not show in it.
        s.lensSoftness = 2; s.second = SecondExposure(path: other.path); s.exposure = 2; s.whiteBalance = .custom; s.temperature = 3000
        XCTAssertEqual(try pixels(loader.before(s)).0, plain)
        XCTAssertEqual(s.geometryKey, DevelopSettings().geometryKey)
        // Every way of framing the photo lines up with the print.
        for border in FilmBorder.allCases { for turns in 0..<4 { for aspect in CropAspect.allCases { for scan in [0, 200] {
            s.border = border; s.quarterTurns = turns; s.aspect = aspect; s.scanSize = scan
            XCTAssertEqual(try loader.before(s).extent, try loader.scene(s).image.extent, "\(border) \(turns) \(aspect) \(scan)")
        } } } }
        // A bright corner lands in the same corner, right way up, on screen.
        var t = DevelopSettings(); t.quarterTurns = 1
        let gpu = try GPU.shared.get(), e = FilmEngine(gpu: gpu); try e.load(loader.scene(t))
        func corners(_ x: MTLTexture) -> [Bool] {
            let p = gpu.pixels(CIImage(mtlTexture: x, options: [.colorSpace: GPU.linearP3])!, long: 1e6), m = [(40, 40), (p.1 - 40, 40), (40, p.2 - 40), (p.1 - 40, p.2 - 40)]
            let v = m.map { p.0[($0.1 * p.1 + $0.0) * 4 + 1] }; return v.map { $0 > v.max()! * 0.7 }
        }
        XCTAssertEqual(corners(try gpu.texture(loader.before(t))), corners(e.scene!)); XCTAssertEqual(corners(e.scene!).filter { $0 }.count, 1)
    }

    func testPreviewsDependOnTheLookNotTheFilm() {
        var a = DevelopSettings(), b = a
        b.stock = FilmStock.builtIn[3]; b.scanSize = 900; b.border = .edge
        XCTAssertEqual(a.previewKey, b.previewKey)
        a.second = SecondExposure(path: "/x"); XCTAssertNotEqual(a.previewKey, b.previewKey)
        a.second = nil; XCTAssertEqual(a.previewKey, b.previewKey, "undo gets the old previews back")
        a.warmth = 0.2; XCTAssertNotEqual(a.previewKey, b.previewKey)
    }

    func testHalosGlowInTheirPromisedColour() throws {
        // A white window in the dark; the glow just outside it is what matters.
        let loader = try PhotoLoader(url: picture("w.png", 480, 320, grey: 0.02, square: 1)), engine = FilmEngine(gpu: try GPU.shared.get())
        func halo(_ id: String) throws -> [Float] {
            var s = DevelopSettings(); s.stock = FilmStock.builtIn.first { $0.id == id }!; s.autoMeter = false; s.format = .pocket110
            func at(_ s: DevelopSettings) throws -> [Float] {
                try engine.load(loader.scene(s)); try engine.render(s, crystals: false)
                let (p, w, h) = try pixels(engine.image()!), row = [h / 4, h * 3 / 4].max { p[($0 * w + 40) * 4 + 1] < p[($1 * w + 40) * 4 + 1] }!
                return (0..<3).map { p[(row * w + 246) * 4 + $0] }
            }
            let on = try at(s); s.halation = 0; let off = try at(s)
            return zip(on, off).map { $0 - $1 }
        }
        for (id, order) in [("neon800", [0]), ("lantern500t", [0, 1, 2]), ("gilt200", [0, 1, 2]), ("pilotlight800", [2]), ("glowworm400", [1])] {
            let c = try halo(id), ranked = [0, 1, 2].sorted { c[$0] > c[$1] }
            XCTAssertEqual(Array(ranked.prefix(order.count)), order, "\(id) \(c)"); XCTAssertGreaterThan(c[order[0]], 0.01, id)
        }
        let violet = try halo("nightshade800"), cyan = try halo("anglerfish100")
        XCTAssertGreaterThan(min(violet[0], violet[2]), violet[1]); XCTAssertGreaterThan(min(cyan[1], cyan[2]), cyan[0])
    }

    func testSoftLensSettings() throws {
        var s = DevelopSettings(); XCTAssertEqual(s.lensSoftness, 0)
        s.lensSoftness = 0.6; XCTAssertTrue(s.softLens)
        XCTAssertEqual(try JSONDecoder().decode(DevelopSettings.self, from: JSONEncoder().encode(s)), s)
        s.softLens = false; XCTAssertEqual(s.softness, 0.6, "remembers its strength while off")
        XCTAssertEqual(s.sceneKey, DevelopSettings().sceneKey); XCTAssertEqual(s.negativeKey, DevelopSettings().negativeKey)
        XCTAssertFalse(try JSONDecoder().decode(DevelopSettings.self, from: Data("{}".utf8)).softLens, "old files")
    }

    func testDoubleExposureAddsLight() throws {
        let a = try picture("a.png", 240, 240, grey: 0.4), b = try picture("b.png", 240, 240, grey: 0, square: 0.4)
        let loader = try PhotoLoader(url: a)
        var s = DevelopSettings(); s.autoMeter = false
        let one = try pixels(loader.scene(s).image).0
        s.second = SecondExposure(path: b.path); s.second!.halve = false
        let two = try pixels(loader.scene(s).image).0
        func at(_ p: [Float], _ x: Int, _ y: Int) -> Float { p[(y * 240 + x) * 4 + 1] }
        let corners = [(60, 60), (180, 60), (60, 180), (180, 180)].map { at(two, $0.0, $0.1) / at(one, $0.0, $0.1) }.sorted()
        XCTAssertEqual(corners[3], 2, accuracy: 0.05, "same light twice is one stop more")
        XCTAssertEqual(corners[0], 1, accuracy: 0.05, "black adds nothing")
        let bright = try loader.scene(s).meter
        s.second!.halve = true
        XCTAssertEqual(try loader.scene(s).meter, bright - 1, accuracy: 1e-6)
        s.second!.path = dir.appendingPathComponent("gone.png").path
        XCTAssertThrowsError(try loader.scene(s))
    }

    func testCoveringScaleLeavesNoGaps() throws {
        for (w, h) in [(240, 160), (160, 240)] {
            let a = try picture("a\(w).png", w, h, grey: 0)
            for (w2, h2) in [(300, 200), (200, 300), (200, 200)] {
                let b = try picture("b\(w2)\(h2).png", w2, h2, grey: 0.6)
                for (r, dx, dy) in [(0.0, 0.0, 0.0), (4, 0.12, -0.1), (-90, 0.1, 0.1), (180, -0.12, 0.12), (33, -0.1, 0)] {
                    var s = DevelopSettings(); s.autoMeter = false
                    var x = SecondExposure(path: b.path); x.rotation = r; x.x = dx; x.y = dy
                    x.scale = PhotoLoader.coveringScale(frame: Double(w) / Double(h), second: Double(w2) / Double(h2), x) * 1.02
                    s.second = x
                    let (px, _, _) = try pixels(PhotoLoader(url: a).scene(s).image)
                    let g = stride(from: 1, to: px.count, by: 4).map { px[$0] }
                    XCTAssertGreaterThan(g.min()!, g.max()! * 0.9, "gap at \(r)° \(w)x\(h) with \(w2)x\(h2)")
                }
            }
        }
    }

    func testLeakOnlyAddsAndKeepsMiddle() throws {
        let gpu = try GPU.shared.get(), engine = FilmEngine(gpu: gpu)
        let loader = try PhotoLoader(url: picture("a.png", 300, 200, grey: 0.4))
        var s = DevelopSettings(); s.sharpen = 0
        try engine.load(loader.scene(s)); try engine.render(s, crystals: false)
        let before = gpu.pixels(engine.image()!, long: 300).0
        s.leak = 0.8; try engine.render(s, crystals: false)
        let after = gpu.pixels(engine.image()!, long: 300).0
        let red = stride(from: 0, to: before.count, by: 4).map { after[$0] - before[$0] }
        XCTAssertGreaterThan(red.max()!, 0.1)
        XCTAssertGreaterThan(red.min()!, -0.02)
    }

    func testSheetLayoutBreaksIntoStripsOfSix() {
        let (r, size) = ContactSheet.layout([Double](repeating: FilmFrame.stripWidth(aspect: 1.5), count: 13))
        XCTAssertEqual(Set(r.map(\.minY)).count, 3)
        XCTAssertEqual(r.filter { $0.minY == r[0].minY }.count, 6)
        XCTAssertLessThanOrEqual(r.map(\.maxX).max()!, size.width); XCTAssertLessThanOrEqual(r.map(\.maxY).max()!, size.height)
    }

    func testSheetFrameFitsItsPlaceAndComposes() throws {
        let engine = FilmEngine(gpu: try GPU.shared.get())
        for (w, h) in [(360, 240), (240, 360)] {
            let url = try picture("\(w).png", w, h, grey: 0.5), loader = try PhotoLoader(url: url)
            let f = SheetFrame(id: "1", url: url, settings: DevelopSettings(), number: 1)
            let (rects, size) = ContactSheet.layout([FilmFrame.stripWidth(aspect: ContactSheet.aspect(of: url, f.settings)!)])
            let image = try ContactSheet.render(f, offset: 0, height: 350, engine: engine, loader: loader)
            XCTAssertEqual(Double(image.width) / Double(image.height), rects[0].width / rects[0].height, accuracy: 0.02)
            for m in GreaseMark.allCases { XCTAssertNotNil(ContactSheet.compose([(image, rects[0], m, 1, nil)], size: size, title: "Test", scale: 4)) }
        }
    }

    func testMatchStrengthZeroRestoresAndSwitchesWork() throws {
        var a = DevelopSettings(); a.contrast = 1.2; a.warmth = 0.3; a.grainSize = 1.4
        var b = a; b.stock = FilmStock.builtIn[3]; b.contrast = 0.7; b.warmth = -0.5; b.grainSize = 2.5
        let m = LookMatch(original: a, target: b)
        XCTAssertEqual(m.applied(to: b, strength: 0, colour: false, tone: false, grain: false), a)
        let toneOnly = m.applied(to: a, strength: 1, colour: false, tone: true, grain: false)
        XCTAssertEqual(toneOnly.contrast, 0.7, accuracy: 1e-9); XCTAssertEqual(toneOnly.stock.id, a.stock.id); XCTAssertEqual(toneOnly.grainSize, 1.4)
    }

    func testMatchingBlackAndWhitePicksBlackAndWhiteFilm() throws {
        let photo = try picture("p.png", 240, 160, grey: 0.35, square: 0.8), ref = try picture("r.png", 400, 300, grey: 0.3, square: 0.9)
        let m = try LookMatch.fit(photo: photo, settings: DevelopSettings(), to: [LookStats.read(ref)])
        XCTAssertEqual(m.target.stock.layerCount, 1)
        XCTAssertTrue([m.target.contrast, m.target.printExposure, m.target.grainSize, m.target.grainAmount].allSatisfy(\.isFinite))
    }

    func testNewSettingsSurviveSaving() throws {
        var s = DevelopSettings(); s.border = .carrier; s.leak = 0.4; s.leakSeed = 9; s.frameNumber = 12
        s.second = SecondExposure(path: "/x.dng"); s.second!.rotation = 20
        XCTAssertEqual(try JSONDecoder().decode(DevelopSettings.self, from: JSONEncoder().encode(s)), s)
        s.saturation = 0.5; s.fade = 0.2
        let baked = s.bakedStock(name: "Mine")
        XCTAssertEqual(baked.saturation ?? 1, 0.5, accuracy: 1e-9); XCTAssertEqual(baked.fade ?? 0, 0.2, accuracy: 1e-9)
    }
}
