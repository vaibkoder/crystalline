import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum ExportFormat: String, CaseIterable, Codable, Sendable {
    case jpeg, heic, png, tiff
    public var title: String { ["jpeg": "JPEG", "heic": "HEIC", "png": "PNG (16-bit)", "tiff": "TIFF (16-bit)"][rawValue]! }
    public var fileExtension: String { self == .jpeg ? "jpg" : (self == .tiff ? "tif" : rawValue) }
    public var type: UTType { [.jpeg: .jpeg, .heic: .heic, .png: .png, .tiff: .tiff][self]! }
}

public struct ExportOptions: Codable, Equatable, Sendable {
    public var format: ExportFormat = .jpeg
    public var quality: Double = 0.92
    public var displayP3 = true
    public var keepMetadata = true
    public var keepLocation = false
    public init() {}
}

public enum Exporter {
    /// Develop a photo from scratch and write it to disk.
    public static func export(_ source: URL, settings: DevelopSettings, to dest: URL, options: ExportOptions,
                              progress: (Double) -> Bool = { _ in true }) throws {
        try check(dest, source: source)
        let gpu = try GPU.shared.get()
        let engine = FilmEngine(gpu: gpu)
        try engine.load(PhotoLoader(url: source).scene(settings))
        try engine.render(settings, progress: progress)
        try save(engine, source: source, to: dest, options: options, settings: settings)
    }

    /// Refuses a destination that can't work, or that would destroy the photo.
    public static func check(_ dest: URL, source: URL?) throws {
        if let source, dest.isSameFile(as: source) { throw EngineError("That would replace the original photo, \(dest.lastPathComponent). Choose another name.") }
        let folder = dest.deletingLastPathComponent().path
        guard FileManager.default.fileExists(atPath: folder) else { throw EngineError("The folder \(folder) doesn't exist.") }
    }

    /// Write an already developed frame.
    public static func save(_ engine: FilmEngine, source: URL?, to dest: URL, options: ExportOptions, settings: DevelopSettings) throws {
        try write(engine, source: source, to: dest, options: options, software: "Crystalline – \(settings.stock.name)")
    }

    static func write(_ engine: FilmEngine, source: URL?, to dest: URL, options: ExportOptions, software: String) throws {
        try check(dest, source: source)
        let gpu = try GPU.shared.get()
        let space = CGColorSpace(name: options.displayP3 ? CGColorSpace.displayP3 : CGColorSpace.sRGB)!
        let deep = options.format == .png || options.format == .tiff
        guard let image = engine.image(),
              let cg = gpu.ci.createCGImage(image, from: image.extent, format: deep ? .RGBA16 : .RGBA8, colorSpace: space),
              let out = CGImageDestinationCreateWithURL(dest as CFURL, options.format.type.identifier as CFString, 1, nil)
        else { throw EngineError("Couldn't write \(dest.lastPathComponent).") }
        var props: [CFString: Any] = [:]
        if options.keepMetadata, let source, let src = CGImageSourceCreateWithURL(source as CFURL, nil),
           let meta = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            if var exif = meta[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                // These describe the original file, not the print.
                for k in [kCGImagePropertyExifPixelXDimension, kCGImagePropertyExifPixelYDimension, kCGImagePropertyExifColorSpace, kCGImagePropertyExifMakerNote,
                          // And these identify a person or one particular camera.
                          kCGImagePropertyExifCameraOwnerName, kCGImagePropertyExifBodySerialNumber, kCGImagePropertyExifLensSerialNumber, kCGImagePropertyExifImageUniqueID, kCGImagePropertyExifUserComment] { exif[k] = nil }
                props[kCGImagePropertyExifDictionary] = exif
            }
            if options.keepLocation, let gps = meta[kCGImagePropertyGPSDictionary] { props[kCGImagePropertyGPSDictionary] = gps }
            var tiff: [CFString: Any] = [:]
            if let t = meta[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                for k in [kCGImagePropertyTIFFMake, kCGImagePropertyTIFFModel, kCGImagePropertyTIFFDateTime] { tiff[k] = t[k] }
            }
            tiff[kCGImagePropertyTIFFSoftware] = software
            props[kCGImagePropertyTIFFDictionary] = tiff
        }
        props[kCGImagePropertyOrientation] = 1
        props[kCGImageDestinationLossyCompressionQuality] = options.quality
        CGImageDestinationAddImage(out, cg, props as CFDictionary)
        guard CGImageDestinationFinalize(out) else { throw EngineError("Couldn't write \(dest.lastPathComponent).") }
    }
}
