import AppKit
import CoreImage
import CrystallineCore
import XCTest
@testable import Crystalline

/// The app's own behaviour: comparing before and after, and previews that follow undo.
@MainActor
final class AppTests: XCTestCase {
    private static let dir: URL = {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("crystalline-app-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    override class func tearDown() { MainActor.assumeIsolated { try? FileManager.default.removeItem(at: dir) } }

    private func picture(_ name: String, grey: CGFloat) throws -> URL {
        let c = CGContext(data: nil, width: 360, height: 240, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.setFillColor(CGColor(srgbRed: grey, green: grey, blue: grey, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 360, height: 240))
        let url = Self.dir.appendingPathComponent(name)
        var o = ExportOptions(); o.format = .png
        try ContactSheet.write(c.makeImage()!, to: url, options: o)
        return url
    }
    private func wait(_ seconds: Double = 10, until done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(10)) }
    }
    private func model(clean: Bool = true) async throws -> AppModel {
        if clean { try? FileManager.default.removeItem(at: Self.dir.appendingPathComponent("edits.json")) }
        AppModel.testFolder = Self.dir
        let m = AppModel()
        m.add([try picture("a.png", grey: 0.6), try picture("b.png", grey: 0.1)])
        await wait { m.photos.count == 2 && m.current != nil }
        XCTAssertEqual(m.photos.count, 2)
        m.selection = m.photos[0].id
        return m
    }
    private func mouse(_ t: NSEvent.EventType, _ w: NSWindow, clicks: Int = 1) -> NSEvent {
        NSEvent.mouseEvent(with: t, location: NSPoint(x: 60, y: 45), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
    }
    private func brightness(_ i: NSImage?) -> Double {
        guard let cg = i?.cgImage(forProposedRect: nil, context: nil, hints: nil), let d = cg.dataProvider?.data as Data? else { return -1 }
        return d.enumerated().reduce(0.0) { $0 + ($1.offset % 4 == 1 ? Double($1.element) : 0) } / Double(cg.width * cg.height)
    }

    func testTwoCopiesKeepEachOthersEditsAndOpeningChangesNothing() async throws {
        let one = try await model(), two = try await model(clean: false)
        let file = Self.dir.appendingPathComponent("edits.json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path)); one.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        one.settings.exposure = 1; two.selection = two.photos[1].id; two.settings.exposure = 2
        one.flush(); two.flush()
        let three = try await model(clean: false)
        XCTAssertEqual(three.photos.map(\.settings.exposure), [1, 2])
        XCTAssertNil(three.alert)
    }

    func testDamagedEditsAreReportedAndKept() async throws {
        try Data("{oops".utf8).write(to: Self.dir.appendingPathComponent("edits.json"))
        let m = try await model(clean: false)
        XCTAssertTrue(m.alert?.contains("damaged") == true)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: Self.dir.path).contains { $0.hasPrefix("edits damaged") })
    }

    func testPressAndHoldShowsTheOriginalUntilLetGo() async throws {
        let m = try await model()
        await wait { m.darkroom.frame != nil }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 120, height: 90), styleMask: .borderless, backing: .buffered, defer: true)
        let v = FilmCanvas(model: m); w.contentView = v
        v.mouseDown(with: mouse(.leftMouseDown, w)); XCTAssertFalse(m.compare.held, "not on a plain click")
        await wait(2) { m.compare.held }; XCTAssertTrue(m.compare.held)
        v.mouseUp(with: mouse(.leftMouseUp, w)); XCTAssertFalse(m.compare.held)

        // A quick click or a double click never flashes the original.
        v.mouseDown(with: mouse(.leftMouseDown, w)); v.mouseUp(with: mouse(.leftMouseUp, w))
        v.mouseDown(with: mouse(.leftMouseDown, w, clicks: 2))
        await wait(0.4) { m.compare.held }; XCTAssertFalse(m.compare.held)
        v.mouseUp(with: mouse(.leftMouseUp, w))
        XCTAssertNotNil(m.zoom, "double click still zooms")

