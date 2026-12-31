import AppKit
import SwiftUI

/// Animations that run for as long as a session works. They are Core Animation
/// layers, which the system's render server moves by itself: a SwiftUI
/// `repeatForever` or `ProgressView` lays the list out again on every frame.
class LoopingLayerView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Adds the animation to its layer; called again whenever the view returns to a window.
    func start() {}
    /// Sets colors, which layers do not adapt to light and dark on their own.
    func recolor() {}

    // Clicks belong to the row underneath.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        recolor()
        start()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        recolor()
    }

    static func loop(_ animation: CAAnimation, for duration: CFTimeInterval) {
        animation.duration = duration
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        // Smooth enough for something this small, at half the screen's work.
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
    }
}

/// The ring that spreads from a running session's dot and fades.
struct PulseRing: NSViewRepresentable {
    let color: Color

    func makeNSView(context: Context) -> RingView { RingView(color: NSColor(color)) }
    func updateNSView(_ view: RingView, context: Context) { view.color = NSColor(color) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: RingView, context: Context) -> CGSize? {
        CGSize(width: RingView.side, height: RingView.side)
    }

    final class RingView: LoopingLayerView {
        static let side: CGFloat = 7
        var color: NSColor { didSet { if color != oldValue { recolor() } } }
        private let ring = CAShapeLayer()

        init(color: NSColor) {
            self.color = color
            super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
            ring.frame = bounds
            ring.path = CGPath(ellipseIn: bounds, transform: nil)
            ring.fillColor = nil
            ring.lineWidth = 1.5
            ring.opacity = 0
            layer?.addSublayer(ring)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func recolor() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                ring.strokeColor = color.withAlphaComponent(0.5).cgColor
            }
        }

        override func start() {
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 1
            scale.toValue = 2.1
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.9
            fade.toValue = 0
            let group = CAAnimationGroup()
            group.animations = [scale, fade]
            group.timingFunction = CAMediaTimingFunction(name: .easeOut)
            Self.loop(group, for: 1.4)
            ring.add(group, forKey: "pulse")
        }
    }
}

/// The system's small spinner, drawn as layers.
struct Spinner: NSViewRepresentable {
    func makeNSView(context: Context) -> SpinnerView { SpinnerView() }
    func updateNSView(_ view: SpinnerView, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SpinnerView, context: Context) -> CGSize? {
        CGSize(width: SpinnerView.side, height: SpinnerView.side)
    }

    final class SpinnerView: LoopingLayerView {
        static let side: CGFloat = 10
        private static let spokes = 8
        private static let period: CFTimeInterval = 0.8
        private let wheel = CAReplicatorLayer()
        private let spoke = CALayer()

        init() {
            super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
            wheel.frame = bounds
            wheel.instanceCount = Self.spokes
            // Clockwise: a layer here counts y upwards.
            wheel.instanceTransform = CATransform3DMakeRotation(-2 * .pi / CGFloat(Self.spokes), 0, 0, 1)
            wheel.instanceDelay = Self.period / Double(Self.spokes)
            spoke.frame = CGRect(x: Self.side / 2 - 0.5, y: Self.side - 3, width: 1, height: 3)
            spoke.cornerRadius = 0.5
            spoke.opacity = 0.15
            wheel.addSublayer(spoke)
            layer?.addSublayer(wheel)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func recolor() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                spoke.backgroundColor = NSColor.labelColor.cgColor
            }
        }

        override func start() {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.7
            fade.toValue = 0.15
            Self.loop(fade, for: Self.period)
            spoke.add(fade, forKey: "spin")
        }
    }
}
