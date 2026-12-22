import AppKit

/// Where the light hangs: along the top edge of one screen, round its notch when it has one. Global screen
/// coordinates, origin at the bottom left.
struct LightPlace: Equatable {
    let screen: CGRect
    /// Nil on a screen without one: the light then hangs from the middle of the edge.
    let notch: NotchGeometry?

    /// How far below the notch, or below the screen's edge, the light's window goes.
    static let depth: CGFloat = 86
    /// How wide the light's deepest part is where there is no notch: about as wide as one.
    static let middleWidth: CGFloat = 190

    /// The screen with a notch, otherwise the one with the menu bar.
    @MainActor static func current() -> LightPlace? {
        if let notch = NotchGeometry.current() { return LightPlace(screen: notch.screen, notch: notch) }
        return NSScreen.screens.first.map { LightPlace(screen: $0.frame, notch: nil) }
    }

    /// The light's window: the screen's whole width, on whole points as AppKit puts windows.
    var lightFrame: CGRect {
        let height = (notch?.notch.height ?? 0) + Self.depth
        return CGRect(x: screen.minX, y: screen.maxY - height, width: screen.width, height: height).integral
    }

    /// The notch inside the light's window, from the window's top left corner down (it may sit on a half point);
    /// without one, its width in the middle of the edge and no height.
    var middle: CGRect {
        guard let notch = notch?.notch else {
            return CGRect(x: (lightFrame.width - Self.middleWidth) / 2, y: 0, width: Self.middleWidth, height: 0)
        }
        return CGRect(x: notch.minX - lightFrame.minX, y: 0, width: notch.width, height: notch.height)
    }
}
