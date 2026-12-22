import SwiftUI

// BoomBoom's look: near-black surfaces, white text, one accent (yellow). Owned by the lead: screens use these
// tokens and do not invent colours or sizes of their own. Ask the lead if a token is missing.

public enum BoomColor {
    /// The app's background.
    public static let background = Color(hex: 0x030303)
    /// Cards, sheets, the mini player and the tab bar.
    public static let surface = Color(hex: 0x121212)
    /// Things raised above a surface: menus, pressed rows, text fields.
    public static let surfaceRaised = Color(hex: 0x212121)
    /// The accent. Where a red would mark "this is the brand" or "this is active", BoomBoom is yellow.
    public static let accent = Color(hex: 0xFFD60A)
    /// A deeper yellow for gradients and pressed accents.
    public static let accentDeep = Color(hex: 0xFFB800)
    /// Text and glyphs on top of the accent.
    public static let onAccent = Color.black
    public static let textPrimary = Color.white
    public static let textSecondary = Color.white.opacity(0.7)
    public static let textTertiary = Color.white.opacity(0.5)
    public static let separator = Color.white.opacity(0.1)
    /// An unselected filter pill.
    public static let chip = Color.white.opacity(0.1)
    /// A selected filter pill (white with black text).
    public static let chipSelected = Color.white
    public static let destructive = Color(hex: 0xFF5A52)
}

// The text styles already take each platform's sizes (the Mac's body is 13 points, the iPhone's 17). Where the Mac's
// own apps use a different style for the same job, the Mac's line says so.
public enum BoomFont {
    #if os(macOS)
    public static let pageTitle = Font.system(.largeTitle, design: .default, weight: .bold)
    public static let shelfTitle = Font.system(.title2, design: .default, weight: .bold)
    public static let strapline = Font.system(.footnote, design: .default, weight: .regular)
    public static let itemTitle = Font.system(.body, design: .default, weight: .regular)
    public static let cardTitle = Font.system(.body, design: .default, weight: .regular)
    public static let itemSubtitle = Font.system(.callout, design: .default, weight: .regular)
    public static let button = Font.system(.body, design: .default, weight: .semibold)
    #else
    /// Page titles ("Library", an album's name).
    public static let pageTitle = Font.system(.title, design: .default, weight: .bold)
    /// Shelf headers ("Quick picks").
    public static let shelfTitle = Font.system(.title2, design: .default, weight: .bold)
    /// The small line above a shelf header.
    public static let strapline = Font.system(.footnote, design: .default, weight: .regular)
    /// A row's first line.
    public static let itemTitle = Font.system(.body, design: .default, weight: .regular)
    /// A card's first line.
    public static let cardTitle = Font.system(.subheadline, design: .default, weight: .regular)
    /// A row's or card's second line.
    public static let itemSubtitle = Font.system(.subheadline, design: .default, weight: .regular)
    public static let button = Font.system(.subheadline, design: .default, weight: .semibold)
    #endif
    public static let caption = Font.system(.caption, design: .default, weight: .regular)
    /// Times next to the scrubber.
    public static let time = Font.system(.caption, design: .default, weight: .regular).monospacedDigit()
}

public enum BoomMetrics {
    #if os(macOS)
    // A Mac window is read from closer, with a pointer: denser lists, smaller covers in rows, controls of the Mac's
    // own heights. Top picks and the full Now Playing set their own, larger sizes.
    public static let margin: CGFloat = 20
    public static let coverRadius: CGFloat = 6
    public static let cardRadius: CGFloat = 8
    public static let rowCover: CGFloat = 40
    public static let rowHeight: CGFloat = 48
    public static let cardCover: CGFloat = 160
    public static let rowSpacing: CGFloat = 10
    public static let shelfSpacing: CGFloat = 28
    public static let minimumTarget: CGFloat = 28
    public static let pillHeight: CGFloat = 28
    public static let compactPillHeight: CGFloat = 24
    public static let chipHeight: CGFloat = 28
    public static let iconButton: CGFloat = 32
    #else
    /// The gap between the screen's edge and content: the system's own, so content lines up with its titles.
    public static let margin: CGFloat = MainActor.assumeIsolated {
        let scene = UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first
        return (scene?.screen.bounds.width ?? 402) < 414 ? 16 : 20
    }
    /// Corner radius of covers.
    public static let coverRadius: CGFloat = 6
    /// Corner radius of cards, sheets' inner boxes and large covers.
    public static let cardRadius: CGFloat = 10
    /// A row's cover.
    public static let rowCover: CGFloat = 48
    /// The least height of a row.
    public static let rowHeight: CGFloat = 60
    /// A carousel card's cover.
    public static let cardCover: CGFloat = 160
    public static let rowSpacing: CGFloat = 12
    public static let shelfSpacing: CGFloat = 32
    /// The least a tappable thing may measure.
    public static let minimumTarget: CGFloat = 44
    /// A pill button's height ("Play", "Shuffle", "Retry"), and the small header variant's ("More").
    public static let pillHeight: CGFloat = 36
    public static let compactPillHeight: CGFloat = 30
    /// A filter pill's height.
    public static let chipHeight: CGFloat = 34
    /// A round icon button's diameter (download, shuffle beside Play).
    public static let iconButton: CGFloat = 44
    #endif
}

extension Color {
    /// A colour from 0xRRGGBB.
    public init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity)
    }
}

/// Seconds as "3:45" or "1:02:03".
public func boomTime(_ seconds: TimeInterval) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let total = Int(seconds.rounded(.down))
    let hours = total / 3600, minutes = (total % 3600) / 60, rest = total % 60
    return hours > 0
        ? String(format: "%d:%02d:%02d", hours, minutes, rest)
        : String(format: "%d:%02d", minutes, rest)
}
