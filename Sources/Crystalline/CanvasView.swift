import CrystallineCore
import MetalKit
import SwiftUI

struct CanvasView: NSViewRepresentable {
    @ObservedObject var model: AppModel
    func makeNSView(context: Context) -> FilmCanvas { FilmCanvas(model: model) }
    func updateNSView(_ v: FilmCanvas, context: Context) { v.sync() }
}

/// Draws the print with zoom and pan. All colour is linear Display P3.
final class FilmCanvas: MTKView, MTKViewDelegate {
    private unowned let model: AppModel
    private var pipeline: MTLRenderPipelineState?
    private var centre = SIMD2(0.5, 0.5)
    private var shownPhoto: UUID?
    private struct ViewP { var rect, opts, before: SIMD4<Float> }

    init(model: AppModel) {
        self.model = model
        let gpu = try? GPU.shared.get()
        super.init(frame: .zero, device: gpu?.device)
        colorPixelFormat = .rgba16Float
        colorspace = GPU.linearP3
        clearColor = MTLClearColor(red: 0.0086, green: 0.0086, blue: 0.0086, alpha: 1)
        // Drawn on request: `needsDisplay` isn't reliable for a Metal layer inside SwiftUI.
        isPaused = true; enableSetNeedsDisplay = false
        delegate = self
        if let gpu {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = gpu.library.makeFunction(name: "viewVertex")
            d.fragmentFunction = gpu.library.makeFunction(name: "viewFragment")
            d.colorAttachments[0].pixelFormat = colorPixelFormat
            pipeline = try? gpu.device.makeRenderPipelineState(descriptor: d)
        }
        model.darkroom.onFrame = { [weak self] in self?.redraw() }
        model.compare.changed = { [weak self] in self?.redraw() }
        setAccessibilityElement(true); setAccessibilityRole(.image); setAccessibilityLabel("Photo")
    }
    required init(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }

