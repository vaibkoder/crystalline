import CoreGraphics
import CoreImage
import CoreText
import Foundation

/// Puts a photo on a real piece of film: unexposed rebate, perforations, and an edge print
/// that is exposed as light, so it picks up grain and halation like everything else.
public enum FilmFrame {
    /// A place on a horizontal contact strip, where photos stay upright.
    public struct Strip {
        /// Distance from the start of the strip, so the perforations line up between frames.
        public var offset: Double
        public init(offset: Double) { self.offset = offset }
    }

    public static let filmHeight = 35.0, frameHeight = 24.0, gap = 2.0

    /// Strip length in millimetres that a photo of this shape takes.
    public static func stripWidth(aspect: Double) -> Double { frameHeight * aspect + gap }

    public static func number(for url: URL) -> Int {
        let digits = url.deletingPathExtension().lastPathComponent.reversed().prefix { $0.isNumber }.reversed()
        return ((Int(String(digits.suffix(6))) ?? 0) % 36) + 1
    }

    /// `light` is the scene brightness that exposes the film to one stop-neutral unit.
    static func build(_ photo: CIImage, settings s: DevelopSettings, number: Int, strip: Strip?, light: Double) -> (image: CIImage, microns: Double) {
        let e = photo.extent
        if s.border == .carrier, strip == nil { return carrier(photo, settings: s, seed: UInt64(truncatingIfNeeded: number)) }

        // Work with the film running left to right.
        let perforated = strip != nil || s.format == .full35 || s.format == .half
        let photoLandscape = e.width >= e.height
        let along = s.format == .half ? !photoLandscape : photoLandscape      // photo already lies along the strip?
        let turn = strip == nil && !along
        let image = turn ? rotate(photo, clockwise: true) : photo
        let w = image.extent.width, h = image.extent.height

        let film: Double, margin: Double, side: Double, ppm: Double
        let bleed = s.border == .bleed && strip == nil && perforated
        if strip != nil { ppm = h / frameHeight; film = filmHeight; margin = (filmHeight - frameHeight) / 2; side = gap / 2 }
        else if bleed { ppm = h / filmHeight; film = filmHeight; margin = 0; side = 0 }
        else if perforated {
            ppm = max(h / frameHeight, w / (s.format == .half ? 18 : 36))
            film = filmHeight; margin = (filmHeight - h / ppm) / 2; side = gap
        } else {
            ppm = max(w, h) / (s.format.longSide / 1000)
            margin = s.format == .pocket110 ? 1.6 : 3.2; side = margin; film = h / ppm + 2 * margin
        }
        let W = Int((w + 2 * side * ppm).rounded()), H = Int((film * ppm).rounded())
        let offset = strip?.offset ?? 1.1

        // Film shape: white where there is film.
        let mask = draw(W, H, gray: true) { c in
            c.setFillColor(gray: 1, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: W, height: H))
            guard perforated else { return }
            c.setFillColor(gray: 0, alpha: 1)
            let pitch = 4.75, hw = 1.98, hh = 2.79
            var x = -(offset.truncatingRemainder(dividingBy: pitch)) - pitch
            while x < Double(W) / ppm + pitch {
                for y in [2.0, film - 2.0 - hh] {
                    let r = CGRect(x: x * ppm, y: y * ppm, width: hw * ppm, height: hh * ppm)
                    c.addPath(CGPath(roundedRect: r, cornerWidth: 0.5 * ppm, cornerHeight: 0.5 * ppm, transform: nil))
                }
                x += pitch
            }
            c.fillPath()
        }
        // Edge print: small lamps in the film factory.
        let print = draw(W, H, gray: false) { c in
            let bw = s.stock.kind == .blackAndWhite
            let ink = bw ? CGColor(red: 1, green: 1, blue: 1, alpha: 1) : CGColor(red: 1, green: 0.72, blue: 0.28, alpha: 1)
            c.setFillColor(ink)
            let band = perforated ? 1.0 : margin * 0.5, size = (perforated ? 1.75 : min(2.2, margin * 0.75)) * ppm
            func text(_ t: String, _ x: Double, top: Bool, anchor: Double = 0) {
                let font = CTFontCreateWithName("DINCondensed-Bold" as CFString, size, nil)
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: t, attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink,
                    NSAttributedString.Key(kCTKernAttributeName as String): size * 0.06]))
                let b = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
                c.textPosition = CGPoint(x: x * ppm - b.width * anchor, y: (top ? film - band : band) * ppm - b.midY)
                CTLineDraw(line, c)
            }
            let L = Double(W) / ppm
            text(s.stock.name.uppercased(), L * 0.08, top: true)
            if L > 22 { text("CRYSTALLINE FILM", L * 0.62, top: true) }
            text("▸ \(number)", L * 0.12, top: false)
            text("▸ \(number)A", L * 0.62, top: false)
            // Machine-readable bars, different for every frame.
            var bits = UInt64(truncatingIfNeeded: number) &* 0x9E3779B97F4A7C15 ^ s.stock.name.utf8.reduce(UInt64(7)) { ($0 &* 31) &+ UInt64($1) }
            let u = 0.32
            var x = L * 0.30
            let y = (band - 0.55) * ppm
            for _ in 0..<13 {
                if x + u > L * 0.58 { break }
                c.fill(CGRect(x: x * ppm, y: y, width: u * ppm * 0.98, height: 0.5 * ppm))
                if bits & 1 == 1 { c.fill(CGRect(x: x * ppm, y: y + 0.55 * ppm, width: u * ppm, height: 0.5 * ppm)) }
                bits >>= 1; x += u * (bits & 2 == 2 ? 2 : 1.4)
            }
        }
        let rect = CGRect(x: 0, y: 0, width: W, height: H)
        let k = light * 2.2
        let lamps = CIImage(cgImage: print).applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: k, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: k, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: k, w: 0)])
        let placed = image.transformed(by: CGAffineTransform(translationX: ((CGFloat(W) - w) / 2).rounded(), y: ((CGFloat(H) - h) / 2).rounded()))
            .composited(over: CIImage(color: .black).cropped(to: rect)).cropped(to: rect)
        let lit = lamps.addingLight(to: placed)
        var out = cut(lit, mask, rect)
        if turn { out = rotate(out, clockwise: false) }
        return (out, 1000 / ppm)
    }

    /// The black, uneven outline of a negative carrier someone filed out by hand.
    private static func carrier(_ photo: CIImage, settings s: DevelopSettings, seed: UInt64) -> (image: CIImage, microns: Double) {
        let w = photo.extent.width, h = photo.extent.height, long = max(w, h)
        let m = (long * 0.055).rounded()
        let W = Int(w + 2 * m), H = Int(h + 2 * m)
        var state = seed &* 0x9E3779B97F4A7C15 | 1
        func random() -> Double { state = state &* 6364136223846793005 &+ 1442695040888963407; return Double(state >> 33) / Double(1 << 31) }
        // Filing leaves long waves with small burrs on top.
        func wobble(_ n: Int) -> [Double] {
            let a = (0..<9).map { _ in random() - 0.5 }, b = (0..<90).map { _ in random() - 0.5 }
            func at(_ v: [Double], _ t: Double) -> Double {
                let x = t * Double(v.count - 1), i = min(Int(x), v.count - 2), f = x - Double(i), g = f * f * (3 - 2 * f)
                return v[i] * (1 - g) + v[i + 1] * g
            }
            return (0...n).map { let t = Double($0) / Double(n); return at(a, t) * 0.010 + at(b, t) * 0.0032 }
        }
        let mask = draw(W, H, gray: true) { c in
            let n = 260, base = long * 0.017
            let p = CGMutablePath()
            let sides = (0..<4).map { _ in (wobble(n), base * (0.75 + 0.6 * random())) }
            func add(_ x: Double, _ y: Double) { p.isEmpty ? p.move(to: CGPoint(x: x, y: y)) : p.addLine(to: CGPoint(x: x, y: y)) }
            let x0 = m, x1 = m + w, y0 = m, y1 = m + h
            for i in 0...n { let t = Double(i) / Double(n), (o, b) = sides[0]; add(x0 - sides[3].1 + (w + sides[3].1 + sides[1].1) * t, y0 - b + o[i] * long) }
            for i in 0...n { let t = Double(i) / Double(n), (o, b) = sides[1]; add(x1 + b + o[i] * long, y0 - sides[0].1 + (h + sides[0].1 + sides[2].1) * t) }
            for i in 0...n { let t = Double(i) / Double(n), (o, b) = sides[2]; add(x1 + sides[1].1 - (w + sides[3].1 + sides[1].1) * t, y1 + b + o[i] * long) }
            for i in 0...n { let t = Double(i) / Double(n), (o, b) = sides[3]; add(x0 - b + o[i] * long, y1 + sides[2].1 - (h + sides[0].1 + sides[2].1) * t) }
            p.closeSubpath()
            c.setFillColor(gray: 1, alpha: 1); c.setStrokeColor(gray: 1, alpha: 1)
            c.setLineJoin(.round); c.setLineWidth(long * 0.004)
            c.addPath(p); c.drawPath(using: .fillStroke)
        }
        let rect = CGRect(x: 0, y: 0, width: W, height: H)
        let placed = photo.transformed(by: CGAffineTransform(translationX: m, y: m)).composited(over: CIImage(color: .black).cropped(to: rect)).cropped(to: rect)
        return (cut(placed, mask, rect), s.format.longSide / Double(long))
    }

    private static func cut(_ image: CIImage, _ mask: CGImage, _ rect: CGRect) -> CIImage {
        image.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: CIImage(color: .clear).cropped(to: rect),
            kCIInputMaskImageKey: CIImage(cgImage: mask, options: [.colorSpace: NSNull()])]).cropped(to: rect)
    }

    private static func rotate(_ i: CIImage, clockwise: Bool) -> CIImage {
        let r = i.transformed(by: CGAffineTransform(rotationAngle: clockwise ? -.pi / 2 : .pi / 2))
        return r.transformed(by: CGAffineTransform(translationX: -r.extent.minX.rounded(), y: -r.extent.minY.rounded()))
    }

    private static func draw(_ w: Int, _ h: Int, gray: Bool, _ body: (CGContext) -> Void) -> CGImage {
        let c = gray
            ? CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.linearGray)!, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            : CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.setFillColor(gray: 0, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        body(c)
        return c.makeImage()!
    }
}

extension CIImage {
    /// Sum of two opaque pictures. Core Image also sums their opacity, to 2, so that is put back.
    func addingLight(to other: CIImage) -> CIImage {
        applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: other]).applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 2, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 2, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: 2, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
    }
}
