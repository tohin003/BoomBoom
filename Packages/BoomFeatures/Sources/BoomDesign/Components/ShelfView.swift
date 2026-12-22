import BoomModels
import BoomPlayer
import SwiftUI

/// How the songs of a shelf play when tapped.
public enum ShelfSongMode: Equatable, Sendable {
    /// Each song plays alone with its radio (Home, search).
    case radio
    /// The shelf is a tracklist: a tap plays the shelf's songs from that one ("Top songs" on an artist).
    case tracklist(QueueSource?)
}

/// A `Shelf`, drawn by its `layout`, under a header with an optional strapline and round picture, which opens the rest.
public struct ShelfView: View {
    private let shelf: Shelf
    private let songMode: ShelfSongMode
    private let rowLimit: Int?
    private let onShowAll: ((SearchFilter) -> Void)?

    @Environment(\.boomNavigator) private var navigator

    /// - Parameters:
    ///   - songMode: Whether songs play alone or as the shelf's list.
    ///   - rowLimit: For list layouts, shows at most this many rows; the header opens the rest.
    ///   - onShowAll: Applies a search shelf's `moreFilter`. Without it, only shelves with a `more` endpoint open.
    public init(
        _ shelf: Shelf, songMode: ShelfSongMode = .radio, rowLimit: Int? = nil,
        onShowAll: ((SearchFilter) -> Void)? = nil
    ) {
        self.shelf = shelf
        self.songMode = songMode
        self.rowLimit = rowLimit
        self.onShowAll = onShowAll
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if shelf.layout != .topResult || !shelf.title.isEmpty {
                ShelfHeader(shelf, action: moreAction)
            }
            content
        }
        #if os(macOS)
        .loadsArtworkWhenNear()
        #endif
    }

    private var moreAction: (() -> Void)? {
        if let filter = shelf.moreFilter, let onShowAll { return { onShowAll(filter) } }
        if let more = shelf.more {
            let navigator = navigator
            return { navigator.open(more) }
        }
        return nil
    }

    private var songs: [Song] { shelf.items.compactMap(\.song) }

    private var context: PlayContext {
        switch songMode {
        case .radio: .single
        case .tracklist(let source): .list(songs, source: source)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch shelf.layout {
        case .carousel:
            ShelfCarousel(items: shelf.items, context: context)
        case .columns:
            ShelfColumns(items: shelf.items, context: context)
        case .list:
            rows(leading: { _ in .cover }, showsKind: !MusicItem.areOneKind(shelf.items))
        case .ranked:
            rows(leading: { .rank($0 + 1) }, showsKind: false)
        case .grid:
            ShelfGrid(items: shelf.items, context: context)
        case .topResult:
            if let first = shelf.items.first {
                TopResultCard(item: first)
                    .padding(.horizontal, BoomMetrics.margin)
                VStack(spacing: 0) {
                    ForEach(shelf.items.dropFirst()) { item in
                        ItemRow(item, context: context, showsSeparator: item.id != shelf.items.last?.id)
                    }
                }
            }
        case .text:
            if let text = shelf.text, !text.isEmpty {
                ExpandableText(text)
                    .padding(.horizontal, BoomMetrics.margin)
            }
        }
    }

    private func rows(leading: @escaping (Int) -> RowLeading, showsKind: Bool) -> some View {
        let shown = Array(shelf.items.prefix(rowLimit ?? shelf.items.count).enumerated())
        return VStack(spacing: 0) {
            ForEach(shown, id: \.element.id) { index, item in
                ItemRow(
                    item, leading: leading(index), context: context, showsKind: showsKind,
                    showsSeparator: index < shown.count - 1)
            }
        }
    }
}

/// A shelf's header: a small line above, a round picture, and the title. With an action, a chevron follows the title and
/// the whole header opens the rest of the shelf.
public struct ShelfHeader: View {
    private let title: String
    private let strapline: String?
    private let artwork: Artwork?
    private let action: (() -> Void)?

    public init(_ shelf: Shelf, action: (() -> Void)?) {
        self.init(title: shelf.title, strapline: shelf.strapline, artwork: shelf.headerArtwork, action: action)
    }