        // Switching photos lets go, and keeps the divider.
        m.compare.split = 0.3; m.compare.held = true; m.selection = m.photos[1].id
        XCTAssertFalse(m.compare.held); XCTAssertEqual(m.compare.split, 0.3)
        m.compare.toggle(); XCTAssertEqual(m.compare.split, 0); m.compare.toggle(); XCTAssertEqual(m.compare.split, 0.5)
    }

    func testOriginalAlwaysBelongsToThePrintBesideIt() async throws {
        let m = try await model()
        func original() -> MTLTexture? { m.darkroom.frame.flatMap { m.darkroom.originals.texture(for: $0.original) } }
        await wait { original() != nil }
        let first = original(); XCTAssertNotNil(first)
        m.settings.lensSoftness = 1; m.settings.exposure = 1
        await wait(0.3) { false }
        XCTAssertTrue(original() === first, "the look doesn't touch the original")
        m.rotate(1)
        await wait { m.darkroom.frame?.print.width == 240 && original() != nil }
        XCTAssertEqual(original()?.width, 240)
        // While the next photo loads, whatever is shown must be a pair.
        m.selection = m.photos[1].id
        for _ in 0..<60 {
            if let f = m.darkroom.frame, let o = m.darkroom.originals.texture(for: f.original) { XCTAssertEqual(o.width, f.print.width) }
            try await Task.sleep(for: .milliseconds(5))
        }
        await wait { original()?.width == 360 }
        XCTAssertEqual(m.darkroom.frame?.original.url, m.photos[1].url); XCTAssertEqual(original()?.width, 360)
    }

    func testPreviewsFollowUndoAndRedoAtOnce() async throws {
        let m = try await model()
        // The loaded film is in the first group. Waiting for every film is slow in a test build.
        let film = m.settings.stock.id
        await wait(120) { m.proofs[film] != nil }; XCTAssertNotNil(m.proofs[film])
        let plain = brightness(m.proofs[film])
        m.surprise(); XCTAssertNotNil(m.settings.second)
        await wait(120) { self.brightness(m.proofs[film]) != plain }
        let double = brightness(m.proofs[film]); XCTAssertNotEqual(double, plain)
        m.undo(); XCTAssertNil(m.settings.second)
        XCTAssertEqual(brightness(m.proofs[film]), plain, "without waiting")
        m.redo(); XCTAssertEqual(brightness(m.proofs[film]), double)
        // Undo before the double exposure's previews were done, then let everything settle.
        m.undo(); m.surprise(); m.undo()
        await wait(1) { false }
        XCTAssertEqual(brightness(m.proofs[film]), plain)
    }

    /// The control shows only when a RAW is in the frame, and one photo's choice only reaches other RAWs.
    func testRawModeStaysWithRawPhotos() async throws {
        let m = try await model()
        let raws = ["c.dng", "d.dng"].map { Self.dir.appendingPathComponent($0) }
        for r in raws { try Data("not really a RAW".utf8).write(to: r) }
        m.add(raws); let ids = m.photos.map(\.id); XCTAssertEqual(ids.count, 4)
        func modes() -> [RawMode] { m.photos.map(\.settings.rawMode) }

        m.selection = ids[0]; XCTAssertFalse(m.usesRaw)
        m.addSecond(raws[0]); XCTAssertTrue(m.usesRaw, "the second exposure is a RAW"); m.undo(); XCTAssertFalse(m.usesRaw)
        m.selection = ids[2]; XCTAssertTrue(m.usesRaw); XCTAssertEqual(m.settings.rawMode, .linear)

        // Switching changes nothing else, and is one undo step.
        m.settings.contrast = 1.3; m.settings.seed = 9
        let before = m.settings
        try await Task.sleep(for: .milliseconds(850))
        m.settings.rawMode = .macos
        var same = m.settings; same.rawMode = .linear; XCTAssertEqual(same, before)
        m.undo(); XCTAssertEqual(m.settings, before); m.redo(); XCTAssertEqual(m.settings.rawMode, .macos)

        m.applyToAll(); XCTAssertEqual(modes(), [.linear, .linear, .macos, .macos]); XCTAssertEqual(m.photos.map(\.settings.contrast), [1.3, 1.3, 1.3, 1.3])
        m.selection = ids[0]; m.copySettings(); m.selection = ids[3]; m.pasteSettings()
        XCTAssertEqual(m.settings.rawMode, .macos, "a finished picture has no say")
        m.resetAll(); XCTAssertEqual(m.settings.rawMode, .linear)
        m.selection = ids[2]; m.copySettings(); m.selection = ids[3]; m.pasteSettings(); XCTAssertEqual(m.settings.rawMode, .macos)
        m.flush()
        let again = AppModel(); again.add(raws); XCTAssertEqual(again.photos.map(\.settings.rawMode), [.macos, .macos])
    }
}
