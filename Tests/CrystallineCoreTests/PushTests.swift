import CoreImage
import simd
import XCTest
@testable import CrystallineCore

/// Pushing is less light and longer development: more contrast and grain, darker shadows, the same mid grey.
final class PushTests: XCTestCase {
    private func film(_ f: FilmStock, _ push: Double, over: Double = 0) -> Emulsion {
        var s = DevelopSettings(); s.stock = f; s.push = push; s.overexpose = over; return Emulsion(s)
    }
    /// Stops on the print, per layer, for a grey `x` stops from the middle one.
    private func print(_ e: Emulsion, _ x: Double) -> SIMD3<Double> {
        let d = e.neutral(e.refStops + x) - e.refDensity
        return e.isSlide ? -d / e.refDensity : d * e.gain
    }

    func testPushRaisesContrastOnEveryFilmAndPullLowersIt() {
        for f in FilmStock.builtIn {
            let steps = [-2.0, -1, 0, 1, 2, 3].map { p -> (mid: Double, dark: Double) in
                let e = film(f, p); return ((print(e, 1) - print(e, -1)).sum(), print(e, -3).sum())
            }
            for (a, b) in zip(steps, steps.dropFirst()) {
                XCTAssertGreaterThan(b.mid / a.mid, 1.05, f.name); XCTAssertLessThan(b.mid / a.mid, 1.25, f.name)
                XCTAssertLessThan(b.dark, a.dark, f.name)
            }
        }
    }

    func testPushKeepsMidGreyAndGivesNegativesLessLight() {
        for f in FilmStock.builtIn { for over in [0.0, 1.5] {
            let plain = film(f, 0, over: over)
            for p in [-2.0, -0.4, 1, 3] {
                let e = film(f, p, over: over)
                XCTAssertEqual(e.refDensity.sum(), plain.refDensity.sum(), accuracy: 0.01, f.name)
                if !e.isSlide { XCTAssertLessThan((e.refStops - over) * p, 0, f.name) }
            }
        } }
    }

    func testExtremePushesStayFinite() {
        for f in FilmStock.builtIn { for p in [-4.0, 6] { for over in [-8.0, 8] {
            let e = film(f, p, over: over)
            for x in [-6.0, 0, 6] { XCTAssertTrue(print(e, x).sum().isFinite, "\(f.name) \(p) \(over)") }
        } } }
    }

    func testPushedCrystalsAreGrainierAndMatchTheirProof() throws {
        let e = FilmEngine(gpu: try GPU.shared.get()); e.longSideOverride = 240 * 8.93
        let grey = CIImage(color: CIColor(red: 0.18, green: 0.18, blue: 0.18, colorSpace: GPU.linearP3)!).cropped(to: CGRect(x: 0, y: 0, width: 240, height: 160))
        try e.load(grey, meterStops: 0)
        /// Average and spread of the green layer, in stops.
        func green(_ s: DevelopSettings, crystals: Bool) throws -> (mean: Double, spread: Double) {
            try e.render(s, crystals: crystals)
            var out = [Float](repeating: 0, count: 240 * 160 * 4)
            let i = try XCTUnwrap(e.image()); e.gpu.ci.render(i, toBitmap: &out, rowBytes: 240 * 16, bounds: i.extent, format: .RGBAf, colorSpace: GPU.linearP3)
            let v = stride(from: 1, to: out.count, by: 4).map { log2(max(Double(out[$0]), 1e-4)) }, m = v.reduce(0, +) / Double(v.count)
            return (m, (v.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(v.count)).squareRoot())
        }
        for id in ["harbor400", "nightshade800", "pressroom400", "alpine50"] {
            var spread: [Double] = []
            for push in [-1.0, 0, 2] {
                var s = DevelopSettings(); s.stock = FilmStock.builtIn.first { $0.id == id }!; s.push = push
                let proof = try green(s, crystals: false), film = try green(s, crystals: true)
                XCTAssertEqual(film.mean, proof.mean, accuracy: 0.16, "\(id) \(push)"); XCTAssertEqual(proof.mean, log2(0.18), accuracy: 0.2, "\(id) \(push)")
                spread.append(film.spread)
            }
            XCTAssertLessThan(spread[0], spread[1] * 0.98, id); XCTAssertGreaterThan(spread[2], spread[1] * 1.05, id)
        }
    }
}
