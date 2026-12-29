import CoreImage
import ImageIO
import XCTest
@testable import CrystallineCore

/// Linear RAW and macOS RAW, on a RAW file made here. It is a real DNG that Apple decodes, but a plain
/// one: it says nothing about what Apple does with a phone's own local tone maps.
final class RawTests: XCTestCase {
    private var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("crystalline-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: dir) }

    /// An uncompressed Bayer DNG: a dark-to-light ramp, a coloured patch, a bright patch and some fine stripes.
    private func dng(_ name: String = "photo.dng", _ W: Int = 800, _ H: Int = 600, light: Double = 1) throws -> URL {
        var mosaic = [UInt16](repeating: 0, count: W * H)
        for y in 0..<H { for x in 0..<W {
            let u = Double(x) / Double(W), v = Double(y) / Double(H)
            var c = [0.02 + 0.3 * u, 0.02 + 0.3 * u, 0.02 + 0.3 * u]
            if v > 0.6, u > 0.1, u < 0.4 { c = [0.35, 0.12, 0.05] }
            if v > 0.6, u > 0.6, u < 0.9 { c = [0.9, 0.95, 1.1] }
            if v < 0.2, x / 6 % 2 == 0 { c = c.map { $0 * 0.6 } }
            mosaic[y * W + x] = UInt16(min(1, c[y % 2 + x % 2] * light) * 60000).littleEndian
        } }
        func bytes<T: FixedWidthInteger>(_ v: [T]) -> Data { v.reduce(into: Data()) { d, x in withUnsafeBytes(of: x.littleEndian) { d.append(contentsOf: $0) } } }
        func ratios(_ v: [Double]) -> Data { bytes(v.flatMap { [Int32(($0 * 10000).rounded()), 10000] }) }
        func long(_ v: Int) -> Data { bytes([UInt32(v)]) }
        func short(_ v: Int...) -> Data { bytes(v.map(UInt16.init)) }
        let toCamera = [3.2406, -1.5372, -0.4986, -0.9689, 1.8758, 0.0415, 0.0557, -0.2040, 1.0570]      // XYZ to sRGB, so the camera sees sRGB
        // Tag, type, how many, value.
        var tags: [(Int, Int, Int, Data)] = [
            (254, 4, 1, long(0)), (256, 4, 1, long(W)), (257, 4, 1, long(H)), (258, 3, 1, short(16)), (259, 3, 1, short(1)), (262, 3, 1, short(32803)),
            (271, 2, 5, Data("Test\0".utf8)), (272, 2, 5, Data("Test\0".utf8)), (273, 4, 1, long(0)), (274, 3, 1, short(1)), (277, 3, 1, short(1)),
            (278, 4, 1, long(H)), (279, 4, 1, long(W * H * 2)), (284, 3, 1, short(1)), (33421, 3, 2, short(2, 2)), (33422, 1, 4, Data([0, 1, 1, 2])),
            (50706, 1, 4, Data([1, 4, 0, 0])), (50707, 1, 4, Data([1, 1, 0, 0])), (50708, 2, 10, Data("Test Test\0".utf8)),
            (50714, 3, 1, short(0)), (50717, 3, 1, short(60000)), (50721, 10, 9, ratios(toCamera)), (50728, 5, 3, ratios([1, 1, 1])), (50778, 3, 1, short(21))]
        let start = 8 + 2 + 12 * tags.count + 4
        tags[8].3 = long(start + tags.reduce(0) { $0 + ($1.3.count > 4 ? $1.3.count + $1.3.count % 2 : 0) })
        var list = Data("II".utf8) + bytes([UInt16(42)]) + long(8) + short(tags.count), more = Data()
        for (tag, type, n, value) in tags {
            list += short(tag, type) + long(n)
            if value.count <= 4 { list += value + Data(count: 4 - value.count) } else { list += long(start + more.count); more += value + Data(count: value.count % 2) }
        }
        let url = dir.appendingPathComponent(name)
        try (list + long(0) + more + mosaic.withUnsafeBytes { Data($0) }).write(to: url)
        return url
    }

    /// What a person would get by converting the RAW to a 16-bit Display P3 TIFF on the Mac.
    private func tiff(of raw: URL) throws -> URL {
        let out = try XCTUnwrap(CIRAWFilter(imageURL: raw)?.outputImage), url = raw.deletingPathExtension().appendingPathExtension("tif")
        let c = try XCTUnwrap(GPU.shared.get().ci.createCGImage(out, from: out.extent, format: .RGBA16, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!))
        var o = ExportOptions(); o.format = .tiff
        try ContactSheet.write(c, to: url, options: o)
        return url
    }
    private func pixels(_ i: CIImage) throws -> [Float] { try GPU.shared.get().pixels(i, long: 1e6).0 }
    private func furthest(_ a: [Float], _ b: [Float]) -> Float { a.count == b.count ? zip(a, b).reduce(0) { max($0, abs($1.0 - $1.1)) } : .infinity }
    private func mode(_ m: RawMode, _ edit: (inout DevelopSettings) -> Void = { _ in }) -> DevelopSettings { var s = DevelopSettings(); s.rawMode = m; edit(&s); return s }

    func testMacOSRawIsTheSameAsItsTIFF() throws {
        let raw = try dng(), loader = try PhotoLoader(url: raw), copy = try PhotoLoader(url: tiff(of: raw))
        XCTAssertTrue(loader.isRaw); XCTAssertFalse(copy.isRaw)
        let edits: [(String, (inout DevelopSettings) -> Void)] = [
            ("plain", { _ in }), ("unmetered", { $0.autoMeter = false }), ("soft", { $0.lensSoftness = 1 }), ("border", { $0.border = .edge; $0.frameNumber = 3 }),
            ("custom balance", { $0.whiteBalance = .custom; $0.temperature = 4000; $0.tint = 20 }), ("film's balance", { $0.whiteBalance = .film; $0.stock.balance = 3200 }),
            ("turned and cropped", { $0.quarterTurns = 1; $0.aspect = .r11 })]
        for (name, edit) in edits {
            let a = try loader.scene(mode(.macos, edit)), b = try copy.scene(mode(.linear, edit))
            XCTAssertEqual(a.meter, b.meter, accuracy: 0.002, name)
            XCTAssertLessThan(furthest(try pixels(a.image), try pixels(b.image)), 0.004, name)
        }
        XCTAssertGreaterThan(furthest(try pixels(loader.scene(mode(.macos)).image), try pixels(loader.scene(mode(.linear)).image)), 0.05, "the modes are different pictures")
    }

    func testSwitchingBackAndForthChangesNothing() throws {
        let raw = try dng(), loader = try PhotoLoader(url: raw)
        func look(_ l: PhotoLoader, _ m: RawMode) throws -> ([Float], Double) { let s = try l.scene(mode(m)); return (try pixels(s.image), s.meter) }
        let linear = try look(PhotoLoader(url: raw), .linear), macos = try look(PhotoLoader(url: raw), .macos)
        XCTAssertNotEqual(linear.1, macos.1, "each has its own meter reading")
        for m in [RawMode.linear, .macos, .linear, .macos, .macos] {
            let now = try look(loader, m), fresh = m == .linear ? linear : macos
            XCTAssertEqual(now.0, fresh.0); XCTAssertEqual(now.1, fresh.1)
        }
        loader.forget()
        XCTAssertEqual(try look(loader, .macos).0, macos.0)
        XCTAssertEqual(try pixels(loader.before(mode(.macos))), try pixels(loader.before(mode(.linear))), "the original is the original")
    }

    func testPreviewsHaveTheTonesOfTheExport() throws {
        let loader = try PhotoLoader(url: dng())
        let full = try loader.scene(mode(.macos)), small = try loader.scene(mode(.macos), maxLong: 160)
        XCTAssertEqual(small.image.extent.size, CGSize(width: 160, height: 120)); XCTAssertEqual(small.meter, full.meter, accuracy: 0.02)
        let a = try GPU.shared.get().pixels(full.image, long: 160).0, b = try pixels(small.image)
        XCTAssertEqual(a.count, b.count)
        XCTAssertLessThan(zip(a, b).reduce(0) { $0 + abs($1.0 - $1.1) } / Float(a.count), 0.003)
    }

    func testHugeRawsShrinkInsteadOfCrashing() throws {
        let loader = try PhotoLoader(url: dng("wide.dng", 17000, 400))
        for border in [FilmBorder.none, .edge] {
            let size = try loader.scene(mode(.macos) { $0.border = border }).image.extent.size
            XCTAssertEqual(size, try loader.scene(mode(.linear) { $0.border = border }).image.extent.size)
            XCTAssertLessThanOrEqual(max(size.width, size.height), Double(GPU.maxSide)); XCTAssertGreaterThan(size.width, 12000)
        }
    }

    func testSecondExposureFollowsTheMode() throws {
        let a = try dng("a.dng", light: 0.3), b = try dng("b.dng")
        let one = try PhotoLoader(url: a), two = try PhotoLoader(url: tiff(of: a)), copy = try tiff(of: b)
        let raws = try one.scene(mode(.macos) { $0.second = SecondExposure(path: b.path) }), tiffs = try two.scene(mode(.linear) { $0.second = SecondExposure(path: copy.path) })
        XCTAssertEqual(raws.meter, tiffs.meter, accuracy: 0.002)
        XCTAssertLessThan(furthest(try pixels(raws.image), try pixels(tiffs.image)), 0.004)
    }

    func testFinishedPicturesIgnoreTheMode() throws {
        let loader = try PhotoLoader(url: tiff(of: dng()))
        let a = try loader.scene(mode(.linear)), b = try loader.scene(mode(.macos))
        XCTAssertEqual(try pixels(a.image), try pixels(b.image)); XCTAssertEqual(a.meter, b.meter)
        XCTAssertEqual(try PhotoReading(loader, raw: .macos).text, try PhotoReading(loader).text)
    }

    func testTheModeIsKeptAndOldFilesAreLinear() throws {
        XCTAssertEqual(DevelopSettings().rawMode, .linear)
        let s = mode(.macos) { $0.contrast = 1.2; $0.seed = 7 }
        XCTAssertEqual(try JSONDecoder().decode(DevelopSettings.self, from: JSONEncoder().encode(s)), s)
        for old in [#"{"contrast":1.2}"#, #"{"contrast":1.2,"rawMode":"something new"}"#, #"{"contrast":1.2,"rawMode":4}"#] {
            let d = try JSONDecoder().decode(DevelopSettings.self, from: Data(old.utf8))
            XCTAssertEqual(d.rawMode, .linear); XCTAssertEqual(d.contrast, 1.2)
        }
        var other = s; other.rawMode = .linear
        XCTAssertNotEqual(s.sceneKey, other.sceneKey); XCTAssertNotEqual(s.previewKey, other.previewKey); XCTAssertNotEqual(s.negativeKey, other.negativeKey)
        XCTAssertEqual(s.geometryKey, other.geometryKey, "the original doesn't depend on it")
        var baked = s; baked.stock = s.bakedStock(name: "Mine"); baked.resetBaked()
        XCTAssertEqual(baked.rawMode, .macos, "saving a film leaves the photo's RAW mode alone")
    }

    /// The person chooses the mode. The AI is told how the photo was read, and the plan remembers.
    func testPlansRememberTheMode() throws {
        final class Fake: Printer {
            let name = "fake"; var said = ""
            func ask(system: String, pieces: [Piece], schema: [String: Any]) throws -> Data {
                for case .text(let t) in pieces { said += t + "\n" }
                var a = Recipe(photo: 1, stock: "soot3200"), b = Recipe(photo: 2, stock: "soot3200")
                a.format = "pocket110"; b.format = "pocket110"; a.raw = "linear"; b.raw = "macos"          // out of turn
                return try JSONEncoder().encode(Plan(look: "L", recipes: [a, b]))
            }
        }
        let raw = try dng(), finished = try tiff(of: raw)
        for m in RawMode.allCases {
            let ai = Fake(), shots = try [AutoDevelop.Shot(number: 1, url: raw, raw: m), AutoDevelop.Shot(number: 2, url: finished, raw: m)]
            let plan = try AutoDevelop(brief: Brief(stocks: FilmStock.builtIn)).plan(shots, with: ai)
            XCTAssertEqual(plan.recipes.map(\.raw), [m.rawValue, nil])
            XCTAssertEqual(ai.said.contains("RAW finished by macOS"), m == .macos); XCTAssertFalse(ai.said.contains("\"raw\""))
            let again = try JSONDecoder().decode(Plan.self, from: JSONEncoder().encode(plan))
            XCTAssertEqual(again, plan); XCTAssertEqual(try again.recipes[0].settings(stocks: FilmStock.builtIn).rawMode, m)
        }
        let old = #"{"photo":1,"stock":"soot3200"}"#
        XCTAssertEqual(try JSONDecoder().decode(Recipe.self, from: Data(old.utf8)).settings(stocks: FilmStock.builtIn).rawMode, .linear)
        let odd = #"{"photo":1,"stock":"soot3200","raw":"nope"}"#
        XCTAssertThrowsError(try JSONDecoder().decode(Recipe.self, from: Data(odd.utf8)).settings(stocks: FilmStock.builtIn)) { XCTAssertTrue($0.localizedDescription.contains("nope")) }
    }
}
