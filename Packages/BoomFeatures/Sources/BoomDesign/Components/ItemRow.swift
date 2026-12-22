import BoomModels
import BoomPlayer
import SwiftUI

/// What sits at the front of a row.
public enum RowLeading: Equatable, Sendable {
    /// The item's cover (round for artists, wide for videos).
    case cover
    /// A chart position before the cover.
    case rank(Int)
    /// An album track's number, without a cover.
    case trackNumber(Int)
}

/// One line of a list: a song, an album, an artist or a playlist.
///
/// Tapping follows `ItemActions.tap(_:context:)` unless `onTap` is given. Long press and the trailing ellipsis show
/// `ItemMenu`. While the row's song is the player's current one, the title turns accent and bars move over the cover.
public struct ItemRow: View {
    private let item: MusicItem
    private let leading: RowLeading
    private let context: PlayContext
    private let showsMore: Bool
    private let showsKind: Bool
    private let showsSeparator: Bool
    private let onTap: (() -> Void)?

    @Environment(AppServices.self) private var services
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.boomNavigator) private var navigator
    @Environment(\.boomRowInset) private var inset
    @State private var likeOverride: LikeStatus?
    @State private var isHovered = false

    /// - Parameters:
    ///   - leading: Cover, chart rank, or album track number.
    ///   - context: How a song plays when tapped: alone with its radio, or as part of a list.
    ///   - showsMore: The trailing ellipsis menu.
    ///   - showsKind: Starts a song's second line with "Song" or "Video". Lists of one kind (charts, playlists)
    ///     leave it out to make room for the artist and plays.
    ///   - showsSeparator: A hairline under the row, from its text on, for rows stacked outside a `List` (a list
    ///     draws its own). The last row has none.
    ///   - onTap: Replaces the standard tap.
    public init(
        _ item: MusicItem, leading: RowLeading = .cover, context: PlayContext = .single, showsMore: Bool = true,
        showsKind: Bool = true, showsSeparator: Bool = false, onTap: (() -> Void)? = nil
    ) {
        self.item = item
        self.leading = leading
        self.context = context
        self.showsMore = showsMore
        self.showsKind = showsKind
        self.showsSeparator = showsSeparator
        self.onTap = onTap
    }

    private var song: Song? { item.song }

    private var lines: Int { textSize.isAccessibilitySize ? 2 : 1 }

    private var isAvailable: Bool { song?.isAvailable ?? true }

    /// On the Mac, while the pointer is over a song's row: its cover (or number) shows the play glyph, as a click
    /// plays it. Never on the iPhone, where nothing hovers.
    private var showsPlayHint: Bool {
        isHovered && song != nil && isAvailable
    }

    private var isMenuReachable: Bool {
        #if os(macOS)
        isHovered
        #else
        true
        #endif
    }

    public var body: some View {
        let isCurrent = services.player.isPlayingFrom(item)
        HStack(spacing: BoomMetrics.rowSpacing) {
            Button {
                if let onTap {
                    onTap()
                } else {
                    ItemActions(services: services, navigator: navigator).tap(item, context: context)
                }
            } label: {
                HStack(spacing: BoomMetrics.rowSpacing) {
                    leadingView(isCurrent: isCurrent)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(item.title)
                                .font(BoomFont.itemTitle)
                                .foregroundStyle(isCurrent ? BoomColor.accent : BoomColor.textPrimary)
                                .lineLimit(lines == 1 ? 1 : 3)
                            if item.isExplicit { ExplicitBadge() }
                        }
                        let download = downloadState
                        let isSaved = song.map { services.playlists.isSaved($0.videoId) } ?? false
                        if !secondLine.isEmpty || download != nil || isSaved {
                            HStack(spacing: 5) {
                                if !secondLine.isEmpty {
                                    Text(secondLine)
                                        .font(BoomFont.itemSubtitle)
                                        .foregroundStyle(BoomColor.textSecondary)
                                        .lineLimit(lines)
                                }
                                DownloadBadge(download)
                                PlaylistBadge(isSaved)
                            }
                        }
                    }
                    .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                    Spacer(minLength: 0)
                    if case .trackNumber = leading, let duration = song?.duration {
                        Text(boomTime(duration))
                            .font(BoomFont.time)
                            .foregroundStyle(BoomColor.textSecondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(RowButtonStyle())
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isCurrent ? [.isSelected] : [])
            .accessibilityHint(song == nil ? "Opens" : "Plays")
            .accessibilityIdentifier("row.\(item.accessibilityKind)")

            if showsMore {
                ItemMoreButton(item, likeOverride: $likeOverride, isReachable: isMenuReachable)
                    .padding(.trailing, -(BoomMetrics.minimumTarget - 20) / 2)
            }
        }
        .padding(.horizontal, inset)
        .padding(.vertical, 4)
        .frame(minHeight: BoomMetrics.rowHeight)
        .overlay(alignment: .bottom) {
            if showsSeparator {
                Hairline()
                    .padding(.leading, inset + leadingWidth + BoomMetrics.rowSpacing)
                    .padding(.trailing, inset)
            }
        }
        .hoverHighlight(inset: max(0, inset - 8))
        #if os(macOS)
        .onPointerOver { isHovered = $0 }
        #endif
        .opacity(isAvailable ? 1 : 0.4)
        .itemContextMenu(item, likeOverride: $likeOverride)
    }

    private var coverWidth: CGFloat {
        item.isVideo ? BoomMetrics.rowCover * 16 / 9 : BoomMetrics.rowCover
    }

    /// Where the text starts, for the separator.
    private var leadingWidth: CGFloat {
        switch leading {
        case .cover: coverWidth
        case .rank: Self.numberWidth + BoomMetrics.rowSpacing + coverWidth
        case .trackNumber: Self.numberWidth
        }
    }

    private static let numberWidth: CGFloat = 28

    @ViewBuilder
    private func leadingView(isCurrent: Bool) -> some View {
        switch leading {
        case .cover:
            cover(isCurrent: isCurrent)
        case .rank(let rank):
            Text("\(rank)")
                .font(.system(.headline, weight: .semibold).monospacedDigit())
                .foregroundStyle(BoomColor.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(width: Self.numberWidth)
            cover(isCurrent: isCurrent)
        case .trackNumber(let number):
            ZStack {
                if isCurrent {
                    NowPlayingBars(isAnimating: services.player.isPlayingOrAboutTo, color: BoomColor.accent)
                        .frame(width: 16, height: 14)
                } else if showsPlayHint {
                    PlayHintGlyph(color: BoomColor.textPrimary)
                } else {
                    Text("\(number)")
                        .font(BoomFont.itemSubtitle.monospacedDigit())
                        .foregroundStyle(BoomColor.textSecondary)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .frame(width: Self.numberWidth, height: 44)
        }
    }

    private func cover(isCurrent: Bool) -> some View {
        ArtworkView(item.artwork, width: coverWidth, height: BoomMetrics.rowCover, isCircle: item.isArtist)
            .overlay {
                if isCurrent {
                    NowPlayingVeil(barWidth: 18)
                } else if showsPlayHint {
                    ZStack {
                        Color.black.opacity(0.45)
                        PlayHintGlyph(color: .white)
                    }
                }
            }
            .coverEdge(cornerRadius: BoomMetrics.coverRadius, isCircle: item.isArtist)
    }

    /// Where the song's download stands, or the album's or playlist's as a whole; nil when never asked for.
    private var downloadState: DownloadItem.State? {
        switch item {
        case .song(let song): services.downloads.state(of: song.videoId)
        case .album(let album): services.downloads.collectionState(album.id)
        case .playlist(let playlist): services.downloads.collectionState(playlist.id)
        case .artist: nil
        }
    }

    /// "Song • Artist • 3:45": the item's own line, then plays or the length where known.
    private var secondLine: String {
        guard let song else { return item.secondLine(showsKind: showsKind) }
        if case .trackNumber = leading {
            return [song.artistLine, song.playsText ?? ""].filter { !$0.isEmpty }.joined(separator: " • ")
        }
        let extra = song.playsText ?? song.duration.map(boomTime) ?? ""
        let first = item.secondLine(showsKind: showsKind)
        return [first, extra].filter { !$0.isEmpty }.joined(separator: " • ")
    }
}

/// The thin line between two rows stacked outside a `List`.
public struct Hairline: View {
    public init() {}

    public var body: some View {
        Color.white.opacity(0.16).frame(height: 0.5)
    }
}

extension MusicItem {
    /// "song", "album", "artist" or "playlist": the end of a row's or card's accessibility identifier, so UI tests
    /// can find "a song row" without knowing any title.
    var accessibilityKind: String {
        switch self {
        case .song: "song"
        case .album: "album"
        case .artist: "artist"
        case .playlist: "playlist"
        }
    }
}

/// `ItemRow` for a song.
public struct SongRow: View {
    private let song: Song
    private let leading: RowLeading
    private let context: PlayContext
    private let showsMore: Bool
    private let showsKind: Bool
    private let onTap: (() -> Void)?

    public init(
        _ song: Song, leading: RowLeading = .cover, context: PlayContext = .single, showsMore: Bool = true,
        showsKind: Bool = true, onTap: (() -> Void)? = nil
    ) {
        self.song = song
        self.leading = leading
        self.context = context
        self.showsMore = showsMore
        self.showsKind = showsKind
        self.onTap = onTap
    }

    public var body: some View {
        ItemRow(
            .song(song), leading: leading, context: context, showsMore: showsMore, showsKind: showsKind,
            onTap: onTap)
    }
}

/// The small "E" next to an explicit title.
public struct ExplicitBadge: View {
    public init() {}

    public var body: some View {
        Image(systemName: "e.square.fill")
            .font(BoomFont.caption)
            // At the largest text sizes the title needs the room more.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .foregroundStyle(BoomColor.textSecondary)
            .accessibilityLabel("Explicit")
    }
}

/// The play glyph a Mac row shows over its cover while the pointer is over it.
public struct PlayHintGlyph: View {
    private let color: Color

    public init(color: Color = .white) {
        self.color = color
    }

    public var body: some View {
        Image(systemName: "play.fill")
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(color)
            .accessibilityHidden(true)
    }
}

/// Rows darken a little while pressed, like the genre's lists.
public struct RowButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                if configuration.isPressed {
                    BoomColor.surfaceRaised.opacity(0.6)
                        .padding(.horizontal, -BoomMetrics.margin)
                        .padding(.vertical, -4)
                }
            }
    }
}
