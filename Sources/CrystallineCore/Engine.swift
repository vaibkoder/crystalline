import CoreImage
import Foundation
import Metal
import simd

public struct EngineError: LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
    public init(_ m: String) { message = m }
}

/// Compiled shaders and the GPU, shared by every engine in the process.
public final class GPU: @unchecked Sendable {
    public static let shared: Result<GPU, Error> = Result { try GPU() }

    public let device: MTLDevice
    public let queue: MTLCommandQueue
    public let library: MTLLibrary
    public let ci: CIContext
    public static let linearP3 = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
    private var pipelines: [String: MTLComputePipelineState] = [:]

    private init() throws {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue() else { throw EngineError("This Mac has no Metal GPU.") }
        device = d; queue = q
        library = try d.makeLibrary(source: kernelSource, options: nil)
        ci = CIContext(mtlCommandQueue: q, options: [.workingColorSpace: GPU.linearP3, .workingFormat: CIFormat.RGBAh.rawValue, .cacheIntermediates: false])
        for n in ["expose", "blur", "shrink", "bounce", "addBounce", "silverMap", "inhibit", "crystals", "readScanner", "makePrint"] {
            pipelines[n] = try d.makeComputePipelineState(function: library.makeFunction(name: n)!)
        }
        if pipelines["crystals"]!.maxTotalThreadsPerThreadgroup < 1024 { throw EngineError("This GPU is too small for the crystal engine.") }
    }
    func pipeline(_ n: String) -> MTLComputePipelineState { pipelines[n]! }
}

public struct FrameSize: Equatable, Sendable {
    public var width: Int, height: Int
    public init(width: Int, height: Int) { self.width = width; self.height = height }
}

public struct Block: Equatable, Sendable { public var x, y, w, h: Int }

private struct ExposeP { var r0, r1, r2, filter, misc: SIMD4<Float> }
private struct BlurP { var sigma: Float; var radius: Int32; var dir: SIMD2<Int32> }
private struct ChemP { var c0, c1, c2, range, dmax, d0, d1, d2: SIMD4<Float> }
private struct CrystalP {
    var lambda, latitude, dye, d0, d1, d2, geom, size: SIMD4<Float>
    var block, tile: SIMD4<Int32>
    var seed: SIMD4<UInt32>
}
private struct PrintP { var ref, gain, offset, gamma, paper, grain, flags: SIMD4<Float> }

private func f4(_ v: SIMD3<Double>, _ w: Double = 0) -> SIMD4<Float> { SIMD4(Float(v.x), Float(v.y), Float(v.z), Float(w)) }

/// One frame of film going through the darkroom. Not thread safe: use it from one queue.
public final class FilmEngine {
    let gpu: GPU
    public private(set) var size = FrameSize(width: 0, height: 0)
    public private(set) var scene: MTLTexture?
    public private(set) var print: MTLTexture?
    /// Gain that shows the untouched scene at the metered exposure.
    public var sceneGain: Double { exp2(meterStops + settings.exposure) }
    private var latent: MTLTexture?, scratch: MTLTexture?, scratch2: MTLTexture?, negative: MTLTexture?
    private var light: MTLBuffer?
    private var emulsion: Emulsion?
    private var lut: MTLBuffer?
    private var chem: ChemP?
    private var settings = DevelopSettings()
    private var meterStops = 0.0
    private var microns: Double?
    private var hasHoles = false

    public init(gpu: GPU) { self.gpu = gpu }

