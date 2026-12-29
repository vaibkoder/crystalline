import CoreGraphics
import CoreImage
import CoreText
import Foundation
import ImageIO

/// Grease-pencil marks.
public enum GreaseMark: String, Codable, CaseIterable, Sendable {
    case none, circle, cross
    public var next: GreaseMark { self == .none ? .circle : (self == .circle ? .cross : .none) }

    /// Hand-drawn strokes inside `r`. The seed keeps each frame's mark its own.
    public func path(in r: CGRect, seed: Int) -> CGPath {
        let p = CGMutablePath()
        var state = UInt64(bitPattern: Int64(seed)) &* 0x9E3779B97F4A7C15 | 1
        func rnd() -> CGFloat { state = state &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(state >> 40) / CGFloat(1 << 24) - 0.5 }
        switch self {
        case .none: break
        case .circle:
            let a0 = -2.3 + rnd() * 0.7, turns = 1.09 + rnd() * 0.08, tilt = rnd() * 0.12
            let wob = (0..<4).map { _ in rnd() }
            for i in 0...90 {
                let t = CGFloat(i) / 90, a = a0 - t * turns * 2 * .pi
                let k = 0.47 + 0.018 * sin(a * 2 + wob[0] * 6) + 0.014 * sin(a * 3 + wob[1] * 6) + 0.045 * (t - 0.5) * (1 + wob[2])
                let x = cos(a) * k * r.width, y = sin(a) * k * r.height
                let q = CGPoint(x: r.midX + x - y * tilt, y: r.midY + y + x * tilt)
                i == 0 ? p.move(to: q) : p.addLine(to: q)
            }
        case .cross:
            for (sx, _) in [(CGFloat(1), 0), (-1, 1)] {
                let j = (0..<4).map { _ in rnd() * 0.10 }, bow = rnd() * 0.10
                let a = CGPoint(x: r.midX - sx * r.width * (0.40 + j[0]), y: r.minY + r.height * (0.10 + abs(j[1])))
                let b = CGPoint(x: r.midX + sx * r.width * (0.40 + j[2]), y: r.maxY - r.height * (0.10 + abs(j[3])))
                p.move(to: a)
                p.addQuadCurve(to: b, control: CGPoint(x: r.midX + bow * r.width, y: r.midY + bow * r.height))
            }
        }
        return p
    }
}

public struct SheetFrame: Identifiable, Equatable, Sendable {
    public var id: String
    public var url: URL
    public var settings: DevelopSettings
    public var number: Int
    public init(id: String, url: URL, settings: DevelopSettings, number: Int) { self.id = id; self.url = url; self.settings = settings; self.number = number }
}

public enum ContactSheet {
    public static let rowLength = 6 * (36.0 + FilmFrame.gap)     // six frames, like a cut strip
    public static let rowHeight = FilmFrame.filmHeight
    public static let rowGap = 4.0, margin = 9.0, header = 15.0

    /// Where each frame lies, in millimetres from the sheet's top left.
    public static func layout(_ widths: [Double]) -> (frames: [CGRect], size: CGSize) {
        var out: [CGRect] = [], x = 0.0, row = 0, longest = 0.0
        for w in widths {
            if x > 0, x + w > rowLength + 0.5 { row += 1; x = 0 }
            out.append(CGRect(x: margin + x, y: margin + header + Double(row) * (rowHeight + rowGap), width: w, height: rowHeight))
            x += w; longest = max(longest, x)
        }
        let width = max(120, longest) + 2 * margin
        return (out, CGSize(width: width, height: 2 * margin + header + Double(row + 1) * (rowHeight + rowGap) - rowGap))
    }

    public static func aspect(of url: URL, _ s: DevelopSettings) -> Double? {
        guard let l = try? PhotoLoader(url: url) else { return nil }
        var w = Double(l.nativeSize.width), h = Double(l.nativeSize.height)
        if s.quarterTurns % 2 != 0 { swap(&w, &h) }
        if let r = s.aspect.ratio {
            return w >= h ? r : 1 / r
        }
        return w / h
    }

