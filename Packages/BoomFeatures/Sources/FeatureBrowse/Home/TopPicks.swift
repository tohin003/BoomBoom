import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

/// One card of the Mac Home's "Top picks".
struct TopPick: Identifiable, Equatable {
    enum Content: Equatable {
        /// The listener's own most played songs (the first few, for the cover): opens My Top 100.
        case mostPlayed([Song])
        /// The leading item of one of the service's shelves.
        case item(MusicItem)
    }

    /// The small line above the card: why it is there.
    let caption: String
    let content: Content
    let id: String
}

/// Chooses the "Top picks" cards, kept free of SwiftUI so it can be checked alone (`ListeningSelfCheck`).
enum TopPicks {
    static let limit = 8
    static let mostPlayedCaption = "Your most played"
    static let mostPlayedID = "boom.top"

    /// In order: the listener's most played when they have plays, then the first item of each of the feed's shelves,
    /// in the service's order, captioned with that shelf's title. An item already in the row gives way to the next one
    /// of its shelf; songs that cannot be played are passed over. At most `limit` cards.
    static func choose(feed: [Shelf], top: [Listen]) -> [TopPick] {
        var picks: [TopPick] = []
        if !top.isEmpty {
            picks.append(TopPick(caption: mostPlayedCaption, content: .mostPlayed(top.prefix(4).map(\.song)), id: mostPlayedID))
        }
        var seen = Set<String>()
        for shelf in feed where shelf.layout != .text && shelf.layout != .topResult && !shelf.title.isEmpty {
            guard picks.count < limit else { break }
            let lead = shelf.items.first { item in item.song?.isAvailable != false && !seen.contains(key(item)) }
            guard let lead else { continue }
            seen.insert(key(lead))
            picks.append(TopPick(caption: shelf.title, content: .item(lead), id: key(lead)))
        }
        return picks
    }

    /// A song is the same card whichever playlist entry it came as.
    private static func key(_ item: MusicItem) -> String {
        item.song.map { "song:" + $0.videoId } ?? item.id
    }
}

#if os(macOS)
/// The Mac Home's opening row: large cards chosen by `TopPicks`. The feed's first part often holds only two or three
/// shelves, so while the row is short it asks for the next part, as scrolling to the end would. Until the cards come,
/// grey cards of the same size hold their places; if the feed fails, only the listener's own card stays, and with no
/// plays the row is left out (the error below says why).
struct TopPicksSection: View {
    let feed: LoadState<Paged<[Shelf]>>
    /// Asks for the feed's next part.
    let loadMore: () -> Void

    @Environment(AppServices.self) private var services

    /// The cards take the grey ones' places by fading, nothing moves.
    private static let arrival = AnyTransition.opacity.animation(.easeOut(duration: 0.35))
    /// How many shelves the row may ask for before it settles for fewer cards.
    private static let shelvesToFill = 24

    var body: some View {
        let shelves = feed.value?.content ?? []
        let picks = TopPicks.choose(feed: shelves, top: services.listening.top)
        let more = feed.value?.more
        let canFill = picks.count < TopPicks.limit && shelves.count < Self.shelvesToFill
        // Still coming: the feed itself, or a part the row asked for (a failed part leaves the row as it is).
        let isFilling: Bool = switch more {
        case nil: feed == .loading
        case .ready, .loading: canFill
        case .failed, .end: false
        }
        if isFilling || !picks.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                ShelfHeader(title: DeviceText.title("Top picks"))
                TallCardRow { width, visible in
                    ForEach(picks) { pick in
                        TopPickCard(pick: pick, width: width)
                            .transition(Self.arrival)
                    }
                    if isFilling {
                        ForEach(0..<max(feed == .loading ? 1 : 0, visible - picks.count), id: \.self) { _ in
                            TallCardPlaceholder(width: width)
                                .transition(Self.arrival)
                        }
                    }
                }
            }
            .onChange(of: more, initial: true) {
                if canFill, case .ready = more { loadMore() }
            }
        }
    }
}

/// One Top picks card: a click does what a click on that item does anywhere else; the listener's own card opens
/// My Top 100. Hovering shows Play.
private struct TopPickCard: View {
    let pick: TopPick
    let width: CGFloat

