#if os(macOS)
import BoomModels
import SwiftUI

/// The sizes `TallCard` and `TallCardRow` share.
public enum TallCardLayout {
    public static let spacing: CGFloat = 16
    public static let radius: CGFloat = 12
    static let panelHeight: CGFloat = 86
    static let captionHeight: CGFloat = 18
    static let captionGap: CGFloat = 8
    /// The width a card aims for; the row rounds to whole cards around it.
    static let idealWidth: CGFloat = 230

    /// How many whole cards fill a row of this width: three in a small window, five on a full screen.
    public static func count(in width: CGFloat) -> Int {
        let room = width - BoomMetrics.margin * 2
        return max(2, Int((room / idealWidth).rounded()))
    }

    /// The card's width when `count(in:)` cards share the row.
    public static func cardWidth(in width: CGFloat) -> CGFloat {
        let count = CGFloat(count(in: width))
        let room = width - BoomMetrics.margin * 2
        return max(160, ((room - spacing * (count - 1)) / count).rounded(.down))
    }

    /// How far below the card's top its cover starts: the caption and its gap.
    public static let coverTop: CGFloat = captionHeight + captionGap

    /// The card's whole height, caption included.
    public static func height(width: CGFloat) -> CGFloat {
        captionHeight + captionGap + width + panelHeight
    }
}

/// A large card in the way Apple Music opens its Home: a small caption that says why the card is there, the cover
/// large, and under it a panel in the cover's own colour with the title and a line about it. Only the look: the
/// caller wraps it in its own button or link and says what hovering shows.
public struct TallCard<Cover: View>: View {
    private let caption: String
    private let title: String
    private let subtitle: String
    private let tint: Artwork
    private let width: CGFloat
    private let isHovered: Bool
    private let cover: Cover

    @Environment(\.displayScale) private var displayScale
    @State private var panel: Color?

    /// - Parameters:
    ///   - tint: The picture the panel takes its colour from (usually the cover's).
    ///   - cover: Drawn square, `width` on each side.
    public init(
        caption: String, title: String, subtitle: String, tint: Artwork, width: CGFloat, isHovered: Bool,
        @ViewBuilder cover: () -> Cover
    ) {
        self.caption = caption
        self.title = title
        self.subtitle = subtitle
        self.tint = tint
        self.width = width
        self.isHovered = isHovered
        self.cover = cover()
    }

    /// The same address `ArtworkView` asks for at this size, so the colour comes from the picture already fetched.
    private var tintURL: URL? {
        tint.url(pixelWidth: Int((max(width, width * tint.aspectRatio) * displayScale).rounded(.up)))
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: TallCardLayout.captionGap) {
            Text(caption)
                .font(.system(.subheadline, weight: .semibold))
                .foregroundStyle(BoomColor.textSecondary)
                .lineLimit(1)
                .frame(height: TallCardLayout.captionHeight, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                cover
                    .frame(width: width, height: width)
                    .clipped()
                    .overlay { if isHovered { Color.black.opacity(0.2) } }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(.headline, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(BoomFont.itemSubtitle)
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(2)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(width: width, height: TallCardLayout.panelHeight, alignment: .topLeading)
                .background(panel ?? BoomColor.surfaceRaised)
            }
            .clipShape(RoundedRectangle(cornerRadius: TallCardLayout.radius, style: .continuous))
        }
        .frame(width: width, alignment: .leading)
        .task(id: tintURL) {
            guard let url = tintURL else { return }
            if let hit = ImagePipeline.shared.cached(url) {
                panel = Self.panelColor(of: hit)
            } else if let loaded = try? await ImagePipeline.shared.image(for: url), !Task.isCancelled {
                let color = Self.panelColor(of: loaded)
                withAnimation(.easeOut(duration: 0.3)) { panel = color }
            }
        }
    }

    /// The cover's main colour, deep enough for white text: its most vivid hue, darkened, or for a grey cover its
    /// overall tone.
    static func panelColor(of image: PlatformImage) -> Color {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return BoomColor.surfaceRaised }
        let palette = CoverPalette.extract(from: cgImage)
        guard !palette.isFallback, let main = palette.colors.first else {
            return ImagePipeline.shared.backdropColor(of: image)
        }
        let saturation = CoverPalette.Swatch.hsv(main.red, main.green, main.blue).saturation
        return Color(hue: main.hue / 360, saturation: min(max(saturation, 0.45), 0.75), brightness: 0.36)
    }
}

/// A grey `TallCard` of the same size, for while the cards load.
public struct TallCardPlaceholder: View {
    private let width: CGFloat

    public init(width: CGFloat) {
        self.width = width
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: TallCardLayout.captionGap) {
            SkeletonBox(width: width * 0.45, height: 12)
                .frame(height: TallCardLayout.captionHeight)
            VStack(spacing: 0) {
                BoomColor.surfaceRaised.frame(width: width, height: width)
                BoomColor.surface.frame(width: width, height: TallCardLayout.panelHeight)
            }
            .clipShape(RoundedRectangle(cornerRadius: TallCardLayout.radius, style: .continuous))
        }
        .shimmering()
        .accessibilityHidden(true)
    }
}

/// Whole `TallCard`s across the window that scroll sideways a page at a time with the round arrows the other shelves
/// have. The content gets the card's width and how many cards show at once.
public struct TallCardRow<Content: View>: View {
    private let content: (_ cardWidth: CGFloat, _ visible: Int) -> Content
    @State private var width: CGFloat = 900

    public init(@ViewBuilder content: @escaping (_ cardWidth: CGFloat, _ visible: Int) -> Content) {
        self.content = content
    }

    public var body: some View {
        let card = TallCardLayout.cardWidth(in: width)
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: TallCardLayout.spacing) {
                content(card, TallCardLayout.count(in: width))
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, BoomMetrics.margin, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        .scrollIndicators(.hidden)
        .frame(height: TallCardLayout.height(width: card))
        .pagedByArrows()
        .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded() } action: { new in
            // Never animated: an animated width would size the covers afresh on every frame.
            withTransaction(Transaction(animation: nil)) { width = new }
        }
    }
}

/// The round Play button that shows over a card's cover while the pointer is on it.
public struct CoverPlayButton: View {
    private let title: String
    private let action: () -> Void

    public init(title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: "play.fill")
                .font(.system(size: 15, weight: .bold))
                .frame(width: 26, height: 26)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .padding(10)
        .help("Play")
        .accessibilityLabel("Play \(title)")
    }
}
#endif
