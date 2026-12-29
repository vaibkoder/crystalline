import CoreImage
import XCTest
@testable import CrystallineCore

final class EngineTests: XCTestCase {
    private func flat(_ v: CGFloat, w: Int = 240, h: Int = 160) -> CIImage {
        CIImage(color: CIColor(red: v, green: v, blue: v, colorSpace: GPU.linearP3)!).cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
    }
    /// 240 x 160 pixels at the pitch of a 12 MP scan of 35mm film.
    private func patch() throws -> FilmEngine {
        let e = FilmEngine(gpu: try GPU.shared.get()); e.longSideOverride = 240 * 8.93; return e
    }
    private func pixels(_ e: FilmEngine) throws -> [Float] {
        let i = try XCTUnwrap(e.image()), w = Int(i.extent.width), h = Int(i.extent.height)
        var out = [Float](repeating: 0, count: w * h * 4)
        e.gpu.ci.render(i, toBitmap: &out, rowBytes: w * 16, bounds: i.extent, format: .RGBAf, colorSpace: GPU.linearP3)
        return out
    }
    private func mean(_ p: [Float]) -> SIMD3<Double> {
        var s = SIMD3<Double>()
        for i in stride(from: 0, to: p.count, by: 4) { s += SIMD3(Double(p[i]), Double(p[i + 1]), Double(p[i + 2])) }
        return s / Double(p.count / 4)
    }

    func testStocksAreValidAndUnique() {
        XCTAssertTrue(FilmStock.builtIn.allSatisfy(\.isValid))
        XCTAssertEqual(Set(FilmStock.builtIn.map(\.id)).count, FilmStock.builtIn.count)
    }

    /// Mid grey in, mid grey out, for every stock without a deliberate tint.
    func testGreyPrintsGrey() throws {
        let e = try patch()
        try e.load(flat(0.18), meterStops: 0)
        for stock in FilmStock.builtIn where stock.layerFilter == [0, 0, 0] {
            var s = DevelopSettings(); s.stock = stock; s.stock.tint = [0, 0, 0]
            try e.render(s, crystals: false)
            let m = mean(try pixels(e))
            for c in 0..<3 { XCTAssertEqual(m[c], 0.18, accuracy: 0.02, stock.name) }
        }
    }

    /// Clear slide film must be white, not tinted.
    func testSlideWhiteIsNeutral() throws {
        let e = try patch()
        try e.load(flat(3), meterStops: 0)
        for stock in FilmStock.builtIn where stock.kind == .slide {
            var s = DevelopSettings(); s.stock = stock; s.stock.tint = [0, 0, 0]
            try e.render(s, crystals: false)
            let m = mean(try pixels(e))
            XCTAssertGreaterThan(m.min(), 0.93, stock.name)
        }
    }

    /// The live proof and the crystals must agree, or the picture would jump as it develops.
    /// Compared in stops, because coarse grain alone raises an average of linear light.
    func testCrystalsMatchProof() throws {
        let e = try patch()
        func stops(_ p: [Float]) -> SIMD3<Double> { mean(p.map { log2(max($0, 1e-4)) }) }
        for level in [0.04, 0.18, 0.7] {
            try e.load(flat(level), meterStops: 0)
            for id in ["harbor400", "neon800", "alpine50", "pressroom400", "soot3200"] {
                var s = DevelopSettings(); s.stock = FilmStock.builtIn.first { $0.id == id }!
                try e.render(s, crystals: false); let proof = stops(try pixels(e))
                try e.render(s); let film = stops(try pixels(e))
                for c in 0..<3 { XCTAssertEqual(film[c], proof[c], accuracy: 0.16, "\(id) at \(level)") }
            }
        }
    }