    public init(title: String, strapline: String? = nil, artwork: Artwork? = nil, action: (() -> Void)? = nil) {
        self.title = title
        self.strapline = strapline
        self.artwork = artwork
        self.action = action
    }

    public var body: some View {
        Group {
            if let action {
                Button(action: action) {
                    // A finger needs more than the title's own height.
                    label.contentShape(Rectangle().inset(by: -8))
                }
                .buttonStyle(PressButtonStyle())
                .accessibilityLabel("More \(title)")
            } else {
                label.accessibilityElement(children: .combine)
            }
        }
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("shelf.header")
        .padding(.horizontal, BoomMetrics.margin)
    }

    private var label: some View {
        HStack(spacing: 12) {
            if let artwork {
                ArtworkView(artwork, width: 44, isCircle: true)
            }
            VStack(alignment: .leading, spacing: 2) {
                if let strapline, !strapline.isEmpty {
                    Text(sentenceCased(strapline))
                        .font(BoomFont.strapline)
                        .foregroundStyle(BoomColor.textSecondary)
                }
                titleText
                    .font(BoomFont.shelfTitle)
                    .foregroundStyle(BoomColor.textPrimary)
            }
            .multilineTextAlignment(.leading)
            .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The chevron is part of the text, so it follows the last word of a title of two lines.
    private var titleText: Text {
        guard action != nil else { return Text(title) }
        let chevron = Text(Image(systemName: "chevron.forward"))
            .font(.system(.subheadline, weight: .bold))
            .foregroundStyle(BoomColor.textSecondary)
        return Text("\(Text(title)) \(chevron)")
    }
}

/// Between a shelf's cards or columns. On the Mac the page's margin, so that what comes after the last whole one stays
/// out of sight.
#if os(macOS)
private let shelfGap = BoomMetrics.margin
#else
private let shelfGap: CGFloat = 12
#endif

/// Side-scrolling cards. On the Mac their covers share the page's width, so a whole number of them always shows; on
/// the iPhone the next one peeks in.
struct ShelfCarousel: View {
    var items: [MusicItem]
    var context: PlayContext
    #if os(macOS)
    @Environment(\.shelfRoom) private var room
    @State private var measured: CGFloat = 900
    #else
    @Environment(\.dynamicTypeSize) private var textSize
    #endif

    var body: some View {
        let showsKind = !MusicItem.areOneKind(items)
        let (cover, gap) = layout
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: gap) {
                ForEach(items) { item in
                    ItemCard(item, width: cover, context: context, showsKind: showsKind)
                }
            }
            .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .settlesOnCards()
        #if os(macOS)
        .measuresShelf($measured)
        #else
        // A title of two lines further along makes its card taller than the row was measured for.
        .scrollClipDisabled()
        #endif
    }

    private var layout: (cover: CGFloat, gap: CGFloat) {
        #if os(macOS)
        let isAllVideos = items.allSatisfy(\.isVideo)
        let (card, gap) = CarouselLayout.cards(
            in: (room?.cards ?? measured) - BoomMetrics.margin * 2, spacing: shelfGap, ideal: isAllVideos ? 250 : 150)
        return (isAllVideos ? card * 9 / 16 : card, gap)
        #else
        // Under a wider cover the largest text sizes get whole words on a line.
        (BoomMetrics.cardCover * (textSize.isAccessibilitySize ? 1.5 : 1), shelfGap)
        #endif
    }
}

#if os(macOS)
/// How wide a shelf's cards are: as many as fit at the ideal width or more, up to eight, share the room.
/// Covers are whole points; the points left over go into the gaps, or the next card would show at the edge.
enum CarouselLayout {
    static func cards(in room: CGFloat, spacing: CGFloat, ideal: CGFloat) -> (width: CGFloat, gap: CGFloat) {
        let count = CGFloat(min(8, max(2, Int((room + spacing) / (ideal + spacing)))))
        let card = max(80, ((room - spacing * (count - 1)) / count).rounded(.down))
        return (card, max(spacing, (room - card * count) / (count - 1)))
    }
}
#endif

/// "Quick picks": rows in columns of four that scroll sideways and snap to a column.
struct ShelfColumns: View {
    var items: [MusicItem]
    var context: PlayContext
    @Environment(\.dynamicTypeSize) private var textSize
    #if os(macOS)
    @Environment(\.shelfRoom) private var room
    #endif

