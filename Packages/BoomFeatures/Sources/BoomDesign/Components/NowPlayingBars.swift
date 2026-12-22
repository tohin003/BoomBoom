import BoomPlayer
import QuartzCore
import SwiftUI

/// Three bars that bounce while playing and rest when paused.
///
/// Core Animation moves them, in the system's render server. Drawn by a SwiftUI timeline they made the whole window
/// update 30 times a second, which cost the Mac app about a fifth of a processor core for as long as a song played,
/// even with the window closed.
public struct NowPlayingBars: View {
    private let isAnimating: Bool
    private let color: Color

    public init(isAnimating: Bool, color: Color = .white) {
        self.isAnimating = isAnimating
        self.color = color
    }

    public var body: some View {
        BarsView(isAnimating: isAnimating, color: color)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(isAnimating ? "Now playing" : "Paused")
    }
}

/// What lies over the cover of the song, album or playlist that is playing: the cover dimmed, and the bars.
public struct NowPlayingVeil: View {
    private let barWidth: CGFloat

    @Environment(AppServices.self) private var services

    public init(barWidth: CGFloat) {
        self.barWidth = barWidth
    }

    public var body: some View {
        ZStack {
            Color.black.opacity(0.45)
            NowPlayingBars(isAnimating: services.player.isPlayingOrAboutTo)
                .frame(width: barWidth, height: barWidth * 0.86)
        }
    }
}

/// The three bars' layers: capsules standing on the bottom edge, a gap of 18% of the width between them.
@MainActor
final class BarsDrawing {
    private static let restingLevels: [Double] = [0.45, 0.8, 0.6]
    private let bars: [CALayer] = (0..<3).map { _ in CALayer() }
    private var drawn: (size: CGSize, isAnimating: Bool)?

    init(in host: CALayer?) {
        for bar in bars { host?.addSublayer(bar) }
    }

    func update(size: CGSize, isAnimating: Bool, color: CGColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for bar in bars where bar.backgroundColor != color { bar.backgroundColor = color }
        guard size.width > 0, size.height > 0 else { return }
        if let drawn, drawn.size == size, drawn.isAnimating == isAnimating { return }
        drawn = (size, isAnimating)
        let gap = size.width * 0.18
        let width = max(0, (size.width - 2 * gap) / 3)
        let now = Date.timeIntervalSinceReferenceDate
        for (index, bar) in bars.enumerated() {
            bar.removeAllAnimations()
            #if os(macOS)
            // A Mac view's layer counts up from its bottom edge.
            bar.anchorPoint = CGPoint(x: 0.5, y: 0)
            bar.position = CGPoint(x: CGFloat(index) * (width + gap) + width / 2, y: 0)
            #else
            bar.anchorPoint = CGPoint(x: 0.5, y: 1)
            bar.position = CGPoint(x: CGFloat(index) * (width + gap) + width / 2, y: size.height)
            #endif
            bar.cornerRadius = width / 2
            bar.bounds = CGRect(x: 0, y: 0, width: width, height: size.height * Self.restingLevels[index])
            if isAnimating { bar.add(Self.bounce(index, height: size.height, at: now), forKey: "bounce") }
        }
    }

    /// Bar `index` at 0.3 + 0.7 |sin(t (5.2 + 1.7 index) + 1.3 index)| of the height, t being the wall clock, so every
    /// set of bars on screen moves in step.
    private static func bounce(_ index: Int, height: CGFloat, at time: TimeInterval) -> CAAnimation {
        let speed = 5.2 + Double(index) * 1.7
        let steps = 32
        let animation = CAKeyframeAnimation(keyPath: "bounds.size.height")
        animation.values = (0...steps).map { step in
            height * (0.3 + 0.7 * abs(sin(Double.pi * Double(step) / Double(steps))))
        }
        animation.duration = Double.pi / speed
        animation.timeOffset = (time * speed + Double(index) * 1.3).truncatingRemainder(dividingBy: Double.pi) / speed
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        return animation
    }
}

#if os(macOS)
import AppKit

private struct BarsView: NSViewRepresentable {
    let isAnimating: Bool
    let color: Color

    func makeNSView(context: Context) -> BarsHost { BarsHost() }

    func updateNSView(_ view: BarsHost, context: Context) {
        view.isAnimating = isAnimating
        view.color = NSColor(color).cgColor
        view.redraw()
    }
}

private final class BarsHost: NSView {
    var isAnimating = false
    var color = NSColor.white.cgColor
    private lazy var drawing = BarsDrawing(in: layer)

    init() {
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        redraw()
    }

    func redraw() {
        drawing.update(size: bounds.size, isAnimating: isAnimating, color: color)
    }

    /// Clicks go to the row or card around the bars.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
#else
import UIKit

private struct BarsView: UIViewRepresentable {
    let isAnimating: Bool
    let color: Color

    func makeUIView(context: Context) -> BarsHost { BarsHost() }

    func updateUIView(_ view: BarsHost, context: Context) {
        view.isAnimating = isAnimating
        view.color = UIColor(color).cgColor
        view.redraw()
    }
}

private final class BarsHost: UIView {
    var isAnimating = false
    var color = UIColor.white.cgColor
    private lazy var drawing = BarsDrawing(in: layer)

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        redraw()
    }

    func redraw() {
        drawing.update(size: bounds.size, isAnimating: isAnimating, color: color)
    }
}
#endif
