import AppKit
import SwiftUI

/// Where the notch is on one screen, and where the windows around it go. Global screen coordinates, origin at the
/// bottom left, as AppKit has them.
struct NotchGeometry: Equatable, Sendable {
    /// The screen's frame.
    let screen: CGRect
    /// The notch: the strip between the two unobscured areas at the top of the screen, as tall as the top safe area.
    let notch: CGRect

    /// Room around the notch for the light's halo, on the left, right and bottom.
    static let lightMargin: CGFloat = 30
    /// The island when open.
    static let islandSize = CGSize(width: 460, height: 206)

    /// Nil for a screen without a notch. Only the widths of the side areas are used, so it holds whether the system
    /// gives them in the screen's own coordinates or in global ones.
    init?(screenFrame: CGRect, safeAreaTop: CGFloat, auxiliaryTopLeft: CGRect, auxiliaryTopRight: CGRect) {
        guard safeAreaTop > 0, !auxiliaryTopLeft.isEmpty, !auxiliaryTopRight.isEmpty else { return nil }
        let width = screenFrame.width - auxiliaryTopLeft.width - auxiliaryTopRight.width
        guard width > 0 else { return nil }
        screen = screenFrame
        notch = CGRect(
            x: screenFrame.minX + auxiliaryTopLeft.width, y: screenFrame.maxY - safeAreaTop,
            width: width, height: safeAreaTop)
    }

    init?(screen: NSScreen) {
        self.init(
            screenFrame: screen.frame, safeAreaTop: screen.safeAreaInsets.top,
            auxiliaryTopLeft: screen.auxiliaryTopLeftArea ?? .zero,
            auxiliaryTopRight: screen.auxiliaryTopRightArea ?? .zero)
    }

    /// The first screen with a notch, if any.
    @MainActor static func current() -> NotchGeometry? {
        NSScreen.screens.lazy.compactMap(NotchGeometry.init(screen:)).first
    }

    /// The light's window: the notch with room for the halo beside and below it, out to whole points (AppKit puts
    /// windows on whole points). Its top is the screen's edge.
    var lightFrame: CGRect {
        let margin = Self.lightMargin
        return CGRect(
            x: notch.minX - margin, y: notch.minY - margin, width: notch.width + 2 * margin, height: notch.height + margin
        ).integral
    }

    /// The island's window while collapsed: the notch, in to whole points, so it never covers anything beside it.
    var collapsedIslandFrame: CGRect {
        let minX = notch.minX.rounded(.up), maxX = notch.maxX.rounded(.down)
        let minY = notch.minY.rounded(.up), maxY = notch.maxY.rounded(.down)
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// A frame of `size` hanging from the top of the screen, centred on the notch and kept inside the screen.
    func islandFrame(size: CGSize = NotchGeometry.islandSize) -> CGRect {
        let width = min(size.width, screen.width), height = min(size.height, screen.height)
        let x = min(max((notch.midX - width / 2).rounded(), screen.minX), screen.maxX - width)
        return CGRect(x: x, y: screen.maxY - height, width: width, height: height)
    }
}

/// The notch's outline, top edge on the screen's edge: straight sides, rounded bottom corners, and small inward
/// curves ("ears") where the sides meet the top edge, as where the notch meets the screen. The body is `rect` less
/// `earRadius` on each side; the ears reach the rect's top corners.
struct NotchShape: Shape {
    var earRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(earRadius, bottomRadius) }
        set { (earRadius, bottomRadius) = (newValue.first, newValue.second) }
    }

    func path(in rect: CGRect) -> Path {
        var path = outline(in: rect)
        path.closeSubpath()
        return path
    }

    /// The sides and the bottom without the top edge: the line the light's rim follows.
    func outline(in rect: CGRect) -> Path {
        let ear = max(0, min(earRadius, rect.width / 4, rect.height / 2))
        let left = rect.minX + ear, right = rect.maxX - ear
        let radius = max(0, min(bottomRadius, (right - left) / 2, rect.height - ear))
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addArc(tangent1End: CGPoint(x: left, y: rect.minY), tangent2End: CGPoint(x: left, y: rect.maxY), radius: ear)
        path.addArc(tangent1End: CGPoint(x: left, y: rect.maxY), tangent2End: CGPoint(x: right, y: rect.maxY), radius: radius)
        path.addArc(tangent1End: CGPoint(x: right, y: rect.maxY), tangent2End: CGPoint(x: right, y: rect.minY), radius: radius)
        path.addArc(tangent1End: CGPoint(x: right, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.minY), radius: ear)
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        return path
    }
}
