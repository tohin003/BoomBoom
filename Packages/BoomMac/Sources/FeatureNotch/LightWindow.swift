import AppKit
import BoomDesign
import QuartzCore
import SwiftUI

/// Where the notch's windows sit: above the menu bar and its status items, below menus.
enum NotchLevel {
    /// The demo's backdrop, for screenshots: over the menu bar, under the light.
    static let backdrop = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
    static let light = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
    static let island = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 3)

    static let everySpace: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
}

/// The light around the notch: a click-through window drawn with Core Animation. The cover's colours turn slowly
/// along the notch's outline (a conic gradient the render server rotates on its own), seen through three soft
/// masks: a close halo that breathes with the energy, a wider one that blooms on each beat, and a thin rim on the
/// outline. The whole light leans toward the louder side. Each frame only sets a few opacities.
@MainActor
final class LightWindow {
    let window: NSWindow

    private let notchSize: CGSize
    private let root = CALayer()
    /// Scales the whole light a few points about the notch's top centre while the pointer is on the notch.
    private let swell = CALayer()
    /// Leans the light toward the louder side through a horizontal gradient mask.
    private let lean = CALayer()
    private let leanMask = CAGradientLayer()
    private let lit = CALayer()
    private let colors = CAGradientLayer()
    private let masks = CALayer()
    private let halo = CALayer()
    private let bloom = CALayer()
    private let rim = CALayer()
    private let body = CAShapeLayer()
    private var presence = LightPresence.hidden

    /// The notch at rest: its corners and the small curves where it meets the screen's edge.
    static let earRadius: CGFloat = 5
    static let bottomRadius: CGFloat = 8
    /// How far the notch swells under the pointer, in points.
    static let swellDistance: CGFloat = 3

    init(geometry: NotchGeometry, scale: CGFloat, palette: CoverPalette) {
        let frame = geometry.lightFrame
        notchSize = geometry.notch.size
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

        let size = frame.size
        let bounds = CGRect(origin: .zero, size: size)
        let view = NSView(frame: bounds)
        view.layer = root
        view.wantsLayer = true
        window.contentView = view

        // Drawing happens in a top-down space (the screen's edge at y 0), flipped once into the layers' bottom-up one.
        // The window sits on whole points; the notch may sit on a half point inside it.
        let notch = CGRect(
            x: geometry.notch.minX - frame.minX, y: frame.maxY - geometry.notch.maxY,
            width: notchSize.width, height: notchSize.height)
        let ear = Self.earRadius
        let shapeRect = notch.insetBy(dx: -ear, dy: 0)
        let shape = NotchShape(earRadius: ear, bottomRadius: Self.bottomRadius)
        var flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size.height)

        for layer in [root, swell, lean, lit, masks, halo, bloom, rim, body, leanMask, colors] as [CALayer] {
            layer.contentsScale = scale
            layer.frame = bounds
        }
        swell.anchorPoint = CGPoint(x: notch.midX / size.width, y: 1)
        swell.position = CGPoint(x: notch.midX, y: size.height)
        root.addSublayer(swell)
        swell.addSublayer(lean)
        swell.addSublayer(body)
        lean.addSublayer(lit)
        lean.mask = leanMask
        lit.addSublayer(colors)
        lit.mask = masks
        for layer in [halo, bloom, rim] {
            masks.addSublayer(layer)
            layer.opacity = 0
        }
        lit.opacity = 0