    private var drawPending = false, starved = false
    /// Draw once, soon, however many changes arrive together.
    private func redraw() {
        if drawPending { return }
        drawPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.drawPending = false
            // A covered window may run out of drawables, and asking again blocks for a
            // second each time. Stop after the first miss and redraw when it comes back.
            if self.window?.occlusionState.contains(.visible) == true { self.starved = false }
            if self.window != nil, !self.starved, self.bounds.width > 1 { self.draw() }
        }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(shown), name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        redraw()
    }
    @objc private func shown() { redraw() }

    func sync() {
        if shownPhoto != model.selection { shownPhoto = model.selection; centre = SIMD2(0.5, 0.5) }
        redraw()
        tellDarkroom()
    }

    private var imageSize: SIMD2<Double>? {
        guard let t = model.darkroom.frame?.print else { return nil }
        return SIMD2(Double(t.width), Double(t.height))
    }
    private var view: SIMD2<Double> { SIMD2(max(1, Double(drawableSize.width)), max(1, Double(drawableSize.height))) }
    private func fit(_ s: SIMD2<Double>) -> Double { min((view.x - 48) / s.x, (view.y - 48) / s.y) }
    /// Screen pixels per image pixel.
    private var scale: Double { imageSize.map { model.zoom ?? max(0.01, fit($0)) } ?? 1 }

    private func clampCentre() {
        guard let s = imageSize else { return }
        for i in 0..<2 {
            let half = view[i] / (scale * s[i]) / 2
            centre[i] = half >= 0.5 ? 0.5 : min(1 - half, max(half, centre[i]))
        }
    }
    private func tellDarkroom() {
        guard let s = imageSize else { return }
        let v = view / (scale * s)
        model.darkroom.look(at: centre, visible: min(1, v.x) * min(1, v.y))
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { redraw() }

    func draw(in view: MTKView) {
        guard let drawable = currentDrawable else { starved = true; return }
        guard let gpu = try? GPU.shared.get(), let pass = currentRenderPassDescriptor,
              let cb = gpu.queue.makeCommandBuffer(), let e = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
        if let f = model.darkroom.frame, let pipeline, model.selection != nil {
            clampCentre()
            let s = SIMD2(Double(f.print.width), Double(f.print.height)), v = self.view, k = scale
            // Snap to whole pixels so 100% is truly 1:1.
            let origin = SIMD2((v.x / 2 - centre.x * s.x * k).rounded(), (v.y / 2 - centre.y * s.y * k).rounded())
            let end = origin + s * k
            // The divider is a share of what's visible, so it stays on screen when zoomed in.
            let left = max(0, origin.x), right = min(v.x, end.x), top = max(0, origin.y), bottom = min(v.y, end.y)
            let edge = model.compare.split <= 0 ? 0 : (left + (right - left) * model.compare.split - origin.x) / (end.x - origin.x)
            let original = model.darkroom.originals.texture(for: f.original), b = Double(window?.backingScaleFactor ?? 2)
            model.compare.place(CGRect(x: left / b, y: top / b, width: max(0, right - left) / b, height: max(0, bottom - top) / b))
            var p = ViewP(rect: SIMD4(Float(origin.x / v.x * 2 - 1), Float(1 - origin.y / v.y * 2), Float(end.x / v.x * 2 - 1), Float(1 - end.y / v.y * 2)),
                          opts: SIMD4(Float(k), model.showOriginal || model.compare.held ? 1 : 0, Float(edge), original == nil ? 0 : 1), before: SIMD4(Float(f.gain), 0, 0, 0))
            e.setRenderPipelineState(pipeline)
            e.setVertexBytes(&p, length: MemoryLayout<ViewP>.stride, index: 0)
            e.setFragmentBytes(&p, length: MemoryLayout<ViewP>.stride, index: 0)
            e.setFragmentTexture(f.print, index: 0); e.setFragmentTexture(original ?? f.scene, index: 1)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        e.endEncoding(); cb.present(drawable); cb.commit()
    }

    // MARK: Mouse and trackpad

    private func pixel(_ e: NSEvent) -> SIMD2<Double> {
        let p = convertToBacking(convert(e.locationInWindow, from: nil))
        return SIMD2(Double(p.x), view.y - Double(p.y))
    }
    private func zoom(to k: Double, around p: SIMD2<Double>) {
        guard let s = imageSize else { return }
        let old = scale, new = min(16, max(fit(s), k))
        let under = centre + (p - view / 2) / (old * s)
        model.zoom = new <= fit(s) * 1.001 ? nil : new
        centre = under - (p - view / 2) / (new * s)
        clampCentre(); tellDarkroom(); redraw()
    }
    private func pan(_ dx: Double, _ dy: Double) {
        guard let s = imageSize else { return }
        centre -= SIMD2(dx, dy) / (scale * s)
        clampCentre(); tellDarkroom(); redraw()
    }
    override func magnify(with e: NSEvent) { zoom(to: scale * (1 + e.magnification), around: pixel(e)) }
    override func scrollWheel(with e: NSEvent) {
        let b = Double(window?.backingScaleFactor ?? 2)
        if e.hasPreciseScrollingDeltas && !e.modifierFlags.contains(.command) { pan(e.scrollingDeltaX * b, e.scrollingDeltaY * b) }
        else { zoom(to: scale * exp(e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 0.01 : 0.1)), around: pixel(e)) }
    }
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        letGo()
        if e.clickCount == 2 { zoom(to: model.zoom == nil ? 1 : 0, around: pixel(e)); return }
        guard !e.modifierFlags.contains(.option), model.current != nil else { return }
        // Hold still to see the original; move first and it's a drag.
        moved = 0
        let t = Timer(timeInterval: 0.18, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.model.compare.held = true } }
        RunLoop.main.add(t, forMode: .common); holding = t
    }
    private var holding: Timer?, moved = 0.0
    private func letGo() { holding?.invalidate(); holding = nil; if model.compare.held { model.compare.held = false } }
    override func mouseUp(with e: NSEvent) { letGo() }
    override func mouseDragged(with e: NSEvent) {
        let b = Double(window?.backingScaleFactor ?? 2)
        moved += abs(e.deltaX) + abs(e.deltaY)
        if moved > 4, !model.compare.held { holding?.invalidate() }
        if e.modifierFlags.contains(.option), var x = model.settings.second, let s = imageSize {
            x.x = min(1, max(-1, x.x + e.deltaX * b / (scale * s.x))); x.y = min(1, max(-1, x.y + e.deltaY * b / (scale * s.y)))
            model.settings.second = x
            return
        }
        pan(e.deltaX * b, e.deltaY * b)
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
}
