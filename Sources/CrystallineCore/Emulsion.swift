import Foundation
import simd

/// Average behaviour of a stock, worked out on the CPU from the same crystal
/// statistics the GPU draws from. It drives the live proof, the chemistry map
/// and the printer balance, so neutral greys print neutral for every stock.
struct Emulsion {
    static let lutSize = 512
    static let xMin = -16.0, xMax = 20.0
    /// Mean photon hits at which half of the largest crystals become developable (four-hit rule).
    static let threshold = 3.672

    let stock: FilmStock
    let layers: Int
    /// Developed silver density per layer against stops above threshold.
    private(set) var silver: [SIMD3<Double>] = []
    var midStops: Double
    let latitude: SIMD3<Double>
    /// Highest density a scanner can measure in each layer.
    private(set) var dmax: SIMD3<Double>
    private let cloud: Double
    /// Dye rows for the average-density proof; see `lumpiness`.
    private(set) var proofDyeRows: [SIMD3<Double>] = []
    let sizeSigma: Double
    let sizeSpeed: Double
    /// Density one unit-area crystal adds to one cell.
    private(set) var dyePerCrystal = SIMD3<Double>(repeating: 0)
    let exposureRows: [SIMD3<Double>]
    let dyeRows: [SIMD3<Double>]
    let couplingRows: [SIMD3<Double>]
    /// Extra light the film gets, and the exposure that prints as mid grey.
    private(set) var refStops: Double
    private(set) var refDensity = SIMD3<Double>(repeating: 0)
    private(set) var gain = SIMD3<Double>(repeating: 1)

    var isSlide: Bool { stock.kind == .slide }

    init(_ s: DevelopSettings) {
        let stock = s.stock
        self.stock = stock
        layers = stock.layerCount
        func v3(_ a: [Double], _ fallback: Double = 0) -> SIMD3<Double> {
            SIMD3(a.count > 0 ? a[0] : fallback, a.count > 1 ? a[1] : fallback, a.count > 2 ? a[2] : fallback)
        }
        // Longer development brings in the slower crystals and gives each one more dye.
        let quicker = max(0.5, 1 - 0.05 * s.push), denser = max(0.5, 1 + 0.10 * s.push)
        latitude = v3(stock.latitude, 8) * quicker
        dmax = v3(stock.dmax, 2.2) * denser
        sizeSigma = (stock.sizeSpread * s.grainVariation).held(0.02...2)
        sizeSpeed = stock.sizeSpeed
        cloud = Emulsion.cloudRadius(s)
        midStops = stock.midStops
        refStops = s.overexpose

        exposureRows = Emulsion.exposureMatrix(stock)
        let k = stock.dyeImpurity
        dyeRows = layers == 1
            ? [SIMD3(1, 0, 0), SIMD3(1, 0, 0), SIMD3(1, 0, 0)]
            : [SIMD3(1, 0.05 * k, 0.0), SIMD3(0.10 * k, 1, 0.05 * k), SIMD3(0.04 * k, 0.16 * k, 1)]
        // By-products follow how far development has gone, not how much dye that made. Otherwise they would undo a push.
        let held = quicker / denser, c = stock.coupling * s.coupling * held, a = stock.adjacency * s.adjacency * held
        couplingRows = layers == 1
            ? [SIMD3(a, 0, 0), SIMD3(0, 0, 0), SIMD3(0, 0, 0)]
            : [SIMD3(a, c * 0.55, c * 0.35), SIMD3(c * 0.45, a, c * 0.45), SIMD3(c * 0.35, c * 0.55, a)]   // equal sums keep greys neutral

        proofDyeRows = dyeRows
        buildCurves()
        if isSlide {
            // Pick the film speed so mid grey lands on a mid-grey density.
            var lo = -4.0, hi = 10.0
            for _ in 0..<40 {
                midStops = (lo + hi) / 2
                if neutral(0).y > 0.80 { lo = midStops } else { hi = midStops }
            }
        }
        if s.push != 0 {
            // A pushed film gets as much less light as its longer development makes up for in mid grey.
            // It is printed like the normal film, so the contrast it gained shows, and so do the shadows it lost.
            var plain = s; plain.push = 0
            let normal = Emulsion(plain), target = normal.neutral(normal.refStops).sum(), sign = isSlide ? -1.0 : 1
            var lo = refStops - 12, hi = refStops + 12
            for _ in 0..<40 {
                refStops = (lo + hi) / 2
                if (neutral(refStops).sum() - target) * sign > 0 { hi = refStops } else { lo = refStops }
            }
            refDensity = neutral(refStops); gain = normal.gain
            return
        }
        refDensity = neutral(refStops)
        let slope = (neutral(refStops + 1) - neutral(refStops - 1)) / 2
        for i in 0..<3 { gain[i] = 1 / max(0.04, abs(slope[i])) }
    }