    private var showsKind: Bool { !MusicItem.areOneKind(items) }

    private var columns: [[MusicItem]] {
        stride(from: 0, to: items.count, by: 4).map { Array(items[$0..<min($0 + 4, items.count)]) }
    }

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: shelfGap) {
                ForEach(columns, id: \.first?.id) { column in
                    VStack(spacing: 0) {
                        ForEach(column) { item in
                            ItemRow(item, context: context, showsKind: showsKind, showsSeparator: item.id != column.last?.id)
                                .environment(\.boomRowInset, 0)
                        }
                    }
                    #if os(macOS)
                    .modifier(ColumnFrame(room: room) { Self.columnWidth(in: $0, textSize: textSize) })
                    #else
                    .containerRelativeFrame(.horizontal) { width, _ in Self.columnWidth(in: width, textSize: textSize) }
                    #endif
                }
            }
            .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .settlesOnCards()
        #if os(iOS)
        // Where the container pads the shelf (Related in the player), the next column is not cut at the padding.
        .scrollClipDisabled()
        #endif
    }

    /// Nearly the screen's width on the iPhone, so the next column peeks in; on the Mac as many whole columns of
    /// about a row's width as the window holds, so none is cut at its edge.
    private static func columnWidth(in width: CGFloat, textSize: DynamicTypeSize) -> CGFloat {
        #if os(macOS)
        let count = CGFloat(max(1, Int(width / 300)))
        return (width - shelfGap * (count - 1)) / count
        #else
        // The largest text sizes need the whole width for a title.
        (width * (textSize.isAccessibilitySize ? 1 : 0.85)).rounded()
        #endif
    }
}

#if os(macOS)
/// A column as wide as `ShelfRoom` says, or where there is none, as its share of the shelf it scrolls in.
private struct ColumnFrame: ViewModifier {
    let room: ShelfRoom?
    let width: (CGFloat) -> CGFloat

    func body(content: Content) -> some View {
        if let room {
            content.frame(width: width(room.cards - BoomMetrics.margin * 2))
        } else {
            content.containerRelativeFrame(.horizontal) { all, _ in width(all) }
        }
    }
}
#endif

/// Cards two across.
struct ShelfGrid: View {
    var items: [MusicItem]
    var context: PlayContext
    @State private var width: CGFloat = 0

    var body: some View {
        let spacing: CGFloat = 12
        let showsKind = !MusicItem.areOneKind(items)
        #if os(macOS)
        let layout = GridLayout(width: width, spacing: spacing)
        let cover = layout.cover
        let columns = layout.columns
        #else
        let cover = max(80, ((width - BoomMetrics.margin * 2 - spacing) / 2).rounded(.down))
        let columns = [GridItem(.fixed(cover), spacing: spacing, alignment: .top), GridItem(.fixed(cover))]
        #endif
        LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
            ForEach(items) { item in
                ItemCard(item, width: item.isVideo ? cover * 9 / 16 : cover, context: context, showsKind: showsKind)
            }
        }
        .padding(.horizontal, BoomMetrics.margin)
        #if os(macOS)
        // Any width the page offers, asking for none: columns sized from the width drawn last made that width the
        // least the grid could take, so a wider window or the side panel opening ratcheted it wider for good (a page
        // cut off at both sides, or a layout that never settled).
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        #else
        .frame(maxWidth: .infinity, alignment: .leading)
        #endif
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .opacity(width > 0 ? 1 : 0)
    }
}

/// The big "Top result" card in search: picture, name, kind, and Play with Radio or Shuffle.
public struct TopResultCard: View {
    private let item: MusicItem

    @Environment(AppServices.self) private var services
    @Environment(\.boomNavigator) private var navigator
    @State private var likeOverride: LikeStatus?

    public init(item: MusicItem) {
        self.item = item
    }