    private func texture(_ w: Int, _ h: Int, mips: Bool = false) throws -> MTLTexture {
        guard max(w, h) <= GPU.maxSide else { throw EngineError("A \(w)×\(h) frame is too large. Try a smaller scan size.") }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: mips)
        d.usage = [.shaderRead, .shaderWrite, .renderTarget]; d.storageMode = .private
        guard let t = gpu.device.makeTexture(descriptor: d) else { throw EngineError("Not enough GPU memory for a \(w)×\(h) frame. Try a smaller scan size.") }
        return t
    }

    private func run(_ body: (MTLCommandBuffer) -> Void) throws {
        guard let cb = gpu.queue.makeCommandBuffer() else { throw EngineError("The GPU is unavailable.") }
        body(cb); cb.commit(); cb.waitUntilCompleted()
        if let e = cb.error { throw EngineError("GPU error: \(e.localizedDescription)") }
    }

    private func pass(_ cb: MTLCommandBuffer, _ name: String, _ tex: [MTLTexture], _ w: Int, _ h: Int, _ set: (MTLComputeCommandEncoder) -> Void) {
        let e = cb.makeComputeCommandEncoder()!
        e.setComputePipelineState(gpu.pipeline(name))
        for (i, t) in tex.enumerated() { e.setTexture(t, index: i) }
        set(e)
        e.dispatchThreads(MTLSize(width: w, height: h, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        e.endEncoding()
    }

    // MARK: Stages

    public func load(_ s: PhotoLoader.Scene) throws {
        try load(s.image, meterStops: s.meter, microns: s.microns, hasHoles: s.hasHoles)
    }

    /// `image` is linear, scene-referred and has its origin at zero.
    /// `microns` is the size of one pixel on the film, if the image isn't exactly one frame.
    public func load(_ image: CIImage, meterStops: Double, microns: Double? = nil, hasHoles: Bool = false) throws {
        self.microns = microns; self.hasHoles = hasHoles
        let w = Int(image.extent.width), h = Int(image.extent.height)
        guard w >= 16, h >= 16 else { throw EngineError("The image is too small.") }
        self.meterStops = meterStops
        if size != FrameSize(width: w, height: h) || scene == nil {
            size = FrameSize(width: w, height: h)
            // New textures, so a view still showing the old print keeps a valid one.
            scene = try texture(w, h, mips: true)
            latent = try texture(w, h); scratch = try texture(w, h); scratch2 = try texture(w, h)
            negative = try texture(w, h); print = try texture(w, h, mips: true)
        }
        let target = scene!
        let flipped = image.transformed(by: CGAffineTransform(scaleX: 1, y: -1).concatenating(CGAffineTransform(translationX: 0, y: CGFloat(h))))
        let dest = CIRenderDestination(mtlTexture: target, commandBuffer: nil)
        dest.colorSpace = GPU.linearP3
        dest.isFlipped = false
        let task = try gpu.ci.startTask(toRender: flipped, to: dest)
        _ = try task.waitUntilCompleted()
        try run { cb in let b = cb.makeBlitCommandEncoder()!; b.generateMipmaps(for: target); b.endEncoding() }
    }

    /// Lets tests develop a small piece of film instead of a whole frame.
    var longSideOverride: Double?
    var pixelMicrons: Double {
        if let microns { return microns }
        return (longSideOverride ?? settings.format.longSide) / Double(max(size.width, size.height))
    }
    var cellMicrons: Double { max(0.25, settings.stock.grain * settings.grainSize) }

    /// Expose the film and work out its chemistry. Leaves a grain-free proof in the negative.
    public func expose(_ s: DevelopSettings) throws {
        settings = s
        guard let scene, let latent, let scratch, let scratch2, let negative else { return }
        let w = size.width, h = size.height
        let em = Emulsion(s); emulsion = em
        var table = em.silver.map { f4($0) }
        table.append(table.last!)
        lut = gpu.device.makeBuffer(bytes: table, length: table.count * 16)
        var chem = ChemP(c0: f4(em.couplingRows[0]), c1: f4(em.couplingRows[1]), c2: f4(em.couplingRows[2]),
                         range: SIMD4(Float(Emulsion.xMin), Float(Emulsion.xMax), Float(em.midStops), Float(Emulsion.lutSize)),
                         dmax: f4(em.dmax, em.isSlide ? 1 : 0), d0: f4(em.proofDyeRows[0]), d1: f4(em.proofDyeRows[1]), d2: f4(em.proofDyeRows[2]))
        if em.layers == 1 { chem.c1 = chem.c0; chem.c2 = chem.c0 }
        self.chem = chem

        let stops = meterStops + s.exposure + em.refStops
        let filter = s.stock.layerFilter
        var ex = ExposeP(r0: f4(em.exposureRows[0]), r1: f4(em.exposureRows[1]), r2: f4(em.exposureRows[2]),
                         filter: f4(SIMD3(exp2(filter[0]), exp2(filter[1]), exp2(filter[2])), exp2(stops) / 0.18),
                         misc: SIMD4(Float(3 * s.lightBoost), Float(s.leak), Float(s.leakSeed % 100_000), 0))
        let px = pixelMicrons

        // Halation is broad, so it is worked out on a coarser grid.
        let haloPitch = max(px, 55 * s.halationSize)
        let hw = max(8, Int(Double(w) * px / haloPitch)), hh = max(8, Int(Double(h) * px / haloPitch))
        let radius = 20
        let kernel = Emulsion.halationKernel(radius: radius, pitch: haloPitch, baseThickness: 125 * s.halationSize)
        let small = try texture(hw, hh), smallOut = try texture(hw, hh)
        let hal = s.stock.halation.map { $0 * s.halation }

        func gaussian(_ cb: MTLCommandBuffer, _ src: MTLTexture, _ tmp: MTLTexture, _ dst: MTLTexture, microns: Double) -> Bool {
            let sigma = microns / px
            if sigma < 0.3 { return false }
            var p = BlurP(sigma: Float(sigma), radius: Int32(min(40, Int(ceil(sigma * 3)))), dir: SIMD2(1, 0))
            pass(cb, "blur", [src, tmp], w, h) { $0.setBytes(&p, length: MemoryLayout<BlurP>.stride, index: 0) }
            p.dir = SIMD2(0, 1)
            pass(cb, "blur", [tmp, dst], w, h) { $0.setBytes(&p, length: MemoryLayout<BlurP>.stride, index: 0) }
            return true
        }

        try run { cb in
            pass(cb, "expose", [scene, latent], w, h) { $0.setBytes(&ex, length: MemoryLayout<ExposeP>.stride, index: 0) }
            // Turbidity: light spreads a little inside the emulsion itself.
            _ = gaussian(cb, latent, scratch, latent, microns: 4.5)
            var exposed = latent, spare = scratch
            if hal.contains(where: { $0 > 0 }) {
                pass(cb, "shrink", [latent, small], hw, hh) { _ in }
                var r = Int32(radius)
                pass(cb, "bounce", [small, smallOut], hw, hh) {
                    $0.setBytes(&r, length: 4, index: 0)
                    $0.setBuffer(gpu.device.makeBuffer(bytes: kernel, length: kernel.count * 4), offset: 0, index: 1)
                }
                var amt = em.layers == 1 ? SIMD4<Float>(repeating: Float(hal[0])) : SIMD4(Float(hal[0]), Float(hal[1]), Float(hal[2]), 0)
                pass(cb, "addBounce", [latent, smallOut, scratch], w, h) { $0.setBytes(&amt, length: 16, index: 0) }
                exposed = scratch; spare = latent
            }
            pass(cb, "silverMap", [exposed, scratch2], w, h) {
                $0.setBytes(&chem, length: MemoryLayout<ChemP>.stride, index: 0); $0.setBuffer(lut, offset: 0, index: 1)
            }
            // `negative` is free until `inhibit` fills it, so it can hold the half-done blur.
            _ = gaussian(cb, scratch2, negative, scratch2, microns: 16)
            pass(cb, "inhibit", [exposed, scratch2, spare, negative], w, h) {
                $0.setBytes(&chem, length: MemoryLayout<ChemP>.stride, index: 0); $0.setBuffer(lut, offset: 0, index: 1)
            }
            if spare !== latent {
                let b = cb.makeBlitCommandEncoder()!; b.copy(from: spare, to: latent); b.endEncoding()
            }
        }
    }

    /// Blocks of the frame, nearest to `focus` (0...1) first.
    public func blocks(focus: SIMD2<Double>) -> [Block] {
        let side = max(64, min(512, Int(4200 * cellMicrons / pixelMicrons) / 16 * 16))
        var out: [Block] = []
        for y in stride(from: 0, to: size.height, by: side) {
            for x in stride(from: 0, to: size.width, by: side) {
                out.append(Block(x: x, y: y, w: min(side, size.width - x), h: min(side, size.height - y)))
            }
        }
        let fx = focus.x * Double(size.width), fy = focus.y * Double(size.height)
        func dist(_ b: Block) -> Double {
            let dx = Double(b.x) + Double(b.w) / 2 - fx, dy = Double(b.y) + Double(b.h) / 2 - fy
            return dx * dx + dy * dy
        }
        return out.sorted { dist($0) < dist($1) }
    }

    /// Simulate every crystal in one block and scan it into the negative.
    public func develop(_ block: Block) throws {
        guard let em = emulsion, let latent, let negative else { return }
        let s = settings, px = pixelMicrons, cell = cellMicrons
        let cloud = Emulsion.cloudRadius(s)
        let border = cloud > 1.5 ? 2 : 1, inner = 32 - 2 * border
        let half = 0.5 * max(px, cell), reach = half + cell
        func tile(_ um: Double) -> Int { Int(floor(um / cell / Double(inner))) }
        let tx0 = tile(Double(block.x) * px - reach), ty0 = tile(Double(block.y) * px - reach)
        let tx1 = tile(Double(block.x + block.w) * px + reach), ty1 = tile(Double(block.y + block.h) * px + reach)
        let lam = s.stock.population
        // Fixed-point scale that can't overflow however many cells one pixel covers.
        let unit = UInt32(min(262_144, 2e9 / pow(2 * half / cell + 2, 2)))
        var p = CrystalP(lambda: SIMD4(repeating: Float(lam)), latitude: f4(em.latitude), dye: f4(em.dyePerCrystal),
                         d0: f4(em.dyeRows[0]), d1: f4(em.dyeRows[1]), d2: f4(em.dyeRows[2]),
                         geom: SIMD4(Float(cell), Float(px), Float(half), Float(cloud)),
                         size: SIMD4(Float(em.sizeSigma), Float(em.sizeSpeed), Float(Emulsion.threshold * exp2(em.midStops)), em.isSlide ? 1 : 0),
                         block: SIMD4(Int32(block.x), Int32(block.y), Int32(block.w), Int32(block.h)),
                         tile: SIMD4(Int32(tx0), Int32(ty0), Int32(em.layers), Int32(border)), seed: SIMD4(s.seed, unit, 0, 0))
        let need = 512 * 512 * 16
        if light == nil {
            light = gpu.device.makeBuffer(length: need, options: .storageModePrivate)
            guard let light else { throw EngineError("Not enough GPU memory.") }
            try run { cb in let b = cb.makeBlitCommandEncoder()!; b.fill(buffer: light, range: 0..<need, value: 0); b.endEncoding() }
        }
        try run { cb in
            let e = cb.makeComputeCommandEncoder()!
            e.setComputePipelineState(gpu.pipeline("crystals"))
            e.setTexture(latent, index: 0); e.setBuffer(light, offset: 0, index: 0)
            e.setBytes(&p, length: MemoryLayout<CrystalP>.stride, index: 1)
            e.setThreadgroupMemoryLength(32 * 32 * 12, index: 0)
            e.dispatchThreadgroups(MTLSize(width: tx1 - tx0 + 1, height: ty1 - ty0 + 1, depth: 1),
                                   threadsPerThreadgroup: MTLSize(width: 32, height: 32, depth: 1))
            e.endEncoding()
            pass(cb, "readScanner", [negative], block.w, block.h) {
                $0.setBuffer(light, offset: 0, index: 0); $0.setBytes(&p.block, length: 16, index: 1)
            }
        }
    }

    /// Print the negative, or just one block of it.
    public func makePrint(_ s: DevelopSettings, block: Block? = nil, mips: Bool = true) throws {
        guard let em = emulsion, let latent, let negative, let print, let scene, var chem else { return }
        let paper = PrintPaper.find(s.paperID), st = s.stock
        var offset = SIMD3<Double>(), gamma = SIMD3<Double>()
        let user = SIMD3(s.red + 0.5 * s.warmth, s.green - 0.5 * s.printTint, s.blue - 0.5 * s.warmth)
        for i in 0..<3 {
            offset[i] = s.printExposure + st.tint[i] + paper.tint[i] + user[i]
            gamma[i] = st.channelGamma[i] * paper.channelGamma[i]
        }
        let slide = em.isSlide
        // Slides: scale each dye so clear film is pure white and mid grey is neutral.
        let gain = slide ? 0.7447 / 0.30103 / em.refDensity : em.gain
        let contrast = s.contrast * paper.contrast * (slide ? st.contrast / 1.5 : st.contrast)
        let fade = min(1, s.fade + (st.fade ?? 0))
        let black = max(1.1, paper.black * (1 - 0.6 * fade))
        var p = PrintP(ref: f4(em.refDensity), gain: f4(gain, slide ? -1 : 1), offset: f4(offset), gamma: f4(gamma, contrast),
                       paper: SIMD4(Float(paper.white + 0.08 * fade), Float(black), Float(s.saturation * paper.saturation * (st.saturation ?? 1)), Float(s.sharpen)),
                       grain: SIMD4(Float(s.grainAmount * st.grainStrength), Float(em.layers == 1 ? 1 : s.colorGrain), Float(s.highlights), Float(s.shadows)),
                       flags: SIMD4(0, slide ? 1 : 0, hasHoles ? 1 : 0, 0))
        let b = block ?? Block(x: 0, y: 0, w: size.width, h: size.height)
        var rect = SIMD4<Int32>(Int32(b.x), Int32(b.y), Int32(b.w), Int32(b.h))
        try run { cb in
            pass(cb, "makePrint", [negative, latent, print, scene], b.w, b.h) {
                $0.setBytes(&p, length: MemoryLayout<PrintP>.stride, index: 0)
                $0.setBytes(&chem, length: MemoryLayout<ChemP>.stride, index: 1)
                $0.setBuffer(lut, offset: 0, index: 2); $0.setBytes(&rect, length: 16, index: 3)
            }
            if mips { let e = cb.makeBlitCommandEncoder()!; e.generateMipmaps(for: print); e.endEncoding() }
        }
    }

    /// The whole process in one go.
    public func render(_ s: DevelopSettings, crystals: Bool = true, progress: (Double) -> Bool = { _ in true }) throws {
        try expose(s)
        if crystals {
            let all = blocks(focus: SIMD2(0.5, 0.5))
            for (i, b) in all.enumerated() {
                try develop(b)
                if !progress(Double(i + 1) / Double(all.count)) { throw CancellationError() }
            }
        }
        try makePrint(s, mips: false)
    }

    /// Crystals simulated for the frame last exposed.
    public func crystalCount(_ s: DevelopSettings) -> Double {
        let p = pixelMicrons, area = Double(size.width) * Double(size.height) * p * p
        let cell = max(0.25, s.stock.grain * s.grainSize)
        return area / (cell * cell) * s.stock.population * Double(s.stock.layerCount)
    }

    /// The finished print as a linear Display P3 image.
    public func image() -> CIImage? {
        guard let print, let i = CIImage(mtlTexture: print, options: [.colorSpace: GPU.linearP3]) else { return nil }
        return i.transformed(by: CGAffineTransform(scaleX: 1, y: -1).concatenating(CGAffineTransform(translationX: 0, y: CGFloat(size.height))))
    }
}
