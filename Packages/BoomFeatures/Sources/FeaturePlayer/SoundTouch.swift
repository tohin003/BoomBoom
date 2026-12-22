import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

// The graph sits in a sheet that is pulled down by the same finger that moves a fader down. SwiftUI gestures cannot say
// reliably who wins there, so the graph takes its touches through a UIKit recognizer that owns the finger at once.

/// What a finger did on a `TouchSurface`, in the surface's own coordinates.
enum FingerEvent {
    case began(CGPoint)
    case moved(CGPoint)
    case ended(CGPoint)
    /// The system took the touch away (a call, Control Center), or a second finger made it a pinch.
    case cancelled
}

#if os(iOS)
/// One finger, tracked from the moment it comes down: nothing behind the graph scrolls or moves meanwhile.
final class FingerRecognizer: UIGestureRecognizer {
    var onEvent: @MainActor (FingerEvent) -> Void = { _ in }
    private weak var finger: UITouch?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard finger == nil, let touch = touches.first else {
            for touch in touches where touch !== finger { ignore(touch, for: event) }
            return
        }
        finger = touch
        state = .began
        onEvent(.began(touch.location(in: view)))
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let finger, touches.contains(finger) else { return }
        state = .changed
        onEvent(.moved(finger.location(in: view)))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let finger, touches.contains(finger) else { return }
        state = .ended
        onEvent(.ended(finger.location(in: view)))
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let finger, touches.contains(finger) else { return }
        state = .cancelled
        onEvent(.cancelled)
    }

    override func reset() {
        super.reset()
        finger = nil
    }

    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { !(other is PinchRecognizer) }
}

final class PinchRecognizer: UIPinchGestureRecognizer {
    var onSharpen: @MainActor (Double) -> Void = { _ in }
    var onStart: @MainActor () -> Void = {}

    init() {
        super.init(target: nil, action: nil)
        addTarget(self, action: #selector(pinched))
    }

    @objc private func pinched() {
        if state == .began { onStart() }
        // Fingers apart make the bell wider.
        if state == .changed, scale > 0 { onSharpen(1 / Double(scale)) }
        scale = 1
    }

    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { !(other is FingerRecognizer) }
}

/// A clear surface that reports a finger's moves and pinches. Lay it over the drawing; give the drawing its accessibility
/// separately (the surface is hidden from VoiceOver).
struct TouchSurface: UIViewRepresentable {
    let onSharpen: @MainActor (Double) -> Void
    let onEvent: @MainActor (FingerEvent) -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = true
        view.accessibilityElementsHidden = true
        view.addGestureRecognizer(FingerRecognizer(target: nil, action: nil))
        view.addGestureRecognizer(PinchRecognizer())
        updateUIView(view, context: context)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        for recognizer in view.gestureRecognizers ?? [] {
            if let finger = recognizer as? FingerRecognizer {
                finger.onEvent = onEvent
            } else if let pinch = recognizer as? PinchRecognizer {
                pinch.onSharpen = onSharpen
                pinch.onStart = { onEvent(.cancelled) }
            }
        }
    }
}

/// The screen's haptics, played at the moment a control crosses a mark (not on the next render).
@MainActor
enum SoundHaptics {
    private static let soft = UIImpactFeedbackGenerator(style: .light)
    private static let firm = UIImpactFeedbackGenerator(style: .medium)
    private static let selection = UISelectionFeedbackGenerator()

    static func prepare() {
        soft.prepare()
        firm.prepare()
        selection.prepare()
    }

    /// A value landed on its detent (0 dB, centre, 100 %).
    static func detent() { soft.impactOccurred(intensity: 0.8) }
    /// A value reached the end of its range.
    static func limit() { firm.impactOccurred(intensity: 0.9) }
    /// A stroke crossed into the next band; a button was pressed.
    static func tick() { selection.selectionChanged() }
}

#elseif os(macOS)
/// The Mac's pointer on the graph: the press is the finger coming down, the drag its moves, the release its lifting. A
/// scroll or a pinch on the trackpad changes the sharpness.
struct TouchSurface: NSViewRepresentable {
    let onSharpen: @MainActor (Double) -> Void
    let onEvent: @MainActor (FingerEvent) -> Void

    func makeNSView(context: Context) -> PointerView {
        let view = PointerView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: PointerView, context: Context) {
        view.onEvent = onEvent
        view.onSharpen = onSharpen
    }

    final class PointerView: NSView {
        var onEvent: @MainActor (FingerEvent) -> Void = { _ in }
        var onSharpen: @MainActor (Double) -> Void = { _ in }

        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func isAccessibilityElement() -> Bool { false }

        override func mouseDown(with event: NSEvent) { onEvent(.began(point(of: event))) }
        override func mouseDragged(with event: NSEvent) { onEvent(.moved(point(of: event))) }
        override func mouseUp(with event: NSEvent) { onEvent(.ended(point(of: event))) }

        override func scrollWheel(with event: NSEvent) {
            let lines = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 10 : event.scrollingDeltaY
            if lines != 0 { onSharpen(exp(Double(lines) * 0.08)) }
        }

        override func magnify(with event: NSEvent) { onSharpen(1 / max(1 + Double(event.magnification), 0.2)) }

        private func point(of event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }
    }
}

/// The trackpad's tap as a slider meets its resting value or an end. Buttons and strokes stay quiet: the trackpad
/// already answers a click.
@MainActor
enum SoundHaptics {
    static func prepare() {}
    static func detent() { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
    static func limit() { detent() }
    static func tick() {}
}
#endif

/// Seconds since boot, the clock touches are timed on.
@MainActor
func soundNow() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