    private var actions: ItemActions { ItemActions(services: services, navigator: navigator) }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button {
                actions.tap(item)
            } label: {
                HStack(spacing: 14) {
                    ArtworkView(
                        item.artwork, width: item.isVideo ? 128 : 80, height: 80,
                        cornerRadius: BoomMetrics.cardRadius, isCircle: item.isArtist)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(item.title)
                                .font(.system(.title3, weight: .semibold))
                                .foregroundStyle(BoomColor.textPrimary)
                                .lineLimit(2)
                            if item.isExplicit { ExplicitBadge() }
                        }
                        Text(item.subtitle)
                            .font(BoomFont.itemSubtitle)
                            .foregroundStyle(BoomColor.textSecondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(CardButtonStyle())
            .accessibilityElement(children: .combine)

            HStack(spacing: 10) {
                switch item {
                case .artist:
                    Button { actions.play(item, shuffled: true) } label: {
                        Label("Shuffle", systemImage: "shuffle").sharesCardWidth()
                    }
                    .buttonStyle(FilledPillButtonStyle())
                    Button { actions.startRadio(item) } label: {
                        Label("Radio", systemImage: "dot.radiowaves.left.and.right").sharesCardWidth()
                    }
                    .buttonStyle(TonalPillButtonStyle())
                case .song:
                    Button { actions.play(item) } label: {
                        Label("Play", systemImage: "play.fill").sharesCardWidth()
                    }
                    .buttonStyle(FilledPillButtonStyle())
                    Button { actions.enqueue(item, next: true) } label: {
                        Label(DeviceText.title("Play next"), systemImage: "text.line.first.and.arrowtriangle.forward")
                            .sharesCardWidth()
                    }
                    .buttonStyle(TonalPillButtonStyle())
                case .album, .playlist:
                    Button { actions.play(item) } label: {
                        Label("Play", systemImage: "play.fill").sharesCardWidth()
                    }
                    .buttonStyle(FilledPillButtonStyle())
                    Button { actions.play(item, shuffled: true) } label: {
                        Label("Shuffle", systemImage: "shuffle").sharesCardWidth()
                    }
                    .buttonStyle(TonalPillButtonStyle())
                }
            }
            .labelStyle(.titleAndIcon)
        }
        .padding(14)
        .background(BoomColor.surface, in: RoundedRectangle(cornerRadius: BoomMetrics.cardRadius, style: .continuous))
        .itemContextMenu(item, likeOverride: $likeOverride)
        #if os(macOS)
        // A card of its own size at the window's left, as the Mac's Music shows its top result.
        .frame(maxWidth: 480)
        .frame(maxWidth: .infinity, alignment: .leading)
        #endif
    }
}

private extension View {
    /// The top result's buttons share the card's width on the iPhone; on the Mac each is as wide as its label.
    func sharesCardWidth() -> some View {
        #if os(macOS)
        self
        #else
        frame(maxWidth: .infinity)
        #endif
    }
}

/// Text that shows a few lines and opens fully on "More".
public struct ExpandableText: View {
    private let text: String
    private let collapsedLines: Int
    @State private var isExpanded = false
    @State private var shownHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    public init(_ text: String, collapsedLines: Int = 3) {
        self.text = text
        self.collapsedLines = collapsedLines
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text)
                .font(BoomFont.itemSubtitle)
                .foregroundStyle(BoomColor.textSecondary)
                .lineLimit(isExpanded ? nil : collapsedLines)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shownHeight = $0 }
                .background(alignment: .top) {
                    Text(text)
                        .font(BoomFont.itemSubtitle)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            if isExpanded || fullHeight > shownHeight + 1 {
                Button(isExpanded ? "Less" : "More") {
                    withAnimation(.easeInOut(duration: 0.2)) { isExpanded.toggle() }
                }
                .font(BoomFont.button)
                .foregroundStyle(BoomColor.textPrimary)
                .frame(minHeight: BoomMetrics.minimumTarget)
                .accessibilityLabel(isExpanded ? "Show less" : "Show more")
            }
        }
    }
}

extension EnvironmentValues {
    /// The side padding of `ItemRow`s. Containers that pad themselves set it to 0.
    @Entry public var boomRowInset: CGFloat = BoomMetrics.margin
}