    /// Tiny scans of big film put thousands of cells in a pixel; the light sum must not overflow.
    func testCoarseScansDoNotOverflow() throws {
        let e = FilmEngine(gpu: try GPU.shared.get())
        e.longSideOverride = 32 * 150
        try e.load(flat(0.04, w: 32, h: 32), meterStops: 0)
        var s = DevelopSettings(); s.stock.grain = 0.8
        try e.render(s, crystals: false); let proof = mean(try pixels(e))
        try e.render(s); let film = mean(try pixels(e))
        for c in 0..<3 { XCTAssertEqual(film[c] / proof[c], 1, accuracy: 0.08) }
    }

    /// Blocks are developed separately; the result must not depend on how the frame is split.
    func testBlocksAreSeamless() throws {
        let e = try patch()
        try e.load(flat(0.18), meterStops: 0)
        for (grain, soft) in [(1.0, 1.0), (4.0, 1.4)] {
            var s = DevelopSettings(); s.grainSize = grain; s.grainSoftness = soft
            try e.expose(s)
            try e.develop(Block(x: 0, y: 0, w: 240, h: 160)); try e.makePrint(s)
            let whole = try pixels(e)
            try e.expose(s)
            for b in [Block(x: 0, y: 0, w: 101, h: 77), Block(x: 101, y: 0, w: 139, h: 77), Block(x: 0, y: 77, w: 240, h: 83)] { try e.develop(b) }
            try e.makePrint(s)
            XCTAssertEqual(whole, try pixels(e))
        }
    }

    func testBiggerCrystalsAreGrainier() throws {
        let e = try patch()
        try e.load(flat(0.18), meterStops: 0)
        func noise(_ size: Double) throws -> Double {
            var s = DevelopSettings(); s.grainSize = size
            try e.render(s)
            let p = try pixels(e), m = mean(p).y
            return sqrt(stride(from: 1, to: p.count, by: 4).map { pow(Double(p[$0]) - m, 2) }.reduce(0, +) / Double(p.count / 4))
        }
        XCTAssertGreaterThan(try noise(2), try noise(1) * 1.4)
    }

    /// Whole path the app uses: file in, developed file out, right way up.
    func testExportEveryFormat() throws {
        let gpu = try GPU.shared.get(), dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // Bright top half, dark bottom half (Core Image counts y from the bottom).
        let src = dir.appendingPathComponent("in.tiff"), w = 240, h = 160
        let img = flat(0.6, w: w, h: h / 2).transformed(by: CGAffineTransform(translationX: 0, y: CGFloat(h / 2))).composited(over: flat(0.02, w: w, h: h))
        try gpu.ci.writeTIFFRepresentation(of: img, to: src, format: .RGBA16, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)
        var s = DevelopSettings(); s.format = .pocket110; s.grainSize = 4; s.quarterTurns = 1
        for f in ExportFormat.allCases {
            var o = ExportOptions(); o.format = f
            let out = dir.appendingPathComponent("out." + f.fileExtension)
            try Exporter.export(src, settings: s, to: out, options: o)
            let r = try XCTUnwrap(CIImage(contentsOf: out))
            XCTAssertEqual(r.extent.size, CGSize(width: h, height: w), "\(f)")
            func sample(_ x: Int) -> Float {
                var p = [Float](repeating: 0, count: 4)
                gpu.ci.render(r.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(x: CGFloat(x), y: 60, z: 40, w: 100)]), toBitmap: &p, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf, colorSpace: GPU.linearP3)
                return p[1]
            }
            // Turned clockwise, the top ends up on the right.
            XCTAssertGreaterThan(sample(100), sample(20) * 3, "\(f)")
        }
    }

    func testSettingsSurviveMissingKeys() throws {
        var s = DevelopSettings(); s.grainSize = 2; s.paperID = "matte"
        XCTAssertEqual(try JSONDecoder().decode(DevelopSettings.self, from: JSONEncoder().encode(s)), s)
        XCTAssertEqual(try JSONDecoder().decode(DevelopSettings.self, from: Data(#"{"contrast":1.2}"#.utf8)).contrast, 1.2)
    }
}