        leanMask.startPoint = CGPoint(x: 0, y: 0.5)
        leanMask.endPoint = CGPoint(x: 1, y: 0.5)
        leanMask.colors = [CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 1)]

        // The colours turn about a point a little below the middle of the notch, so they travel along its outline.
        let side = 2.4 * max(size.width, size.height)
        colors.type = .conic
        colors.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        colors.position = CGPoint(x: notch.midX, y: size.height - notch.minY - notchSize.height * 0.55)
        colors.startPoint = CGPoint(x: 0.5, y: 0.5)
        colors.endPoint = CGPoint(x: 0.5, y: 0)
        colors.colors = Self.stops(palette)

        let outline = shape.path(in: shapeRect).cgPath
        body.path = outline.copy(using: &flip)
        body.fillColor = CGColor(gray: 0, alpha: 1)

        let pixels = CGSize(width: size.width * scale, height: size.height * scale)
        halo.contents = Self.glowImage(outline, pixels: pixels, scale: scale, blur: 9, passes: 2)
        bloom.contents = Self.glowImage(outline, pixels: pixels, scale: scale, blur: 22, passes: 2)
        let rimPath = shape.outline(in: shapeRect.insetBy(dx: -0.7, dy: 0).insetBy(dx: 0, dy: -0.35).offsetBy(dx: 0, dy: 0.35))
        rim.contents = Self.rimImage(rimPath.cgPath, pixels: pixels, scale: scale, notchHeight: notchSize.height)
    }

    // MARK: Drawing

    /// Draws one moment. `hover` 0...1 lifts the light while the pointer is on the notch; `duration` is how long the
    /// render server takes to glide to these values (one tick while playing).
    func render(_ frame: LightFrame, hover: Double, intensity: Double, isLightingOn: Bool, duration: Double) {
        let gain = isLightingOn ? 0.35 + 0.9 * intensity : 0
        let energy = frame.energy, beat = frame.beat * frame.presence
        CATransaction.begin()
        CATransaction.setAnimationDuration(duration)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .linear))
        lit.opacity = Float(min(1, gain * max(frame.presence, hover)))
        halo.opacity = Float(min(1, 0.8 * energy + 0.3 * beat + 0.35 * hover))
        bloom.opacity = Float(min(1, beat * (0.35 + 0.5 * energy) + 0.1 * energy + 0.12 * hover))
        rim.opacity = Float(min(1, 0.45 * energy.squareRoot() + 0.4 * beat + 0.55 * hover))
        let left = 1 - 0.55 * max(0, frame.tilt), right = 1 - 0.55 * max(0, -frame.tilt)
        leanMask.colors = [CGColor(gray: 1, alpha: left), CGColor(gray: 1, alpha: right)]
        CATransaction.commit()
    }

    func setPalette(_ palette: CoverPalette, animated: Bool) {
        let stops = Self.stops(palette)
        if animated, presence.isOnScreen {
            let fade = CABasicAnimation(keyPath: "colors")
            fade.fromValue = colors.presentation()?.colors ?? colors.colors
            fade.toValue = stops
            fade.duration = 1.4
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            colors.add(fade, forKey: "palette")
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        colors.colors = stops
        CATransaction.commit()
    }

    /// Swells the notch a few points (a spring) while the pointer is on it.
    func setSwell(_ isSwollen: Bool) {
        let grow = Self.swellDistance
        let target = isSwollen
            ? CATransform3DMakeScale(1 + 2 * grow / notchSize.width, 1 + grow / notchSize.height, 1)
            : CATransform3DIdentity
        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = swell.presentation()?.transform ?? swell.transform
        spring.toValue = target
        spring.mass = 1
        spring.stiffness = 260
        spring.damping = 18
        spring.duration = spring.settlingDuration
        swell.add(spring, forKey: "swell")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        swell.transform = target
        CATransaction.commit()
    }

    /// Orders the window in, or fades it out and orders it out. Hidden, it costs nothing: no animation runs.
    func setVisible(_ visible: Bool) {
        move(visible ? .show : .hide(UUID()))
    }

    func close() {
        move(.close)
    }

    /// The one place `presence` changes: the move's new state, and what the window does to get there.
    private func move(_ move: LightPresence.Move) {
        guard let next = presence.after(move) else { return }
        let previous = presence
        presence = next
        switch next {
        case .shown:
            if previous == .hidden {
                root.opacity = 0
                startTurning()
                window.orderFrontRegardless()
            }
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.15)
            root.opacity = 1
            CATransaction.commit()
        case .fadingOut(let fade):
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.2)
            CATransaction.setCompletionBlock { [weak self] in
                MainActor.assumeIsolated { self?.move(.faded(fade)) }
            }
            root.opacity = 0
            CATransaction.commit()
        case .hidden:
            window.orderOut(nil)
            colors.removeAnimation(forKey: "turn")
        case .closed:
            colors.removeAllAnimations()
            window.orderOut(nil)
            window.close()
        }
    }

    private func startTurning() {
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        turn.toValue = -2 * Double.pi
        turn.duration = 24
        turn.repeatCount = .infinity
        colors.add(turn, forKey: "turn")
    }

    // MARK: Pictures, made once per screen

    /// Two turns of the palette around the circle, always seven stops, so one palette fades into the next smoothly.
    private static func stops(_ palette: CoverPalette) -> [CGColor] {
        let colors = palette.colors.isEmpty ? CoverPalette.fallback.colors : palette.colors
        return (0..<7).map { colors[$0 % colors.count].cgColor }
    }

    /// A soft glow outside the outline, strongest at its edge, fainter toward the top where the menu bar's titles are.
    private static func glowImage(_ outline: CGPath, pixels: CGSize, scale: CGFloat, blur: CGFloat, passes: Int) -> CGImage? {
        draw(pixels: pixels, scale: scale) { context, size in
            context.setShadow(offset: .zero, blur: blur * scale, color: CGColor(gray: 1, alpha: 1))
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            for _ in 0..<passes {
                context.addPath(outline)
                context.fillPath()
            }
            context.setShadow(offset: .zero, blur: 0, color: nil)
            context.setBlendMode(.clear)
            context.addPath(outline)
            context.fillPath()
            fade(context, size: size, top: 0.45, fullAt: size.height * 0.55)
        }
    }

    /// A fine line along the outline, brightest along the bottom and fading up the sides into the screen's edge.
    private static func rimImage(_ outline: CGPath, pixels: CGSize, scale: CGFloat, notchHeight: CGFloat) -> CGImage? {
        draw(pixels: pixels, scale: scale) { context, size in
            context.setStrokeColor(CGColor(gray: 1, alpha: 1))
            context.setLineWidth(1.4)
            context.setLineCap(.round)
            context.addPath(outline)
            context.strokePath()
            fade(context, size: size, top: 0, fullAt: notchHeight)
        }
    }

    /// Multiplies what is drawn by a top-down ramp: `top` at the screen's edge to full at `fullAt` points down.
    private static func fade(_ context: CGContext, size: CGSize, top: CGFloat, fullAt: CGFloat) {
        guard let ramp = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [CGColor(gray: 1, alpha: top), CGColor(gray: 1, alpha: 1)] as CFArray, locations: [0, 1])
        else { return }
        context.setBlendMode(.destinationIn)
        context.drawLinearGradient(
            ramp, start: .zero, end: CGPoint(x: 0, y: fullAt), options: [.drawsAfterEndLocation])
    }

    /// A transparent picture `pixels` in size, drawn in points from the top down.
    private static func draw(pixels: CGSize, scale: CGFloat, _ body: (CGContext, CGSize) -> Void) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: Int(pixels.width.rounded()), height: Int(pixels.height.rounded()), bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        let size = CGSize(width: pixels.width / scale, height: pixels.height / scale)
        context.translateBy(x: 0, y: pixels.height)
        context.scaleBy(x: scale, y: -scale)
        body(context, size)
        return context.makeImage()
    }
}

/// Where the light's window is: out of sight, on screen, fading out on its way out, or closed for good. A fade is
/// named, so the end of one that a show overtook cannot order the window out.
enum LightPresence: Equatable {
    case hidden
    case shown
    case fadingOut(UUID)
    case closed

    enum Move: Equatable {
        case show
        /// Starts a fade out, named by the id.
        case hide(UUID)
        /// The named fade has ended.
        case faded(UUID)
        case close
    }

    /// Ordered in: shown, or still fading out.
    var isOnScreen: Bool {
        switch self {
        case .shown, .fadingOut: true
        case .hidden, .closed: false
        }
    }

    /// The state after `move`, or nil when the move changes nothing.
    func after(_ move: Move) -> LightPresence? {
        switch (self, move) {
        case (.closed, _): nil
        case (_, .close): .closed
        case (.hidden, .show), (.fadingOut, .show): .shown
        case (.shown, .hide(let fade)): .fadingOut(fade)
        case (.fadingOut(let current), .faded(let fade)) where current == fade: .hidden
        default: nil
        }
    }
}