#if os(macOS)
/// What the Mac window gives the shelves of its pages. Neither the sidebar's folding nor the side panel changes it, so
/// no cover changes its size for them, and no shelf is laid out again: the last cards show or are out of sight.
public struct ShelfRoom: Equatable, Sendable {
    /// The width the cards share: the window's beside the sidebar.
    public var cards: CGFloat
    /// The width every shelf is laid out at: the window's own.
    public var reach: CGFloat

    public init(cards: CGFloat, reach: CGFloat) {
        (self.cards, self.reach) = (cards, reach)
    }
}

extension EnvironmentValues {
    /// Nil where nothing sets it: a shelf then measures itself.
    @Entry public var shelfRoom: ShelfRoom?
    /// False until the window's side panel has slid in: it comes empty, and its content follows.
    @Entry public var sidePanelHasArrived = true
}

extension View {
    /// The shelf's own width, for its cards; not looked at while the window's `ShelfRoom` says it.
    func measuresShelf(_ width: Binding<CGFloat>) -> some View { modifier(MeasuresShelf(width: width)) }
}

private struct MeasuresShelf: ViewModifier {
    @Binding var width: CGFloat
    @Environment(\.shelfRoom) private var room

    func body(content: Content) -> some View {
        let isAsked = room == nil
        content.onGeometryChange(for: CGFloat.self) { isAsked ? $0.size.width.rounded() : 0 } action: { new in
            guard new > 0 else { return }
            // Never animated: an animated width would size the covers afresh on every frame.
            withTransaction(Transaction(animation: nil)) { width = new }
        }
    }
}

/// Cards across a Mac window: as many of at least the carousel's size as fit, sharing the width.
public struct GridLayout {
    public let cover: CGFloat
    public let columns: [GridItem]

    public init(width: CGFloat, spacing: CGFloat) {
        let room = width - BoomMetrics.margin * 2
        let count = max(2, Int((room + spacing) / (BoomMetrics.cardCover + spacing)))
        cover = max(80, ((room - spacing * CGFloat(count - 1)) / CGFloat(count)).rounded(.down))
        columns = Array(repeating: GridItem(.fixed(cover), spacing: spacing, alignment: .top), count: count)
    }
}
#endif

extension View {
    /// On the Mac, round arrows at a shelf's two ends while the pointer is over it, a page each way: a mouse wheel
    /// does not scroll sideways. Nothing on the iPhone.
    func pagedByArrows() -> some View {
        #if os(macOS)
        modifier(ArrowPaging())
        #else
        self
        #endif
    }

    /// A shelf of cards inside the page's margins that comes to rest with a card at its start: on the iPhone always, on the Mac only where the
    /// glide was going past one anyway (`CardRest`), and there with the arrows of `pagedByArrows`.
    func settlesOnCards() -> some View {
        #if os(macOS)
        modifier(ArrowPaging(settles: true))
        #else
        contentMargins(.horizontal, BoomMetrics.margin, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
        #endif
    }
}

#if os(macOS)
/// Where a shelf comes to rest when two fingers let go of it. The system's own rule takes the nearest card, which may
/// lie behind the hand: a shelf let go in the middle of a card then slid back under the fingers.
struct CardRest: ScrollTargetBehavior {
    /// How far the shelf has scrolled at this moment, from its first card.
    let hand: @MainActor () -> CGFloat

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        let glide = target.rect.minX
        ViewAlignedScrollTargetBehavior(limitBehavior: .never).updateTarget(&target, context: context)
        let hand = MainActor.assumeIsolated { self.hand() }
        target.rect.origin.x = Self.place(hand: hand, glide: glide, card: target.rect.minX)
    }

    /// The nearest card if the glide reaches it going on the way it goes; otherwise where the glide ends by itself.
    static func place(hand: CGFloat, glide: CGFloat, card: CGFloat) -> CGFloat {
        (glide - hand) * (card - hand) > 0 ? card : glide
    }
}

/// Lays a shelf out at `reach`, whatever width the page has: what is over is cut at the page's edge.
private struct ShelfFrame: ViewModifier {
    let reach: CGFloat?
    let onWidth: (CGFloat) -> Void

    func body(content: Content) -> some View {
        if let reach {
            content
                .frame(width: reach, alignment: .leading)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { onWidth($0) }
        } else {
            content
        }
    }
}

private struct ArrowPaging: ViewModifier {
    var settles = false

