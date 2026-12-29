import CoreImage
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

private extension CIRenderDestination {
    func linear() -> CIRenderDestination { colorSpace = GPU.linearP3; return self }
}

/// Reads RAW (including iPhone Bayer DNG and ProRAW) and ordinary image files into linear light.
/// A RAW comes without Apple's tone curve, sharpening or local contrast, unless the settings ask
/// for macOS RAW: then Apple finishes it first, and from there on it is treated like any finished picture.
public final class PhotoLoader {
    public let url: URL
    public let isRaw: Bool
    private let raw: CIRAWFilter?
    private let bitmap: CIImage?
    public let asShotTemperature: Double
    public let asShotTint: Double
    public let nativeSize: CGSize
    private static let bitmapGamma = 0.72
    /// Brings mid grey back to where the gamma above found it.
    private static let bitmapStops = (1 - bitmapGamma) * log2(0.18)
    private var meterCache: [String: Double] = [:]

    public static func isRawFile(_ url: URL) -> Bool {
        if let t = UTType(filenameExtension: url.pathExtension), t.conforms(to: .rawImage) { return true }
        return ["dng", "arw", "cr2", "cr3", "nef", "raf", "orf", "rw2", "pef", "srw"].contains(url.pathExtension.lowercased())
    }
    public static func isSupported(_ url: URL) -> Bool {
        if isRawFile(url) { return true }
        guard let t = UTType(filenameExtension: url.pathExtension) else { return false }
        return [.jpeg, .heic, .heif, .png, .tiff].contains { t.conforms(to: $0) }
    }

