import CoreImage
import XCTest
@testable import CrystallineCore

/// The AI pipeline, with a stand-in for the AI.
final class AutoTests: XCTestCase {
    private var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("crystalline-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: dir) }

    private func photo(_ name: String, grey: CGFloat = 0.5) throws -> URL {
        let c = CGContext(data: nil, width: 150, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.setFillColor(CGColor(srgbRed: grey, green: grey, blue: grey, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 150, height: 100))
        let u = dir.appendingPathComponent(name); try ContactSheet.write(c.makeImage()!, to: u, options: ExportOptions()); return u
    }

    /// Answers from a list of plans and remembers what it was shown.
    private final class Fake: Printer {
        let name = "fake"; var answers: [Plan]; var asked: [[Piece]] = []
        init(_ a: [Plan]) { answers = a }
        func ask(system: String, pieces: [Piece], schema: [String: Any]) throws -> Data { asked.append(pieces); return try JSONEncoder().encode(answers.removeFirst()) }
        func text(_ i: Int) -> String { asked[i].map { if case .text(let t) = $0 { return t }; return "" }.joined(separator: "\n") }
        func pictures(_ i: Int) -> Int { asked[i].filter { if case .picture = $0 { return true }; return false }.count }
    }
    private func plan(_ r: ClosedRange<Int>, _ look: String = "L", _ numbers: [String: Double] = [:], stock: String = "soot3200") -> Plan {
        Plan(look: look, recipes: r.map { var x = Recipe(photo: $0, stock: stock); x.format = "pocket110"; x.numbers = numbers; return x })
    }

    func testRecipeIsHeldInRangeAndApplied() throws {
        let json = #"{"photo":1,"stock":"soot3200","paper":"matte","format":"half","exposure":99,"contrast":0.8,"grainSize":2,"grainAmount":-5,"surprise":3}"#
        let s = try JSONDecoder().decode(Recipe.self, from: Data(json.utf8)).settings(stocks: FilmStock.builtIn)
        XCTAssertEqual(s.stock.id, "soot3200"); XCTAssertEqual(s.paperID, "matte"); XCTAssertEqual(s.format, .half)
        XCTAssertEqual(s.exposure, 2); XCTAssertEqual(s.contrast, 0.8); XCTAssertEqual(s.grainSize, 2); XCTAssertEqual(s.grainAmount, 0); XCTAssertEqual(s.saturation, 1)
        for bad in [("stock", "nope"), ("paper", "nope"), ("format", "nope")] {
            let j = json.replacingOccurrences(of: #""\#(bad.0)":"[a-z0-9]+""#, with: #""\#(bad.0)":"\#(bad.1)""#, options: .regularExpression)
            XCTAssertThrowsError(try JSONDecoder().decode(Recipe.self, from: Data(j.utf8)).settings(stocks: FilmStock.builtIn), bad.0)
        }
    }

    func testEveryControlHasASafeHomeAndIsInTheSchema() throws {
        let schema = Plan.schema(stocks: FilmStock.builtIn)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(schema))
        let recipe = ((schema["properties"] as! [String: Any])["recipes"] as! [String: Any])["items"] as! [String: Any]
        XCTAssertEqual(Set(recipe["required"] as! [String]), Set((recipe["properties"] as! [String: Any]).keys))
        for c in Recipe.controls { XCTAssertTrue(c.range.contains(c.home)); XCTAssertEqual(DevelopSettings()[keyPath: c.path], c.home, "\(c.key) should start where the app starts") }
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Recipe(photo: 1, stock: "harbor400"))) as! [String: Any]
        XCTAssertEqual(Set(encoded.keys), Set(recipe["required"] as! [String]))
    }

    func testLooksDevelopsLooksAgainAndKeepsNamesPrivate() throws {
        let shots = try (1...2).map { try AutoDevelop.Shot(number: $0, url: photo("Secret Place \($0).jpg")) }
        let ai = Fake([plan(1...2), plan(1...2, "L", ["exposure": 0.5]), plan(1...2, "L", ["exposure": 0.5])])
        var job = AutoDevelop(brief: Brief(stocks: FilmStock.builtIn, look: "dreamy", taste: "- I like deep shadows")); job.references = [try photo("Liked.jpg")]
        let out = try job.plan(shots, with: ai, reviews: 3)
        XCTAssertEqual(ai.asked.count, 3, "stops as soon as a review changes nothing")
        XCTAssertEqual(ai.pictures(0), 3); XCTAssertEqual(ai.pictures(1), 3)
        XCTAssertEqual(out.recipes.map { $0.numbers["exposure"] }, [0.5, 0.5]); XCTAssertEqual(out.files?.count, 2)
        for i in 0..<3 {
            XCTAssertTrue(ai.text(i).contains("dreamy")); XCTAssertTrue(ai.text(i).contains("deep shadows"))
            for secret in ["Secret", "Liked", dir.path] { XCTAssertFalse(ai.text(i).contains(secret)) }
        }
        XCTAssertEqual(try JSONDecoder().decode(Plan.self, from: JSONEncoder().encode(out)).files, out.files)
    }