    /// Where the shelf stands: how far it has scrolled, how far it can, and how much shows at once. Kept outside
    /// SwiftUI's state: it changes on every frame of a sideways scroll, and only a press on an arrow or a hand letting
    /// go asks for it.
    @MainActor
    private final class Place {
        var extent = Extent()
        /// The page's width, which is less than the shelf's when the shelf has a `ShelfRoom`.
        var width: CGFloat = 0
        var fit: Task<Void, Never>?
    }

    private struct Extent: Equatable {
        var offset: CGFloat = 0
        var minimum: CGFloat = 0
        var maximum: CGFloat = 0
        /// The shelf's width.
        var shown: CGFloat = 0

        var ends: Ends { Ends(before: offset > minimum + 1, after: offset < maximum - 1) }
    }

    /// Which ends have more beyond them.
    private struct Ends: Equatable {
        var before = false
        var after = false
    }

    @State private var position = ScrollPosition(edge: .leading)
    @State private var place = Place()
    @State private var ends = Ends()
    @State private var isHovered = false
    @Environment(\.shelfRoom) private var room
    /// How much of the shelf lies past the page's right edge, as its end is laid out for. Nil: what the sidebar takes.
    @State private var beyond: CGFloat?

    @ViewBuilder
    func body(content: Content) -> some View {
        if settles {
            let beyond = room.map { beyond ?? $0.reach - $0.cards } ?? 0
            paged(content
                .contentMargins(.leading, BoomMetrics.margin, for: .scrollContent)
                .contentMargins(.trailing, BoomMetrics.margin + beyond, for: .scrollContent)
                .scrollTargetBehavior(CardRest(hand: { [place] in place.extent.offset - place.extent.minimum })))
        } else {
            paged(content)
        }
    }

    private func paged(_ content: some View) -> some View {
        content
            .scrollPosition($position)
            .onScrollGeometryChange(for: Extent.self) { geometry in
                Extent(
                    offset: geometry.contentOffset.x, minimum: -geometry.contentInsets.leading,
                    maximum: geometry.contentSize.width + geometry.contentInsets.trailing - geometry.containerSize.width,
                    shown: geometry.containerSize.width)
            } action: { _, new in
                place.extent = new
                if new.ends != ends { ends = new.ends }
            }
            .modifier(ShelfFrame(reach: settles ? room?.reach : nil) { width in
                place.width = width
                fitEnd()
            })
            .onPointerOver {
                isHovered = $0
                if $0 { fitEnd() }
            }
            .overlay(alignment: .leading) {
                if isHovered, ends.before {
                    arrow("chevron.left", label: "Back") { max($0.minimum, $0.offset - page) }
                }
            }
            .overlay(alignment: .trailing) {
                if isHovered, ends.after {
                    arrow("chevron.right", label: "Forward") { min($0.maximum, $0.offset + page) }
                }
            }
            .animation(.easeOut(duration: 0.15), value: isHovered)
    }

    private var page: CGFloat { (place.width > 0 ? place.width : place.extent.shown) * 0.8 }

    /// Has the shelf end at the page's edge as it now is. That lays the shelf out again, so it waits until nothing
    /// moves, and only a shelf that needs it does it: one under the pointer, which alone can be scrolled, or one that
    /// stands past its new end.
    private func fitEnd() {
        guard settles, let room, place.width > 0 else { return }
        place.fit?.cancel()
        place.fit = Task {
            try? await Task.sleep(for: .milliseconds(200))
            let new = max(0, room.reach - place.width), old = beyond ?? room.reach - room.cards
            guard !Task.isCancelled, new != old,
                  isHovered || place.extent.offset > max(place.extent.minimum, place.extent.maximum + new - old) + 1
            else { return }
            beyond = new
        }
    }

    private func arrow(_ symbol: String, label: String, to target: @escaping (Extent) -> CGFloat) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.35)) { position.scrollTo(x: target(place.extent)) }
        } label: {
            Image(systemName: symbol)
        }
        .buttonStyle(CoverGlyphButtonStyle(diameter: 36))
        .padding(.horizontal, 6)
        .accessibilityLabel(label)
        .transition(.opacity)
    }
}
#endif
