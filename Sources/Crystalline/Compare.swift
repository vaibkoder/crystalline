import SwiftUI

/// Before and after. The original shows left of a divider that stays where it's put,
/// or over the whole photo while the mouse is held down on it.
@MainActor
final class Compare: ObservableObject {
    /// Share of the visible photo, from the left, that shows the original. 0 is off.
    @Published var split = 0.0 { didSet { if split != oldValue { changed?() } } }
    @Published var held = false { didSet { if held != oldValue { changed?() } } }
    /// The visible part of the photo, in the canvas's points.
    @Published private(set) var rect = CGRect.zero
    /// Asks the canvas to draw again.
    var changed: (() -> Void)?

    func toggle() { split = split > 0 ? 0 : 0.5 }
    func place(_ r: CGRect) {
        if abs(r.minX - rect.minX) + abs(r.minY - rect.minY) + abs(r.width - rect.width) + abs(r.height - rect.height) < 0.5 { return }
        // Called while drawing, so tell SwiftUI afterwards.
        DispatchQueue.main.async { self.rect = r }
    }
}

struct CompareButton: View {
    @ObservedObject var compare: Compare
    var body: some View {
        Toggle(isOn: Binding(get: { compare.split > 0 }, set: { _ in compare.toggle() })) { Label("Before and After", systemImage: "square.split.2x1") }
            .help("Before and after (⇧⌘\\). You can also press and hold the photo to see the original.")
    }
}

/// The divider, and the handle that slides along the photo's bottom edge.
struct CompareOverlay: View {
    @ObservedObject var compare: Compare
    var original: Bool
    @State private var hovering = false
    @State private var dragging = false
    private let handle = CGSize(width: 40, height: 20)

    var body: some View {
        GeometryReader { g in
            let r = compare.rect, x = r.minX + r.width * compare.split
            // On the bottom edge, or as low as fits when the photo runs off the canvas.
            let y = min(r.maxY, g.size.height - handle.height / 2 - 4)
            if r.width > 80, r.height > 60 {
                if original || compare.held {
                    tag("Original").position(x: r.midX, y: r.minY + 20)
                } else if compare.split > 0 {
                    if x - r.minX > 70 { tag("Before").position(x: r.minX + 36, y: r.minY + 20) }
                    if r.maxX - x > 70 { tag("After").position(x: r.maxX - 32, y: r.minY + 20) }
                    Rectangle().fill(.white).frame(width: 1.5, height: r.height).shadow(color: .black.opacity(0.6), radius: 2)
                        .frame(width: 14).contentShape(Rectangle()).onContinuousHover { cursor($0) }.gesture(drag)
                        .position(x: x, y: r.midY)
                }
                track(r, y)
                grip.position(x: min(r.maxX - handle.width / 2, max(r.minX + handle.width / 2, x)), y: y).allowsHitTesting(false)
            }
        }
        .coordinateSpace(name: "canvas")
    }

    private func track(_ r: CGRect, _ y: CGFloat) -> some View {
        Capsule().fill(.white.opacity(hovering || dragging ? 0.45 : 0)).frame(width: r.width, height: 3)
            .frame(height: handle.height + 4).contentShape(Rectangle())
            .onHover { hovering = $0 }.onContinuousHover { cursor($0) }
            .gesture(drag)
            .help("Drag to see before and after. It stays where you leave it.")
            .position(x: r.midX, y: y)
            .accessibilityElement().accessibilityLabel("Before and after")
            .accessibilityValue("\(Int((compare.split * 100).rounded()))% original")
            .accessibilityAdjustableAction { compare.split = min(1, max(0, compare.split + ($0 == .increment ? 0.1 : -0.1))) }
    }

    private var grip: some View {
        HStack(spacing: 7) { Image(systemName: "chevron.left"); Image(systemName: "chevron.right") }
            .font(.system(size: 9, weight: .bold)).foregroundStyle(.black.opacity(0.75))
            .frame(width: handle.width, height: handle.height).background(.white, in: Capsule())
            .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
            .opacity(hovering || dragging || compare.split > 0 ? 1 : 0.6)
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("canvas"))
            .onChanged { v in
                dragging = true
                let f = (v.location.x - compare.rect.minX) / max(1, compare.rect.width)
                compare.split = f < 0.015 ? 0 : (f > 0.985 ? 1 : f)
            }
            .onEnded { _ in dragging = false }
    }

    private func cursor(_ p: HoverPhase) { if case .active = p { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() } }

    private func tag(_ s: String) -> some View {
        Text(s).font(.system(size: 11, weight: .medium)).padding(.horizontal, 9).padding(.vertical, 3)
            .background(.regularMaterial, in: Capsule()).allowsHitTesting(false)
    }
}
