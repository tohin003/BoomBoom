import BoomModels
import BoomPlayer
import SwiftUI

/// A carousel card: a cover (square, wide for videos, round for artists) over its title (two lines for a long one) and
/// one more line. Tapping follows `ItemActions.tap(_:context:)`; long press shows `ItemMenu`.
public struct ItemCard: View {
    private let item: MusicItem
    private let width: CGFloat
    private let context: PlayContext
    private let showsKind: Bool

    @Environment(AppServices.self) private var services
    @Environment(\.boomNavigator) private var navigator
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var likeOverride: LikeStatus?
    @State private var isHovered = false

    /// - Parameters:
    ///   - width: The cover's width for square items; videos get 16:9 of the same height. Defaults to
    ///     `BoomMetrics.cardCover`.
    ///   - showsKind: Starts the second line with "Song", "Album"…; left out where all cards are of one kind.
    public init(
        _ item: MusicItem, width: CGFloat = BoomMetrics.cardCover, context: PlayContext = .single, showsKind: Bool = true
    ) {
        self.item = item
        self.width = width
        self.context = context
        self.showsKind = showsKind
    }

    /// The card's full width for a given cover size, so carousels can size their pages.
    public static func cardWidth(for item: MusicItem, cover: CGFloat = BoomMetrics.cardCover) -> CGFloat {
        item.isVideo ? (cover * 16 / 9).rounded() : cover
    }

    public var body: some View {
        let coverWidth = Self.cardWidth(for: item, cover: width)
        let isCurrent = services.player.isPlayingFrom(item)
        Button {
            ItemActions(services: services, navigator: navigator).tap(item, context: context)
        } label: {
            VStack(alignment: item.isArtist ? .center : .leading, spacing: 8) {
                ArtworkView(
                    item.artwork, width: coverWidth, height: width,
                    cornerRadius: BoomMetrics.cardRadius, isCircle: item.isArtist
                )
                .overlay {
                    if isCurrent {
                        NowPlayingVeil(barWidth: 26)
                    } else if isHovered {
                        Color.black.opacity(0.2)
                    }
                }
                .coverEdge(cornerRadius: BoomMetrics.cardRadius, isCircle: item.isArtist)
                VStack(alignment: item.isArtist ? .center : .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(item.title)
                            .font(BoomFont.cardTitle)
                            .foregroundStyle(isCurrent ? BoomColor.accent : BoomColor.textPrimary)
                            .lineLimit(textSize.isAccessibilitySize ? 3 : 2)
                            .fixedSize(horizontal: false, vertical: true)
                        if item.isExplicit { ExplicitBadge() }
                    }
                    HStack(spacing: 5) {
                        Text(item.secondLine(showsKind: showsKind && !item.isArtist))
                            .font(BoomFont.itemSubtitle)
                            .foregroundStyle(BoomColor.textSecondary)
                            .lineLimit(1)
                        marks
                    }
                }
                .multilineTextAlignment(item.isArtist ? .center : .leading)
                .frame(width: coverWidth, alignment: item.isArtist ? .center : .leading)
            }
            .frame(width: coverWidth, alignment: .top)
            .contentShape(Rectangle())
        }
        .buttonStyle(CardButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(item.song == nil ? "Opens" : "Plays")
        .accessibilityIdentifier("card.\(item.accessibilityKind)")
        #if os(macOS)
        .overlay(alignment: .topLeading) {
            if isHovered, !isCurrent, !item.isArtist {
                hoverPlayButton
                    .frame(width: coverWidth, height: width, alignment: .bottomLeading)
            }
        }
        .onPointerOver { isHovered = $0 }
        #endif
        .itemContextMenu(item, likeOverride: $likeOverride)
    }

    #if os(macOS)
    /// Plays the item without opening it: a song as a tap would, an album or a playlist from its first song.
    private var hoverPlayButton: some View {
        Button {
            let actions = ItemActions(services: services, navigator: navigator)
            if item.song != nil { actions.tap(item, context: context) } else { actions.play(item) }
        } label: {
            Image(systemName: "play.fill")
        }
        .buttonStyle(CoverGlyphButtonStyle())
        .padding(8)
        .help("Play")
        .accessibilityLabel("Play \(item.title)")
    }
    #endif

    @ViewBuilder
    private var marks: some View {
        switch item {
        case .song(let song): SongMarks(song.videoId, size: 12)
        case .album(let album): DownloadBadge(services.downloads.collectionState(album.id), size: 12)
        case .playlist(let playlist): DownloadBadge(services.downloads.collectionState(playlist.id), size: 12)
        case .artist: EmptyView()
        }
    }
}

extension View {
    /// Cuts a cover and what lies over it to the cover's shape, and gives it a hairline inside its edge, so a dark one
    /// still ends somewhere.
    func coverEdge(cornerRadius: CGFloat, isCircle: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: isCircle ? 1000 : cornerRadius, style: isCircle ? .circular : .continuous)
        return clipShape(shape).overlay(shape.strokeBorder(.white.opacity(0.08), lineWidth: 0.5))
    }
}

/// Cards shrink a touch while pressed.
public struct CardButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .answersPress(configuration.isPressed, dimmed: 0.85)
    }
}