    /// One frame on its piece of the strip, `height` pixels tall including perforations.
    public static func render(_ f: SheetFrame, offset: Double, height: Int, engine: FilmEngine, loader: PhotoLoader) throws -> CGImage {
        var s = f.settings
        s.frameNumber = f.number; s.scanSize = 0; s.border = .edge; s.sharpen = 0.1
        let photo = Double(height) * FilmFrame.frameHeight / FilmFrame.filmHeight
        let a = aspect(of: f.url, s) ?? 1.5
        try engine.load(loader.scene(s, maxLong: Int((a >= 1 ? photo * a : photo).rounded()), strip: .init(offset: offset)))
        try engine.render(s, crystals: false)
        let gpu = try GPU.shared.get()
        guard let i = engine.image(), let cg = gpu.ci.createCGImage(i, from: i.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!) else { throw EngineError("Couldn't print frame \(f.number).") }
        return cg
    }

    /// The finished sheet: black paper, strips, title and grease pencil.
    public static func compose(_ frames: [(image: CGImage, rect: CGRect, mark: GreaseMark, seed: Int, label: String?)], size: CGSize, title: String, scale k: Double) -> CGImage? {
        let W = Int(size.width * k), H = Int(size.height * k)
        guard let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.setFillColor(gray: 0.045, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: W, height: H))
        c.interpolationQuality = .high
        func flip(_ r: CGRect) -> CGRect { CGRect(x: r.minX * k, y: Double(H) - r.maxY * k, width: r.width * k, height: r.height * k) }
        for f in frames { c.draw(f.image, in: flip(f.rect)) }
        let red = CGColor(red: 0.90, green: 0.13, blue: 0.09, alpha: 1)
        for f in frames where f.mark != .none {
            var r = flip(f.rect)
            r = r.insetBy(dx: r.width * 0.03, dy: r.height * 0.12)
            wax(c, f.mark.path(in: r, seed: f.seed), width: 1.25 * k, color: red)
        }
        let font = CTFontCreateWithName("BradleyHandITCTT-Bold" as CFString, 8.5 * k, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: title, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.92, alpha: 1)]))
        c.textPosition = CGPoint(x: (margin + 1) * k, y: Double(H) - (margin + 8) * k)
        CTLineDraw(line, c)
        return c.makeImage()
    }

    /// Wax sits on the high spots of the paper, so the stroke is broken up a little.
    private static func wax(_ c: CGContext, _ p: CGPath, width: Double, color: CGColor) {
        c.saveGState()
        c.setLineCap(.round); c.setLineJoin(.round); c.setStrokeColor(color)
        c.beginTransparencyLayer(auxiliaryInfo: nil)
        c.setAlpha(0.93); c.setLineWidth(width); c.addPath(p); c.strokePath()
        c.setBlendMode(.clear)
        var s: UInt64 = 99
        func rnd() -> CGFloat { s = s &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(s >> 40) / CGFloat(1 << 24) }
        let b = p.boundingBox.insetBy(dx: -width, dy: -width), outline = p.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 2)
        c.addPath(outline); c.clip()
        for _ in 0..<Int(b.width * b.height / (width * width) * 0.9) {
            let d = width * (0.05 + 0.13 * rnd())
            c.fillEllipse(in: CGRect(x: b.minX + rnd() * b.width, y: b.minY + rnd() * b.height, width: d * 1.7, height: d))
        }
        c.endTransparencyLayer(); c.restoreGState()
    }

    public static func write(_ image: CGImage, to url: URL, options: ExportOptions) throws {
        guard let d = CGImageDestinationCreateWithURL(url as CFURL, options.format.type.identifier as CFString, 1, nil) else { throw EngineError("Couldn't write \(url.lastPathComponent).") }
        CGImageDestinationAddImage(d, image, [kCGImageDestinationLossyCompressionQuality: options.quality] as CFDictionary)
        guard CGImageDestinationFinalize(d) else { throw EngineError("Couldn't write \(url.lastPathComponent).") }
    }
}
