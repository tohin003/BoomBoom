import SwiftUI

extension View {
    /// How every control answers a press: smaller and dimmer in the very next frame, then easing back once let go.
    /// Easing in as well would show a quick click only when it is over.
    public func answersPress(_ isPressed: Bool, scale: CGFloat = 0.97, dimmed: Double = 0.7) -> some View {
        scaleEffect(isPressed ? scale : 1)
            .opacity(isPressed ? dimmed : 1)
            .animation(isPressed ? nil : .easeOut(duration: 0.15), value: isPressed)
    }

    /// On the Mac, a little lighter while the pointer is over it. Nothing on the iPhone.
    public func lightensUnderPointer() -> some View {
        #if os(macOS)
        modifier(PointerLight())
        #else
        self
        #endif
    }
}

#if os(macOS)
private struct PointerLight: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .brightness(isHovered && isEnabled ? 0.08 : 0)
            .onPointerOver { isHovered = $0 }
    }
}
#endif

/// A control whose label draws it whole: a chip, a round button, a tile, a line of text.
public struct PressButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .lightensUnderPointer()
            .answersPress(configuration.isPressed)
    }
}

/// A quiet grey pill: "Retry", "Subscribe".
public struct OutlinePillButtonStyle: ButtonStyle {
    private let isCompact: Bool

    /// - Parameter isCompact: The small variant, for the end of a row.
    public init(isCompact: Bool = false) {
        self.isCompact = isCompact
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(isCompact ? BoomFont.caption.weight(.semibold) : BoomFont.button)
            .foregroundStyle(BoomColor.textPrimary)
            .padding(.horizontal, isCompact ? 12 : 18)
            .frame(minHeight: isCompact ? BoomMetrics.compactPillHeight : BoomMetrics.pillHeight)
            .background(BoomColor.chip, in: Capsule())
            .frame(minHeight: BoomMetrics.minimumTarget)
            .contentShape(Rectangle())
            .lightensUnderPointer()
            .answersPress(configuration.isPressed)
    }
}

/// A white pill with black text and an optional glyph: "Play" on a top result.
public struct FilledPillButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(BoomFont.button)
            .foregroundStyle(Color.black)
            .padding(.horizontal, 18)
            .frame(minHeight: BoomMetrics.pillHeight)
            .background(Color.white, in: Capsule())
            .frame(minHeight: BoomMetrics.minimumTarget)
            .contentShape(Rectangle())
            .lightensUnderPointer()
            .answersPress(configuration.isPressed)
    }
}

/// A translucent grey pill: secondary actions over pictures ("Shuffle", "Radio" on an artist).
public struct TonalPillButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(BoomFont.button)
            .foregroundStyle(BoomColor.textPrimary)
            .padding(.horizontal, 18)
            .frame(minHeight: BoomMetrics.pillHeight)
            .background(Color.white.opacity(0.15), in: Capsule())
            .frame(minHeight: BoomMetrics.minimumTarget)
            .contentShape(Rectangle())
            .lightensUnderPointer()
            .answersPress(configuration.isPressed)
    }
}

#if os(macOS)
/// A round glyph over a picture or a shelf's end, there while the pointer is: Play on a card, a shelf's arrows. Drawn,
/// not Liquid Glass: each glass circle took 20 to 30 ms to make, as often as the pointer came over another card.
struct CoverGlyphButtonStyle: ButtonStyle {
    var diameter: CGFloat = 34

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: diameter * 0.4, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: diameter, height: diameter)
            .background(Color(white: configuration.isPressed ? 0.32 : 0.16, opacity: 0.92), in: Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
            .contentShape(Circle())
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
    }
}
#endif

/// The big round Play button of album, playlist and artist pages: a yellow circle with a black glyph.
public struct AccentPlayButton: View {
    private let size: CGFloat
    private let systemImage: String
    private let label: String
    private let action: () -> Void

    public init(
        size: CGFloat = 64, systemImage: String = "play.fill", label: String = "Play", action: @escaping () -> Void
    ) {
        self.size = size
        self.systemImage = systemImage
        self.label = label
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size * 0.4, weight: .bold))
                .foregroundStyle(BoomColor.onAccent)
                .offset(x: systemImage.hasPrefix("play") ? size * 0.03 : 0)
                .frame(width: size, height: size)
                .background(BoomColor.accent, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(PressButtonStyle())
        .accessibilityLabel(label)
    }
}

/// A round icon button on a dark page: download, save, share, shuffle beside the Play button.
public struct CircleIconButton: View {
    private let systemImage: String
    private let label: String
    private let isActive: Bool
    private let action: () -> Void

    /// - Parameter isActive: Drawn in the accent ("saved", "liked").
    public init(_ systemImage: String, label: String, isActive: Bool = false, action: @escaping () -> Void) {
        self.systemImage = systemImage
        self.label = label
        self.isActive = isActive
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: BoomMetrics.iconButton * 9 / 22, weight: .medium))
                .foregroundStyle(isActive ? BoomColor.accent : BoomColor.textPrimary)
                .frame(width: BoomMetrics.iconButton, height: BoomMetrics.iconButton)
                .background(Color.white.opacity(0.1), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(PressButtonStyle())
        .accessibilityLabel(label)
    }
}