    @Environment(AppServices.self) private var services
    @Environment(\.boomNavigator) private var navigator
    @State private var isHovered = false
    @State private var likeOverride: LikeStatus?

    private var actions: ItemActions { ItemActions(services: services, navigator: navigator) }

    var body: some View {
        switch pick.content {
        case .mostPlayed(let songs):
            NavigationLink(value: BrowseRoute.topSongs) {
                card(title: ListeningShelves.topTitle, subtitle: Self.artistLine(songs), tint: songs.first?.artwork ?? .empty) {
                    MostPlayedCover(songs: songs, side: width)
                }
            }
            .buttonStyle(CardButtonStyle())
            .accessibilityHint("Opens \(ListeningShelves.topTitle)")
            .hoverPlay(isHovered: $isHovered, side: width, title: ListeningShelves.topTitle) { playTop() }
        case .item(let item):
            Button {
                actions.tap(item)
            } label: {
                card(title: item.title, subtitle: item.subtitle, tint: item.artwork) {
                    ArtworkView(item.artwork, width: width, height: width, cornerRadius: 0)
                }
            }
            .buttonStyle(CardButtonStyle())
            .accessibilityHint(item.song == nil ? "Opens" : "Plays")
            .hoverPlay(isHovered: $isHovered, side: width, title: item.title) {
                if item.song != nil { actions.tap(item) } else { actions.play(item) }
            }
            .itemContextMenu(item, likeOverride: $likeOverride)
        }
    }

    private func card(
        title: String, subtitle: String, tint: Artwork, @ViewBuilder cover: () -> some View
    ) -> some View {
        TallCard(
            caption: pick.caption, title: title, subtitle: subtitle, tint: tint, width: width, isHovered: isHovered,
            cover: cover)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
    }

    private func playTop() {
        actions.playList(services.listening.top.map(\.song), shuffled: false, source: ListeningShelves.topSource)
    }

    /// "Artist, Artist and more": who leads the listener's list.
    static func artistLine(_ songs: [Song]) -> String {
        var names: [String] = []
        for name in songs.compactMap(\.artists.first?.name) where !names.contains(name) { names.append(name) }
        let shown = names.prefix(3).joined(separator: ", ")
        return shown.isEmpty ? "Your most played songs" : shown + " and more"
    }
}

/// The listener's card's cover: the covers of their four most played songs in a square, or the first one alone.
private struct MostPlayedCover: View {
    let songs: [Song]
    let side: CGFloat

    var body: some View {
        if songs.count >= 4 {
            let half = side / 2
            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ArtworkView(songs[0].artwork, width: half, cornerRadius: 0)
                    ArtworkView(songs[1].artwork, width: half, cornerRadius: 0)
                }
                GridRow {
                    ArtworkView(songs[2].artwork, width: half, cornerRadius: 0)
                    ArtworkView(songs[3].artwork, width: half, cornerRadius: 0)
                }
            }
        } else {
            ArtworkView(songs.first?.artwork ?? .empty, width: side, cornerRadius: 0)
        }
    }
}

private extension View {
    /// The card's hover: Play over the cover's lower corner, and the same Play for VoiceOver as a named action.
    func hoverPlay(isHovered: Binding<Bool>, side: CGFloat, title: String, play: @escaping () -> Void) -> some View {
        overlay(alignment: .topLeading) {
            if isHovered.wrappedValue {
                CoverPlayButton(title: title, action: play)
                    .frame(width: side, height: TallCardLayout.coverTop + side, alignment: .bottomLeading)
            }
        }
        .onHover { isHovered.wrappedValue = $0 }
        .accessibilityAction(named: "Play", play)
    }
}

/// "Recently played" on the Mac: the listener's latest songs, or, before the first play, a quiet line saying they
/// will show up here (the iPhone leaves the shelf out instead).
struct RecentlyPlayedSection: View {
    let shelf: Shelf?

    var body: some View {
        if let shelf {
            ShelfView(shelf)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                ShelfHeader(title: DeviceText.title("Recently played"))
                Text("The songs you play will show up here.")
                    .font(BoomFont.itemSubtitle)
                    .foregroundStyle(BoomColor.textSecondary)
                    .padding(.horizontal, BoomMetrics.margin)
            }
        }
    }
}
#endif