    private mutating func buildCurves() {
        let n = Emulsion.lutSize
        let nv = 40, na = 15
        // Gauss-like quadrature over crystal size.
        var az: [(Double, Double)] = []
        var norm = 0.0
        for i in 0..<na {
            let z = -3 + 6 * Double(i) / Double(na - 1)
            let w = exp(-0.5 * z * z); norm += w
            az.append((exp(sizeSigma * z - 0.5 * sizeSigma * sizeSigma), w))
        }
        silver = Array(repeating: .zero, count: n)
        var lumpiness = SIMD3<Double>(repeating: 1)
        let table = Emulsion.measuredTable(cloud: cloud)
        func measured(_ w: Double) -> Double {
            let t = min(max((log2(max(w, 1e-9)) + 12) * 4, 0), Double(table.count) - 1.001), i = Int(t), f = t - Double(i)
            return w * (table[i] * (1 - f) + table[i + 1] * f)
        }
        for l in 0..<layers {
            var nodes: [(q: Double, w: Double, p: Double)] = []
            var mean = 0.0
            for j in 0..<nv {
                let v = (Double(j) + 0.5) / Double(nv)
                for (a, w) in az {
                    let dye = a * exp2(-sizeSpeed * v), p = w / norm / Double(nv)
                    nodes.append((Emulsion.threshold * a * exp2(-latitude[l] * v), dye, p)); mean += dye * p
                }
            }
            // Add dye until the film measures its rated density, within reason.
            let population = stock.population
            var dye = dmax[l] / (population * mean), total = 0.0
            for _ in 0..<6 {
                total = nodes.reduce(0) { $0 + $1.p * measured($1.w * dye) } * population
                dye = min(dye * dmax[l] / total, 1.5 * dmax[l] / (population * mean))
            }
            total = nodes.reduce(0) { $0 + $1.p * measured($1.w * dye) } * population
            dyePerCrystal[l] = dye
            dmax[l] = total
            lumpiness[l] = dye * mean * population / total
            for k in nodes.indices { nodes[k].w = nodes[k].p * measured(nodes[k].w * dye) * population }
            for i in 0..<n {
                let e = exp2(Emulsion.xMin + (Emulsion.xMax - Emulsion.xMin) * Double(i) / Double(n - 1))
                var d = 0.0
                for node in nodes {
                    let q = e * node.q
                    d += node.w * (q > 40 ? 1 : 1 - exp(-q) * (1 + q + q * q / 2 + q * q * q / 6))
                }
                silver[i][l] = d
            }
        }
        if layers == 1 {
            for i in 0..<n { silver[i] = SIMD3(repeating: silver[i].x) }
            dmax = SIMD3(repeating: dmax.x)
        } else {
            // A dye's faint side absorptions barely saturate, so they follow true dye amount.
            for i in 0..<3 { for j in 0..<3 where i != j { proofDyeRows[i][j] *= lumpiness[j] } }
        }
    }

    static func cloudRadius(_ s: DevelopSettings) -> Double { min(2.0, max(0.55, s.stock.cloud * s.grainSoftness)) }

    /// Light leaks between dye clouds, so a scanner measures less density than the dye
    /// that is really there. Crystals land independently (a Poisson process), which makes
    /// the average transmission exact: each crystal of density w counts as
    /// (1/ln 10) * sum over cells of <1 - 10^(-w * footprint)>.
    /// Returns measured/true for w = 2^(i/4 - 12).
    static func measuredTable(cloud: Double) -> [Double] {
        var prints: [Double] = []
        let n = 6
        for a in 0..<n { for b in 0..<n {
            func axis(_ k: Int) -> [Double] {
                let off = (Double(k) + 0.5) / Double(n)
                let w = (-2...2).map { max(cloud - abs(Double($0) + 0.5 - off), 0) }, sum = w.reduce(0, +)
                return w.map { $0 / sum }
            }
            let x = axis(a), y = axis(b)
            for i in x where i > 0 { for j in y where j > 0 { prints.append(i * j) } }
        } }
        return (0..<72).map { i in
            let w = exp2(Double(i) / 4 - 12)
            return prints.reduce(0) { $0 - expm1(-M_LN10 * w * $1) } / Double(n * n) / (M_LN10 * w)
        }
    }

