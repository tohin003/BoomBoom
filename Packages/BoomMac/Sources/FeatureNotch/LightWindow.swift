import AppKit
import BoomDesign
import QuartzCore

/// Where the notch's windows sit: above the menu bar and its status items, below menus.
enum NotchLevel {
    /// The demo's backdrop, for screenshots: over the menu bar, under the light.
    static let backdrop = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
    static let light = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
    static let island = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 3)

    static let everySpace: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
}

/// The light along the top of the screen: a click-through window that is on screen from its making until `leave`. A new one is
/// made each time the light starts, so none can be left over in a wrong place or on a Space that is gone. The light
/// itself is one Metal picture (`LightPainter`), drawn anew for each `LightFrame`.
@MainActor
final class LightWindow {
    let window: NSWindow
    let place: LightPlace

    private let root = CALayer()
    /// Scales the whole light a few points about the notch's top centre while the pointer is on the notch.
    private let swell = CALayer()
    private let painter: LightPainter
    private var isSwollen = false

    /// What is drawn now: the colours glide to the cover's, everything else to the song's.
    private var strip: [SIMD4<Float>]
    private var targetStrip: [SIMD4<Float>]
    private var flow = LightFlow()
    private var lastTime: Double?

    /// The notch at rest: its corners and the small curves where it meets the screen's edge.
    static let earRadius: CGFloat = 5
    static let bottomRadius: CGFloat = 8
    /// How far the notch swells under the pointer, in points.
    static let swellDistance: CGFloat = 3
    private static let fadeOut = 0.2

    init(place: LightPlace, scale: CGFloat, palette: CoverPalette) {
        self.place = place
        let frame = place.lightFrame, size = frame.size
        strip = LightStrip.row(palette)
        targetStrip = strip
        painter = LightPainter(size: size, scale: scale)
        // A non-activating panel, as the island is: the window server lets only such a window of an app that is not
        // in front onto another app's full-screen Space (a plain window stays on the desktops).
        window = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = NotchLevel.light
        window.collectionBehavior = NotchLevel.everySpace
        // Part of the screen, not of the app's windows: it stays when the app is hidden (⌘H).
        window.canHide = false
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none

        let bounds = CGRect(origin: .zero, size: size)
        let view = NSView(frame: bounds)
        view.layer = root
        view.wantsLayer = true
        window.contentView = view

        let middle = place.middle
        root.frame = bounds
        swell.anchorPoint = CGPoint(x: middle.midX / size.width, y: 1)
        swell.frame = bounds
        painter.layer.frame = bounds
        root.addSublayer(swell)
        swell.addSublayer(painter.layer)
        if place.notch != nil {
            // The notch's own black shape: hidden behind the real notch until it swells.
            let body = CAShapeLayer()
            var flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size.height)
            body.path = NotchShape(earRadius: Self.earRadius, bottomRadius: Self.bottomRadius)
                .path(in: middle.insetBy(dx: -Self.earRadius, dy: 0)).cgPath.copy(using: &flip)
            body.fillColor = CGColor(gray: 0, alpha: 1)
            body.contentsScale = scale
            body.frame = bounds
            swell.addSublayer(body)
        }

        window.orderFrontRegardless()
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.duration = 0.15
        root.add(fade, forKey: "fade")
    }

    // MARK: Drawing

    /// Draws one moment, `time` seconds on any steady clock. A still picture (`isMoving` false: the pointer on a
    /// silent notch) has everything where it is going at once, as no other picture follows it.
    func draw(_ frame: LightFrame, look: LightLook, intensity: Double, isLightingOn: Bool, isMoving: Bool, time: Double) {
        let elapsed = isMoving ? min(max(time - (lastTime ?? time), 0), 0.25) : .infinity
        lastTime = time
        let isCalm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        flow.follow(frame, hover: look.hover, isCalm: isCalm, elapsed: elapsed)
        let step = Float(1 - exp(-elapsed / 0.45))
        for index in strip.indices { strip[index] += (targetStrip[index] - strip[index]) * step }

        let size = place.lightFrame.size, middle = place.middle
        // With the light switched off only the notch itself answers the pointer.
        let profile = isLightingOn
            ? LightProfile(
                flow, halfWidth: max(middle.midX, size.width - middle.midX), middle: middle.width,
                notchHeight: middle.height, intensity: intensity
            ).samples.map { SIMD4(Float($0.halo), Float($0.depth), Float($0.rim), Float($0.seen)) }
            : Array(repeating: SIMD4(), count: LightProfile.count)
        let headroom = window.screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1
        let numbers = LightScene.Numbers(
            size: SIMD2(Float(size.width), Float(size.height)), middle: Float(middle.midX), half: Float(middle.width / 2),
            height: Float(middle.height), cornerRadius: Float(Self.bottomRadius), tilt: Float(flow.tilt),
            drift: isCalm ? 0 : Float(LightStrip.drift(at: time)),
            headroom: Float(min(max(headroom, 1), LightPainter.brightest)), titleLight: Float(LightPainter.titleLight))
        painter.paint(LightScene(numbers: numbers, profile: profile, strip: strip))
        setSwell(look.isSwollen)
    }

    /// Whether the light needs every picture the screen can show.
    var isLively: Bool { flow.isTravelling }

    /// The next pictures glide to these colours.
    func setPalette(_ palette: CoverPalette) {
        targetStrip = LightStrip.row(palette)
    }

    /// Swells the notch a few points (a spring) while the pointer is on it.
    private func setSwell(_ swollen: Bool) {
        guard swollen != isSwollen else { return }
        isSwollen = swollen
        let grow = Self.swellDistance, notchSize = place.middle.size
        let target = swollen
            ? CATransform3DMakeScale(1 + 2 * grow / notchSize.width, 1 + grow / notchSize.height, 1)
            : CATransform3DIdentity
        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = swell.presentation()?.transform ?? swell.transform
        spring.toValue = target
        spring.mass = 1
        spring.stiffness = 260
        spring.damping = 18
        spring.duration = spring.settlingDuration
        let rate = Float(window.screen?.maximumFramesPerSecond ?? 60)
        spring.preferredFrameRateRange = CAFrameRateRange(minimum: rate / 2, maximum: rate, preferred: rate)
        swell.add(spring, forKey: "swell")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        swell.transform = target
        CATransaction.commit()
    }

    /// Fades out and closes, for good. Whoever wants the light back makes a new one.
    func leave() {
        setSwell(false)
        CATransaction.begin()
        CATransaction.setAnimationDuration(Self.fadeOut)
        root.opacity = 0
        CATransaction.commit()
        Task {
            try? await Task.sleep(for: .seconds(Self.fadeOut + 0.05))
            window.close()
        }
    }
}
