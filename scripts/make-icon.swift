// Draws the app icon: tabular crystals in three dye layers. Usage: swift make-icon.swift OUT.iconset
import AppKit
let out = CommandLine.arguments[1]
try! FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
struct RNG { var s: UInt64; mutating func next() -> CGFloat { s = s &* 6364136223846793005 &+ 1442695040888963407; return CGFloat((s >> 33) & 0xffffff) / CGFloat(0xffffff) } }
func draw(_ px: Int) -> Data {
    let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
    let c = NSGraphicsContext.current!.cgContext
    c.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    c.addPath(CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 185, cornerHeight: 185, transform: nil)); c.clip()
    c.setFillColor(CGColor(red: 0.96, green: 0.92, blue: 0.84, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024))
    c.setBlendMode(.multiply)
    var g = RNG(s: 11)
    for col in [CGColor(red: 1, green: 0.80, blue: 0.10, alpha: 1), CGColor(red: 0.93, green: 0.22, blue: 0.48, alpha: 1), CGColor(red: 0.05, green: 0.58, blue: 0.80, alpha: 1)] {
        for _ in 0..<11 {
            let x = 120 + g.next() * 784, y = 120 + g.next() * 784, rad = 60 + g.next() * 105, a = g.next() * 2
            let p = CGMutablePath()
            for k in 0..<6 {
                let t = a + CGFloat(k) * .pi / 3, q = rad * (k % 2 == 0 ? 1 : 0.86)
                let pt = CGPoint(x: x + cos(t) * q, y: y + sin(t) * q)
                k == 0 ? p.move(to: pt) : p.addLine(to: pt)
            }
            p.closeSubpath(); c.addPath(p); c.setFillColor(col); c.fillPath()
        }
    }
    return r.representation(using: .png, properties: [:])!
}
for (n, s) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! draw(s).write(to: URL(fileURLWithPath: "\(out)/icon_\(n).png"))
}