    func developed(_ stops: SIMD3<Double>) -> SIMD3<Double> {
        var r = SIMD3<Double>()
        for l in 0..<3 {
            let t = (stops[l] + midStops - Emulsion.xMin) / (Emulsion.xMax - Emulsion.xMin) * Double(Emulsion.lutSize - 1)
            let c = min(max(t, 0), Double(Emulsion.lutSize) - 1.001)
            let i = Int(c), f = c - Double(i)
            r[l] = silver[i][l] * (1 - f) + silver[i + 1][l] * f
        }
        return r
    }

    /// Scanner densities of an even patch exposed `stops` away from mid grey.
    func neutral(_ stops: Double) -> SIMD3<Double> { scan(SIMD3(repeating: stops)) }

    func scan(_ x: SIMD3<Double>) -> SIMD3<Double> {
        let d0 = developed(x)
        var held = SIMD3<Double>()
        for i in 0..<3 { held[i] = simd_dot(couplingRows[layers == 1 ? 0 : i], d0) }
        var d = developed(x - held)
        if isSlide { d = dmax - d }
        return SIMD3(simd_dot(proofDyeRows[0], d), simd_dot(proofDyeRows[1], d), simd_dot(proofDyeRows[2], d))
    }

    /// Integrates each layer's spectral sensitivity against a smooth red/green/blue
    /// split of the spectrum. Rows sum to one, so a neutral scene exposes evenly.
    static func exposureMatrix(_ stock: FilmStock) -> [SIMD3<Double>] {
        func step(_ l: Double, _ c: Double, _ w: Double) -> Double { 1 / (1 + exp(-(l - c) / w)) }
        return (0..<3).map { i in
            var row = SIMD3<Double>()
            let peak = stock.peaks[min(i, stock.peaks.count - 1)], width = stock.widths[min(i, stock.widths.count - 1)]
            // Black and white film sees everything, with a tilt set by its peak.
            let pan = stock.kind == .blackAndWhite && stock.peaks[0] > 600
            for l in stride(from: 380.0, through: 720, by: 5) {
                let z = (l - peak) / width
                let s = pan ? (l < 660 ? 1.0 : exp(-pow((l - 660) / 20, 2))) : exp(-0.5 * z * z)
                let b = 1 - step(l, 497, 7), r = step(l, 591, 7)
                row += s * SIMD3(r, max(0, 1 - b - r), b)
            }
            return row / (row.x + row.y + row.z)
        }
    }

    /// Light that scatters in the emulsion, crosses the clear base, reflects off its
    /// back face and returns. Beyond the critical angle it all reflects, which is
    /// what gives halation its ring.
    static func halationKernel(radius: Int, pitch: Double, baseThickness t: Double) -> [Float] {
        let n = 1.48
        func reflectance(_ c: Double) -> Double {
            let s2 = n * n * (1 - c * c)
            if s2 >= 1 { return 1 }
            let ct = sqrt(1 - s2)
            let rs = (n * c - ct) / (n * c + ct), rp = (c - n * ct) / (c + n * ct)
            return 0.5 * (rs * rs + rp * rp)
        }
        var k = [Double](), sum = 0.0
        let sub = 5
        for y in -radius...radius {
            for x in -radius...radius {
                var acc = 0.0
                for j in 0..<sub { for i in 0..<sub {
                    let dx = (Double(x) + (Double(i) + 0.5) / Double(sub) - 0.5) * pitch
                    let dy = (Double(y) + (Double(j) + 0.5) / Double(sub) - 0.5) * pitch
                    let r = sqrt(dx * dx + dy * dy)
                    if r > (Double(radius) + 0.5) * pitch { continue }
                    for bounce in 1...2 {
                        let path = 2 * t * Double(bounce)
                        let c = path / sqrt(path * path + r * r)
                        let R = pow(reflectance(c), Double(2 * bounce - 1))
                        acc += R * pow(c, 4) / (path * path) * exp(-0.25 * path / (2 * t) / c)
                    }
                } }
                k.append(acc); sum += acc
            }
        }
        return k.map { Float($0 / sum) }
    }
}