    func testMissingRecipeIsAskedForOnceMoreThenReported() throws {
        let shots = try (1...2).map { try AutoDevelop.Shot(number: $0, url: photo("\($0).jpg")) }
        let job = AutoDevelop(brief: Brief(stocks: FilmStock.builtIn))
        let ai = Fake([plan(1...1), plan(1...2)])
        XCTAssertEqual(try job.plan(shots, with: ai, reviews: 0).recipes.count, 2)
        XCTAssertTrue(ai.text(1).contains("Photo 2 has no recipe"))
        XCTAssertThrowsError(try job.plan(shots, with: Fake([plan(1...1), plan(1...1)]), reviews: 0))
        XCTAssertThrowsError(try job.plan(shots, with: Fake([plan(1...2, stock: "nope"), plan(1...2, stock: "nope")]), reviews: 0))
    }

    func testBigSetsKeepOneLook() throws {
        let u = try photo("a.jpg"), shots = try (1...14).map { try AutoDevelop.Shot(number: $0, url: u) }
        let ai = Fake([plan(1...12, "Golden album"), plan(13...14, "Something else")])
        let out = try AutoDevelop(brief: Brief(stocks: FilmStock.builtIn)).plan(shots, with: ai, reviews: 0)
        XCTAssertEqual(out.recipes.map(\.photo), Array(1...14)); XCTAssertEqual(out.look, "Golden album")
        XCTAssertTrue(ai.text(1).contains("Golden album")); XCTAssertTrue(ai.text(1).contains("soot3200"))
    }

    func testReadingAnswers() throws {
        let good = #"{"type":"system"}"# + "\n" + #"{"type":"result","is_error":false,"structured_output":{"look":"x","recipes":[]}}"# + "\n"
        XCTAssertEqual(try JSONDecoder().decode(Plan.self, from: ClaudeCommand.answer(in: Data(good.utf8), errors: "")).look, "x")
        for bad in ["", "noise", #"{"type":"result","is_error":true,"result":"Not logged in"}"#, #"{"type":"result","is_error":false,"result":"hello"}"#] { XCTAssertThrowsError(try ClaudeCommand.answer(in: Data(bad.utf8), errors: "")) }
        let ok = #"{"stop_reason":"end_turn","content":[{"type":"thinking","thinking":""},{"type":"text","text":"{\"look\":\"y\",\"recipes\":[]}"}]}"#
        XCTAssertEqual(try JSONDecoder().decode(Plan.self, from: ClaudeAPI.answer(in: Data(ok.utf8), status: 200)).look, "y")
        for (body, status) in [(#"{"stop_reason":"refusal","content":[]}"#, 200), (#"{"stop_reason":"max_tokens","content":[{"type":"text","text":"{"}]}"#, 200), (#"{"stop_reason":"schema_enforcement_failed","content":[]}"#, 200), (#"{"error":{"message":"bad key"}}"#, 401), ("", 500)] {
            XCTAssertThrowsError(try ClaudeAPI.answer(in: Data(body.utf8), status: status))
        }
    }

    func testTasteIsRememberedAndHabitsHaveNoNames() throws {
        let f = dir.appendingPathComponent("new/taste.md")
        XCTAssertEqual(Taste.notes(f), ""); try Taste.remember("warm skin", in: f); try Taste.remember("no fade", in: f)
        XCTAssertEqual(Taste.notes(f), "- warm skin\n- no fade")
        var s = DevelopSettings(); s.stock = FilmStock.builtIn[4]; s.contrast = 1.2
        try JSONEncoder().encode(["/Private/Someone.dng": s, "/Private/Plain.dng": DevelopSettings()]).write(to: dir.appendingPathComponent("edits.json"))
        XCTAssertEqual(Taste.habits(dir), ["Stagelight 500T, contrast 1.20"])
    }

    func testShadowsAndHighlightsKeepColour() throws {
        let gpu = try GPU.shared.get(), engine = FilmEngine(gpu: gpu)
        for (level, key) in [(0.02, \DevelopSettings.shadows), (1.2, \DevelopSettings.highlights)] {
            let c = CIColor(red: level * 1.6, green: level, blue: level * 0.7, colorSpace: GPU.linearP3)!
            try engine.load(CIImage(color: c).cropped(to: CGRect(x: 0, y: 0, width: 32, height: 32)), meterStops: 0)
            func print(_ v: Double) throws -> (Double, Double) {
                var s = DevelopSettings(); s.sharpen = 0; s[keyPath: key] = v; try engine.render(s, crystals: false)
                let p = gpu.pixels(engine.image()!, long: 32).0; let r = Double(p[2100]), b = Double(p[2102]); return (Double(p[2101]), (r - b) / max(r, 1e-6))
            }
            let plain = try print(0), moved = try print(key == \.shadows ? 1.5 : -1.5)
            XCTAssertTrue(key == \.shadows ? moved.0 > plain.0 * 1.2 : moved.0 < plain.0 * 0.9)
            XCTAssertGreaterThan(moved.1, plain.1 * 0.9, "colour should survive")
        }
    }
}
