import BoomModels
import SwiftUI

/// The sizes `TallCard` and `TallCardRow` share.
public enum TallCardLayout {
    #if os(macOS)
    /// The page's margin, so that the card after the last whole one stays out of sight.
    public static let spacing: CGFloat = BoomMetrics.margin
    /// The width a card aims for; the row rounds to whole cards around it.
    static let idealWidth: CGFloat = 230
    #else
    public static let spacing: CGFloat = 12
    #endif
    public static let radius: CGFloat = 12
    static let captionGap: CGFloat = 8
    #if os(macOS)
    /// How far below the card's top its cover starts: a line of the caption (the Mac's text has one size) and the gap.
    public static let coverTop: CGFloat = 14 + captionGap
    #endif

    /// How many whole cards fill a row of this width: three in a small window, five on a full screen. On the iPhone
    /// one, and part of the next.
    public static func count(in width: CGFloat) -> Int {
        #if os(macOS)
        max(2, Int(((width - BoomMetrics.margin * 2) / idealWidth).rounded()))
        #else
        2
        #endif
    }

    /// The card's width in a row of this width.
    public static func cardWidth(in width: CGFloat, textSize: DynamicTypeSize = .large) -> CGFloat {
        #if os(macOS)
        let count = CGFloat(count(in: width))
        let room = width - BoomMetrics.margin * 2
        return max(160, ((room - spacing * (count - 1)) / count).rounded(.down))
        #else
        min(300, (width * (textSize.isAccessibilitySize ? 0.8 : 0.62)).rounded())
        #endif
    }

    /// Between two cards. Covers are whole points; on the Mac the points left over go here, or the next card would
    /// show at the edge.
    static func gap(in width: CGFloat, card: CGFloat) -> CGFloat {
        #if os(macOS)
        let count = CGFloat(count(in: width))
        return max(spacing, (width - BoomMetrics.margin * 2 - card * count) / (count - 1))
        #else
        spacing
        #endif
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
    private let isPlaying: Bool
    private let cover: Cover

    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var panel: Color?

    /// - Parameters:
    ///   - tint: The picture the panel takes its colour from (usually the cover's).
    ///   - cover: Drawn square, `width` on each side.
    public init(
        caption: String, title: String, subtitle: String, tint: Artwork, width: CGFloat, isHovered: Bool = false,
        isPlaying: Bool = false, @ViewBuilder cover: () -> Cover
    ) {
        self.caption = caption
        self.title = title
        self.subtitle = subtitle
        self.tint = tint
        self.width = width
        self.isHovered = isHovered
        self.isPlaying = isPlaying
        self.cover = cover()
    }

    /// The same address `ArtworkView` asks for at this size, so the colour comes from the picture already fetched.
    private var tintURL: URL? {
        tint.url(pixelWidth: Int((max(width, width * tint.aspectRatio) * displayScale).rounded(.up)))
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: TallCardLayout.captionGap) {
            Text(caption)
                .font(.system(.subheadline, weight: .regular))
                .foregroundStyle(BoomColor.textSecondary)
                .lineLimit(1)
            VStack(alignment: .leading, spacing: 0) {
                cover
                    .frame(width: width, height: width)
                    .clipped()
                    .overlay {
                        if isPlaying {
                            NowPlayingVeil(barWidth: 34)
                        } else if isHovered {
                            Color.black.opacity(0.2)
                        }
                    }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(.headline, weight: .semibold))
                        .foregroundStyle(isPlaying ? BoomColor.accent : .white)
                        // Room for both lines on every card, so all are of one height.
                        .lineLimit(textSize.isAccessibilitySize ? 2 : 1, reservesSpace: true)
                    Text(subtitle)
                        .font(BoomFont.itemSubtitle)
                        .foregroundStyle(.white.opacity(0.8))
                        .lineLimit(1)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(width: width, alignment: .topLeading)
                .background(panel ?? BoomColor.surfaceRaised)
            }
            .coverEdge(cornerRadius: TallCardLayout.radius)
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

    /// The cover's main colour, deep enough for white text: its largest hue, darkened, or for a grey cover its
    /// overall tone.
    static func panelColor(of image: PlatformImage) -> Color {
        #if canImport(UIKit)
        let picture = image.cgImage
        #else
        let picture = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #endif
        guard let cgImage = picture else { return BoomColor.surfaceRaised }
        let palette = CoverPalette.extract(from: cgImage)
        guard !palette.isFallback, let main = palette.colors.first(where: { !$0.isNeutral }) else {
            return ImagePipeline.shared.backdropColor(of: image).mix(with: .black, by: 0.25)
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
        // The card itself, without words: its text sets the height, so nothing moves when the cards come.
        TallCard(caption: " ", title: " ", subtitle: " ", tint: .empty, width: width) { BoomColor.surfaceRaised }
            .overlay(alignment: .topLeading) { SkeletonBox(width: width * 0.45, height: 12).padding(.top, 3) }
            .shimmering()
            .accessibilityHidden(true)
    }
}

/// `TallCard`s that scroll sideways: whole ones across a Mac window, with the round arrows the other shelves have; one
/// and part of the next on the iPhone. The content gets the card's width and how many cards show at once.
public struct TallCardRow<Content: View>: View {
    private let content: (_ cardWidth: CGFloat, _ visible: Int) -> Content
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var measured: CGFloat = 400
    #if os(macOS)
    @Environment(\.shelfRoom) private var room
    private var width: CGFloat { room?.cards ?? measured }
    #else
    private var width: CGFloat { measured }
    #endif

    public init(@ViewBuilder content: @escaping (_ cardWidth: CGFloat, _ visible: Int) -> Content) {
        self.content = content
    }

    public var body: some View {
        let card = TallCardLayout.cardWidth(in: width, textSize: textSize)
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: TallCardLayout.gap(in: width, card: card)) {
                content(card, TallCardLayout.count(in: width))
            }
            .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .settlesOnCards()
        #if os(macOS)
        .measuresShelf($measured)
        #else
        .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded() } action: { new in
            // Never animated: an animated width would size the covers afresh on every frame.
            withTransaction(Transaction(animation: nil)) { measured = new }
        }
        #endif
    }
}

#if os(macOS)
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
        }
        .buttonStyle(CoverGlyphButtonStyle(diameter: 38))
        .padding(10)
        .help("Play")
        .accessibilityLabel("Play \(title)")
    }
}
#endif
