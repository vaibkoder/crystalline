import CoreImage
import ImageIO
import XCTest
@testable import CrystallineCore

/// Nothing a person made may be lost, and no file may crash the engine.
final class SafetyTests: XCTestCase {
    private var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("crystalline-safety-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func json(_ u: URL) throws -> Any { try JSONSerialization.jsonObject(with: Data(contentsOf: u)) }
    private func picture(_ w: Int, _ h: Int, _ name: String, _ props: [CFString: Any] = [:]) throws -> URL {
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.setFillColor(gray: 0.5, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let u = dir.appendingPathComponent(name), d = CGImageDestinationCreateWithURL(u as CFURL, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(d, c.makeImage()!, props as CFDictionary); XCTAssertTrue(CGImageDestinationFinalize(d))
        return u
    }

    func testUnreadableEntriesStayInTheFile() throws {
        let u = dir.appendingPathComponent("edits.json"), shelf = Shelf(u)
        var a = DevelopSettings(); a.exposure = 1
        try shelf.save([("a", a)])
        var d = try json(u) as! [String: Any]; d["newer"] = ["stock": ["id": "x", "future": 1]]
        try JSONSerialization.data(withJSONObject: d).write(to: u)

        let c = try shelf.load(DevelopSettings.self)
        XCTAssertEqual(c.items.map(\.key), ["a"]); XCTAssertEqual(c.unread, 1); XCTAssertNil(c.setAside)
        XCTAssertEqual(c.items[0].value, a)
        a.exposure = 2; try shelf.save([("a", a)])
        let after = try json(u) as! [String: Any]
        XCTAssertNotNil((after["newer"] as? [String: Any])?["stock"])
        XCTAssertEqual(try shelf.load(DevelopSettings.self).items[0].value.exposure, 2)
    }

    func testOneBadFilmDoesNotLoseTheOthers() throws {
        let u = dir.appendingPathComponent("stocks.json"), shelf = Shelf(u, list: true)
        var films = Array(FilmStock.builtIn.prefix(3)); for i in films.indices { films[i].id = "custom-\(i)"; films[i].name = "Film/\(i)" }
        try shelf.save(films.map { ($0.id, $0) })
        var l = try json(u) as! [[String: Any]]; l[1]["name"] = nil
        try JSONSerialization.data(withJSONObject: l).write(to: u)
        XCTAssertEqual(try shelf.load(FilmStock.self).items.map(\.value), [films[0], films[2]])
        XCTAssertEqual(Taste.customStocks(dir), [films[0], films[2]])
        try shelf.save([("custom-0", FilmStock?.none), ("custom-9", films[2])])
        XCTAssertEqual((try json(u) as! [[String: Any]]).count, 3)
    }

    func testDamagedFileIsKeptNotOverwritten() throws {
        let u = dir.appendingPathComponent("edits.json"), junk = Data("{\"a\": {\"exposure\": 1".utf8)
        for loadFirst in [true, false] {
            try junk.write(to: u)
            XCTAssertEqual(try Shelf(u).load(DevelopSettings.self, lookOnly: true).items.count, 0)
            XCTAssertEqual(try Data(contentsOf: u), junk)
            if loadFirst { XCTAssertNotNil(try Shelf(u).load(DevelopSettings.self).setAside) }
            try Shelf(u).save([("b", DevelopSettings())])
            XCTAssertEqual(try Shelf(u).load(DevelopSettings.self).items.map(\.key), ["b"])
        }
        let kept = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.contains("damaged") }
        XCTAssertEqual(try kept.map { try Data(contentsOf: $0) }, [junk, junk])
    }

    func testFilmFilesAreCheckedAndHeldInRange() throws {
        func film(_ edit: (inout [String: Any]) -> Void) throws -> FilmStock {
            var d = try JSONSerialization.jsonObject(with: JSONEncoder().encode(FilmStock.builtIn[0])) as! [String: Any]; edit(&d)
            return try JSONDecoder().decode(FilmStock.self, from: JSONSerialization.data(withJSONObject: d))
        }
        XCTAssertEqual(try film { _ in }, FilmStock.builtIn[0])
        XCTAssertEqual(try film { $0["adjacency"] = nil }.adjacency, 0.35)
        XCTAssertThrowsError(try film { $0["tint"] = [0] })
        XCTAssertThrowsError(try film { $0["peaks"] = [Double]() })
        let wild = try film { $0["sizeSpeed"] = -10000; $0["grain"] = 1e300; $0["halation"] = [-5, 1e9, 0]; $0["swatch"] = [String]() }
        XCTAssertTrue(wild.isValid); XCTAssertEqual(wild.sizeSpeed, 0); XCTAssertEqual(wild.grain, 12)
        // A film that can't be read is an error, not silently another film.
        XCTAssertThrowsError(try JSONDecoder().decode(DevelopSettings.self, from: Data(#"{"stock":{"id":"x"},"exposure":1}"#.utf8)))
        let s = try JSONDecoder().decode(DevelopSettings.self, from: Data(#"{"grainSize":1e300,"quarterTurns":-1,"second":{"path":"/x"}}"#.utf8))
        XCTAssertEqual(s.grainSize, 8); XCTAssertEqual(s.quarterTurns, 3); XCTAssertEqual(s.second?.path, "/x")
    }

    func testExtremeSavedFilmsStayUsable() throws {
        var s = DevelopSettings(); s.stock = FilmStock.builtIn.first { $0.id == "soot3200" }!
        for _ in 0..<3 {
            s.grainSize = 4; s.grainVariation = 2; s.halation = 6; s.coupling = 2; s.adjacency = 3; s.contrast = 2; s.grainAmount = 3; s.grainSoftness = 1.6; s.warmth = 1.5; s.red = 1
            s.stock = s.bakedStock(name: "Again")
            XCTAssertTrue(s.stock.isValid)
            XCTAssertEqual(try JSONDecoder().decode(FilmStock.self, from: JSONEncoder().encode(s.stock)), s.stock)
        }
        let e = FilmEngine(gpu: try GPU.shared.get())
        try e.load(PhotoLoader(url: picture(300, 200, "x.jpg")).scene(s)); try e.render(s)
        XCTAssertNotNil(e.image())
    }

    func testHugePanoramasShrinkInsteadOfCrashing() throws {
        let l = try PhotoLoader(url: picture(17000, 300, "pano.jpg"))
        for border in FilmBorder.allCases { for soft in [0.0, 1] {
            var s = DevelopSettings(); s.border = border; s.lensSoftness = soft
            let e = try l.scene(s).image.extent, b = try l.before(s).extent
            XCTAssertLessThanOrEqual(max(e.width, e.height), 16384); XCTAssertGreaterThan(max(e.width, e.height), 15000)
            XCTAssertEqual(e.size, b.size, "\(border) \(soft)")
        } }
    }

    func testOriginalsAreNeverReplaced() throws {
        let u = try picture(300, 200, "a.jpg"), before = try Data(contentsOf: u), link = dir.appendingPathComponent("link.jpg")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: u)
        for d in [u, link] { XCTAssertThrowsError(try Exporter.export(u, settings: DevelopSettings(), to: d, options: ExportOptions())) }
        XCTAssertEqual(try Data(contentsOf: u), before)
    }

    func testExportsLeaveOutWhatIdentifiesAPerson() throws {
        let u = try picture(300, 200, "a.jpg", [kCGImagePropertyExifDictionary: [kCGImagePropertyExifBodySerialNumber: "SN123", kCGImagePropertyExifCameraOwnerName: "Someone", kCGImagePropertyExifISOSpeedRatings: [200]],
                                                kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 1.3, kCGImagePropertyGPSLatitudeRef: "N"]])
        let out = dir.appendingPathComponent("out.jpg")
        var s = DevelopSettings(); s.stock = FilmStock.builtIn.first { $0.id == "soot3200" }!; s.format = .pocket110
        try Exporter.export(u, settings: s, to: out, options: ExportOptions())
        let p = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithURL(out as CFURL, nil)!, 0, nil) as! [CFString: Any]
        let x = p[kCGImagePropertyExifDictionary] as? [CFString: Any]
        XCTAssertNotNil(x?[kCGImagePropertyExifISOSpeedRatings]); XCTAssertNil(x?[kCGImagePropertyExifBodySerialNumber]); XCTAssertNil(x?[kCGImagePropertyExifCameraOwnerName])
        XCTAssertNil(p[kCGImagePropertyGPSDictionary])
    }

    func testTasteIsNotErasedWhenUnreadable() throws {
        let u = dir.appendingPathComponent("taste.md"), old = Data([0x2D, 0x20, 0xFF, 0x0A]); try old.write(to: u)
        XCTAssertThrowsError(try Taste.remember("more", in: u)); XCTAssertEqual(try Data(contentsOf: u), old)
    }

    func testNamesAreSafeForFilesAndTerminals() {
        XCTAssertEqual("50/50: a".fileSafe, "50-50- a"); XCTAssertEqual("a\u{1B}[31mb\nc".plainLine, "a [31mb c")
    }
}