    public init(url: URL) throws {
        self.url = url
        guard FileManager.default.isReadableFile(atPath: url.path) else { throw EngineError("Can't read \(url.lastPathComponent).") }
        if PhotoLoader.isRawFile(url) {
            guard let f = CIRAWFilter(imageURL: url), let out = f.outputImage, !out.extent.isEmpty else {
                throw EngineError("macOS can't decode \(url.lastPathComponent).")
            }
            f.boostAmount = 0
            f.boostShadowAmount = 0
            f.sharpnessAmount = 0
            f.contrastAmount = 0
            f.detailAmount = 0
            if f.isLocalToneMapSupported { f.localToneMapAmount = 0 }
            f.isGamutMappingEnabled = false
            f.extendedDynamicRangeAmount = 0
            raw = f; bitmap = nil; isRaw = true
            asShotTemperature = Double(f.neutralTemperature); asShotTint = Double(f.neutralTint)
            nativeSize = f.outputImage?.extent.size ?? out.extent.size
        } else {
            guard let i = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]), !i.extent.isEmpty else {
                throw EngineError("Can't open \(url.lastPathComponent).")
            }
            raw = nil; bitmap = i; isRaw = false
            asShotTemperature = 6500; asShotTint = 0
            nativeSize = i.extent.size
        }
    }

    /// What the film sees, ready for `FilmEngine.load`.
    public struct Scene {
        public var image: CIImage
        public var meter: Double
        /// Film size of one pixel, when the image covers more or less than the format's frame.
        public var microns: Double?
        public var hasHoles = false
    }

    private var second: PhotoLoader?
    private var decoded: (key: String, image: CIImage)?
    /// The RAW as macOS finishes it, no longer than `limit`. Beside `decoded`, so switching modes is quick.
    private var finished: (limit: Int?, image: CGImage)?

    /// The whole scene: first photo, optional second exposure, and the film around them.
    /// `maxLong` caps the photo's size (for thumbnails). `strip` places it on a contact strip.
    public func scene(_ s: DevelopSettings, maxLong: Int? = nil, strip: FilmFrame.Strip? = nil) throws -> Scene {
        try PhotoLoader.fitted(maxLong, { try whole(s, maxLong: $0, strip: strip) }, size: { $0.image.extent.size })
    }

    /// Film around a photo can push it past the largest picture the GPU takes, so shrink the photo to suit.
    private static func fitted<T>(_ maxLong: Int?, _ make: (Int?) throws -> T, size: (T) -> CGSize) throws -> T {
        let first = try make(maxLong), s = size(first), long = max(s.width, s.height)
        guard long > Double(GPU.maxSide) else { return first }
        return try make(Int(min(Double(maxLong ?? 16000), 16000) * Double(GPU.maxSide - 64) / long))
    }

    /// Lets go of full-size pictures kept for speed. They come back when needed.
    public func forget() { decoded = nil; finished = nil; second = nil }

    private func whole(_ s: DevelopSettings, maxLong: Int?, strip: FilmFrame.Strip?) throws -> Scene {
        let keep = s.second != nil || strip != nil || s.softLens
        var (image, meter) = try single(s, maxLong: maxLong, keep: keep)
        if let x = s.second {
            let url = URL(fileURLWithPath: x.path)
            if second?.url != url { second = try PhotoLoader(url: url) }
            var plain = DevelopSettings(); plain.autoMeter = s.autoMeter; plain.rawMode = s.rawMode
            let size = image.extent.size
            let (b, meterB) = try second!.single(plain, maxLong: Int(max(size.width, size.height)), keep: true)
            image = PhotoLoader.combine(image, b, x, gain: exp2(meterB - meter))
            meter -= (x.halve ? 1 : 0) + max(0, x.balance) * 0.5
        }
        image = SoftLens.apply(image, strength: s.lensSoftness)
        guard s.border != .none || strip != nil else { return Scene(image: image, meter: meter) }
        let number = s.frameNumber ?? FilmFrame.number(for: url)
        let f = FilmFrame.build(image, settings: s, number: number, strip: strip, light: exp2(-meter))
        return Scene(image: f.image, meter: meter, microns: f.microns, hasHoles: true)
    }

    /// Smallest `SecondExposure.scale` that leaves no edge of the second photo inside the frame.
    public static func coveringScale(frame a: Double, second b: Double, _ x: SecondExposure) -> Double {
        let fw = a, fh = 1.0, base = max(fw / b, fh), r = x.rotation * .pi / 180, c = abs(cos(r)), s = abs(sin(r))
        // The frame's half size, plus how far the photo is moved, seen along the photo's own axes.
        let dx = x.x * fw, dy = -x.y * fh, t = -r
        let ox = abs(dx * cos(t) + dy * sin(t)), oy = abs(-dx * sin(t) + dy * cos(t))
        return max((fw * c + fh * s + 2 * ox) / b, fw * s + fh * c + 2 * oy) / base
    }

    /// Both photos' light lands on the same film, so it simply adds.
    private static func combine(_ a: CIImage, _ b: CIImage, _ x: SecondExposure, gain: Double) -> CIImage {
        let f = a.extent, e = b.extent
        let k = max(f.width / e.width, f.height / e.height) * max(0.05, x.scale)
        var t = CGAffineTransform(translationX: -e.midX, y: -e.midY)
        t = t.concatenating(CGAffineTransform(scaleX: x.flip ? -k : k, y: k))
        t = t.concatenating(CGAffineTransform(rotationAngle: -x.rotation * .pi / 180))
        t = t.concatenating(CGAffineTransform(translationX: f.midX + x.x * f.width, y: f.midY - x.y * f.height))
        func scaled(_ i: CIImage, _ g: Double) -> CIImage {
            i.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: g, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: g, w: 0)])
        }
        let first = scaled(a, exp2(max(0, x.balance) * 0.5 - max(0, x.balance)))
        let other = scaled(b, gain * exp2(max(0, x.balance) * 0.5 + min(0, x.balance))).transformed(by: t)
            .composited(over: CIImage(color: .black).cropped(to: f)).cropped(to: f)
        return other.addingLight(to: first).cropped(to: f)
    }

    /// Keep a decoded photo on the GPU so moving things around doesn't decode it again.
    private func cached(_ image: CIImage, key: String, keep: Bool) throws -> CIImage {
        if let d = decoded, d.key == key { return d.image }
        let out = try PhotoLoader.decode(image)
        decoded = keep ? (key, out) : nil
        return out
    }

    /// What macOS makes of the RAW with its own settings: the same pixels as a 16-bit Display P3 TIFF of it.
    /// Always worked out at full size, because Apple's sharpening and local contrast change with the size,
    /// and a preview should have the export's tones.
    private func finish(maxLong: Int?) throws -> CIImage {
        let long = Int(max(nativeSize.width, nativeSize.height)), limit = maxLong.flatMap { $0 * 2 < long ? $0 * 2 : nil }
        if let f = finished, f.limit == limit { return CIImage(cgImage: f.image) }
        finished = nil
        let ci = try GPU.shared.get().ci, failure = EngineError("macOS couldn't develop \(url.lastPathComponent).")
        func fixed(_ i: CIImage) throws -> CGImage {
            guard let c = ci.createCGImage(i, from: i.extent.integral, format: .RGBA16, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!) else { throw failure }
            return c
        }
        // The pool lets go of the full-size picture at once when only a small one is kept.
        let image = try autoreleasepool {
            guard let out = CIRAWFilter(imageURL: url)?.outputImage else { throw failure }
            let whole = try fixed(out)
            guard let limit else { return whole }
            let full = CIImage(cgImage: whole), e = full.extent, k = Double(limit) / Double(max(whole.width, whole.height))
            return try fixed(full.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: k, kCIInputAspectRatioKey: 1])
                .cropped(to: CGRect(x: 0, y: 0, width: (e.width * k).rounded(.down), height: (e.height * k).rounded(.down))))
        }
        finished = (limit, image)
        return CIImage(cgImage: image)
    }

    private static func decode(_ photo: CIImage) throws -> CIImage {
        var image = photo
        let long = max(image.extent.width, image.extent.height)
        if long > Double(GPU.maxSide) {
            let k = 16000 / long, e = photo.extent
            image = photo.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY)).clampedToExtent()
                .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: k, kCIInputAspectRatioKey: 1])
                .cropped(to: CGRect(x: 0, y: 0, width: floor(e.width * k), height: floor(e.height * k)))
        }
        let gpu = try GPU.shared.get(), e = image.extent.integral
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: Int(e.width), height: Int(e.height), mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite, .renderTarget]; d.storageMode = .private
        guard let t = gpu.device.makeTexture(descriptor: d) else { return image }
        let task = try gpu.ci.startTask(toRender: image, from: e, to: CIRenderDestination(mtlTexture: t, commandBuffer: nil).linear(), at: .zero)
        _ = try task.waitUntilCompleted()
        guard let out = CIImage(mtlTexture: t, options: [.colorSpace: GPU.linearP3]) else { return image }
        return out
    }

    /// One photo cropped, turned and scaled, plus the meter reading in stops.
    private func single(_ s: DevelopSettings, maxLong: Int?, keep: Bool) throws -> (image: CIImage, meter: Double) {
        var image: CIImage
        let linear = raw != nil && s.rawMode == .linear
        if linear, let raw {
            let long = max(nativeSize.width, nativeSize.height)
            raw.scaleFactor = 1
            if let maxLong, Double(maxLong) * 2 < long { raw.scaleFactor = Float(Double(maxLong) * 2 / long) }
            switch s.whiteBalance {
            case .asShot: raw.neutralTemperature = Float(asShotTemperature); raw.neutralTint = Float(asShotTint)
            case .film: raw.neutralTemperature = Float(s.stock.balance); raw.neutralTint = 0
            case .custom: raw.neutralTemperature = Float(s.temperature); raw.neutralTint = Float(s.tint)
            }
            guard let out = raw.outputImage else { throw EngineError("macOS couldn't develop \(url.lastPathComponent).") }
            image = out
        } else {
            // A finished picture already has a camera's contrast; take most of it back out
            // so the film doesn't add its own on top.
            image = try (bitmap ?? finish(maxLong: maxLong)).applyingFilter("CIColorClamp").applyingFilter("CIGammaAdjust", parameters: ["inputPower": PhotoLoader.bitmapGamma])
            let kelvin: Double? = s.whiteBalance == .custom ? s.temperature : (s.whiteBalance == .film ? s.stock.balance : nil)
            if let kelvin {
                image = image.applyingFilter("CITemperatureAndTint", parameters: [
                    "inputNeutral": CIVector(x: kelvin, y: s.whiteBalance == .custom ? s.tint : 0),
                    "inputTargetNeutral": CIVector(x: 6500, y: 0)])
            }
        }
        // RAW is always decoded 1:1 before anything else touches it. Letting Core Image fold
        // scaling into the decode misplaces whole tiles of large (48 MP) files.
        if linear || (keep && raw == nil) {
            let balance = s.whiteBalance == .custom ? "\(s.temperature)/\(s.tint)" : (s.whiteBalance == .film ? "\(s.stock.balance)" : "")
            image = try cached(image, key: "\(s.whiteBalance)\(balance)\(raw?.scaleFactor ?? 1)", keep: keep || image.extent.width * image.extent.height < 3e7)
        }
        image = PhotoLoader.framed(image, s, maxLong: maxLong)
        return (image, s.autoMeter ? try meter(image, linear: linear, key: "\(linear)\(s.whiteBalance)\(s.whiteBalance == .custom ? "\(s.temperature)/\(s.tint)" : s.stock.balance.description)\(s.aspect)\(((s.quarterTurns % 4) + 4) % 4)") : (linear ? 0 : PhotoLoader.bitmapStops))
    }

    /// Turned, cropped and scaled, with its corner at zero.
    private static func framed(_ photo: CIImage, _ s: DevelopSettings, maxLong: Int?) -> CIImage {
        var image = photo
        let turns = ((s.quarterTurns % 4) + 4) % 4
        if turns > 0 { image = image.transformed(by: CGAffineTransform(rotationAngle: -.pi / 2 * CGFloat(turns))) }
        var r = image.extent
        image = image.transformed(by: CGAffineTransform(translationX: -r.minX, y: -r.minY))
        r = image.extent

        if let ratio = s.aspect.ratio {
            let long = max(r.width, r.height), short = min(r.width, r.height)
            var l = long, sh = long / ratio
            if sh > short { sh = short; l = short * ratio }
            let size = r.width >= r.height ? CGSize(width: l, height: sh) : CGSize(width: sh, height: l)
            r = CGRect(x: (r.width - size.width) / 2, y: (r.height - size.height) / 2, width: size.width, height: size.height)
        }
        r = r.integral.intersection(image.extent)
        image = image.cropped(to: r).transformed(by: CGAffineTransform(translationX: -r.minX, y: -r.minY))

        var target = s.scanSize > 0 ? Double(s.scanSize) : Double(max(r.width, r.height))
        if let maxLong { target = min(target, Double(maxLong)) }
        target = min(target, 16000)
        let scale = target / Double(max(r.width, r.height))
        if abs(scale - 1) > 0.001 {
            image = image.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1])
        }
        let w = max(16, floor(r.width * scale)), h = max(16, floor(r.height * scale))
        image = image.cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        return image
    }

    /// The photo as the Mac normally shows it, before any film, placed exactly like `scene`.
    /// Soft lens, second exposure and white balance are part of the look, so they are left out.
    public func before(_ s: DevelopSettings, maxLong: Int? = nil) throws -> CIImage {
        try PhotoLoader.fitted(maxLong, { try wholeBefore(s, maxLong: $0) }, size: { $0.extent.size })
    }
    private func wholeBefore(_ s: DevelopSettings, maxLong: Int?) throws -> CIImage {
        var image: CIImage
        if isRaw {
            guard let f = CIRAWFilter(imageURL: url) else { throw EngineError("macOS can't decode \(url.lastPathComponent).") }
            let long = max(nativeSize.width, nativeSize.height)
            if let maxLong, Double(maxLong) * 2 < long { f.scaleFactor = Float(Double(maxLong) * 2 / long) }
            guard let out = f.outputImage else { throw EngineError("macOS couldn't develop \(url.lastPathComponent).") }
            image = try PhotoLoader.decode(out)          // 1:1 first, as in `single`
        } else { image = bitmap! }
        image = PhotoLoader.framed(image.applyingFilter("CIColorClamp"), s, maxLong: maxLong)
        guard s.border != .none else { return image }
        return FilmFrame.build(image, settings: s, number: s.frameNumber ?? FilmFrame.number(for: url), strip: nil, light: 0.4).image
    }

    /// Centre-weighted log-average meter, pulled part-way towards mid grey so
    /// night stays dark and snow stays bright.
    private func meter(_ image: CIImage, linear: Bool, key: String) throws -> Double {
        if let m = meterCache[key] { return m }
        let gpu = try GPU.shared.get()
        let n = 48
        let e = image.extent
        // Shrink by averaging, not by sampling points.
        let k = Double(n) / Double(max(e.width, e.height))
        let small = image.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: k, kCIInputAspectRatioKey: 1])
        let w = max(1, Int(e.width * k)), h = max(1, Int(e.height * k))
        var px = [Float](repeating: 0, count: w * h * 4)
        gpu.ci.render(small, toBitmap: &px, rowBytes: w * 16, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBAf, colorSpace: GPU.linearP3)
        var sum = 0.0, weight = 0.0
        for y in 0..<h { for x in 0..<w {
            let i = (y * w + x) * 4
            let l = 0.23 * Double(px[i]) + 0.69 * Double(px[i + 1]) + 0.08 * Double(px[i + 2])
            let dx = (Double(x) + 0.5) / Double(w) - 0.5, dy = (Double(y) + 0.5) / Double(h) - 0.5
            let wt = exp(-(dx * dx + dy * dy) * 4)
            sum += wt * log2(min(max(l, 0.0005), 1)); weight += wt
        } }
        let average = sum / weight
        // The camera already exposed a finished picture, so only nudge those.
        let m = linear ? min(4, max(-2, 0.75 * (log2(0.16) - average)))
            : PhotoLoader.bitmapStops + min(0.7, max(-0.7, 0.3 * (log2(0.16) - PhotoLoader.bitmapStops - average)))
        meterCache[key] = m
        return m
    }

    public static func thumbnail(_ url: URL, size: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: size] as CFDictionary)
    }
}

public extension GPU {
    /// The largest width or height Metal allows on Apple silicon. Asking for more ends the program.
    static let maxSide = 16384

    /// An image as a texture for the screen: top row first, linear Display P3, with smaller copies.
    func texture(_ image: CIImage) throws -> MTLTexture {
        let e = image.extent.integral
        guard max(e.width, e.height) <= Double(GPU.maxSide) else { throw EngineError("This photo is too large to show.") }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: Int(e.width), height: Int(e.height), mipmapped: true)
        d.usage = [.shaderRead, .shaderWrite, .renderTarget]; d.storageMode = .private
        guard let t = device.makeTexture(descriptor: d), let cb = queue.makeCommandBuffer() else { throw EngineError("Not enough GPU memory to show the original.") }
        let flipped = image.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY).concatenating(CGAffineTransform(scaleX: 1, y: -1)).concatenating(CGAffineTransform(translationX: 0, y: e.height)))
        _ = try ci.startTask(toRender: flipped, to: CIRenderDestination(mtlTexture: t, commandBuffer: nil).linear()).waitUntilCompleted()
        let b = cb.makeBlitCommandEncoder()!; b.generateMipmaps(for: t); b.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        return t
    }
}
