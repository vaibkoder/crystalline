import CoreImage

/// A diffusion filter in front of the lens. It scatters light before the light reaches the film,
/// so the glow is exposed, gets grain and halation, and is the same on every film.
///
/// Three things happen, all in linear light:
/// - fine detail loses a little bite,
/// - bright things bloom close by,
/// - a small part of all the light spreads across the frame and lifts the shadows.
///
/// Light is only moved around, so the exposure stays put. Sizes follow the frame, so a
/// thumbnail and a 48 MP export look alike.
enum SoftLens {
    /// Strength 1 is a normal filter, 2 a heavy one.
    static func apply(_ image: CIImage, strength: Double) -> CIImage {
        let k = min(2, max(0, strength.isFinite ? strength : 0)), e = image.extent, long = max(e.width, e.height)
        guard k > 0, long >= 16 else { return image }

        // Both glows are broad, so they are worked out small.
        let shrink = min(1, 640 / long), size = long * shrink
        let small = image.clampedToExtent()
            .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: shrink, kCIInputAspectRatioKey: 1])
            // The minimum alpha is 0: with 1, everything outside the frame would turn black and leak in.
            .applyingFilter("CIColorClamp", parameters: ["inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0), "inputMaxComponents": CIVector(x: 8, y: 8, z: 8, w: 1)])
            .cropped(to: CGRect(x: e.minX * shrink, y: e.minY * shrink, width: (e.width * shrink).rounded(.up), height: (e.height * shrink).rounded(.up)))
        func glow(_ sigma: Double) -> CIImage {
            small.clampedToExtent().applyingGaussianBlur(sigma: sigma * size)
                .transformed(by: CGAffineTransform(scaleX: 1 / shrink, y: 1 / shrink)).cropped(to: e)
        }
        let near = 0.16 * k, wide = 0.30 * k, total = 1 + near + wide
        let sharp = image.clampedToExtent().applyingGaussianBlur(sigma: 0.0005 * long * k).cropped(to: e)
        return glow(0.11).dimmed(wide / total)
            .addingLight(to: glow(0.012).dimmed(near / total).addingLight(to: sharp.dimmed(1 / total)))
            .cropped(to: e)
    }
}

private extension CIImage {
    func dimmed(_ g: Double) -> CIImage {
        applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: g, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: g, w: 0)])
    }
}
