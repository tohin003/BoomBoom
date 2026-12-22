import SwiftUI
#if os(macOS)
import AppKit
import BoomDesign
import BoomModels
import BoomPlayer

/// What stands in front of a song in a `TrackTable`.
enum TrackLead: Equatable {
    /// Its place on the album, whose cover the page shows already.
    case number
    case cover
    /// Its place in a chart, then its cover.
    case rank
}

/// A column of a page's own between the album and the time: how often a song was played, a file's size.
struct TrackDetail: Equatable {
    enum Kind: Equatable {
        /// "1.2M plays": the column, whose title says what is counted, shows the number alone.
        case plays
        /// How each song's download stands: the titles then carry no mark for those that are here.
        case download
    }

    var kind: Kind
    var width: CGFloat
    /// One text for each song of the table, in the same order.
    var texts: [String]
}

/// Songs of a table that belong together under a heading of their own: a day of the history.
struct TrackGroup: Equatable {
    var title: String
    var count: Int
}

/// An entry a page adds to its songs' menu.
struct TrackMenuAction {
    var title: String
    var systemImage: String
    var applies: (Song) -> Bool = { _ in true }
    var perform: ([Song]) -> Void
}

/// The songs of a page as the Mac's own apps list them: in columns, with one line of column titles that stays in view
/// while its songs scroll; two lines a row where the page is narrow. A click selects, shift and command add to that,
/// the arrow keys move it, Return or a double click plays from there. Under the pointer the number (or cover) is a play
/// button, and the menu is about every selected song.
///
/// Goes into the page's scroll view, beside its other content. Its rows have one height, so it knows where each is
/// without making it.
struct TrackTable: View {
    private let songs: [Song]
    private let groups: [TrackGroup]
    private let lead: TrackLead
    private let detail: TrackDetail?
    private let source: QueueSource?
    private let action: TrackMenuAction?
    private let play: ((Int) -> Void)?

    @Environment(AppServices.self) private var services
    @State private var model = TrackTableModel()
    @State private var isWide = true
    @FocusState private var hasKeys: Bool

    /// - Parameters:
    ///   - groups: Headings over parts of the songs, whose counts add up to all of them. None: one plain list.
    ///   - detail: Nil: the plays the songs come with, where they do.
    ///   - source: Where the queue says its songs came from.
    ///   - play: Replaces playing the list from that row.
    init(
        _ songs: [Song], groups: [TrackGroup] = [], lead: TrackLead = .cover, detail: TrackDetail? = nil,
        source: QueueSource?, action: TrackMenuAction? = nil, play: ((Int) -> Void)? = nil
    ) {
        self.songs = songs
        self.groups = groups
        self.lead = lead
        self.detail = detail
        self.source = source
        self.action = action
        self.play = play
    }

    var body: some View {
        let columns = columns
        let model = model.holding(songs, action: action, play: play ?? playFromHere)
        let shape = TrackTableShape(columns: columns, groups: groups, count: songs.count)
        LazyVStack(spacing: 0, pinnedViews: .sectionHeaders) {
            ForEach(shape.sections, id: \.first) { section in
                Section {
                    ForEach(section.first..<section.first + section.count, id: \.self) { place in
                        TrackRow(
                            song: songs[place], place: place, number: place - section.first + 1,
                            detail: detailText(place), columns: columns, run: model.selection.run(at: place),
                            table: model)
                    }
                } header: {
                    TrackTableHeader(title: section.title, columns: columns, height: shape.headerHeight(section))
                }
            }
        }
        .background(RowRevealer(model: model))
        .contentShape(Rectangle())
        .focusable()
        .focused($hasKeys)
        .focusEffectDisabled()
        .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
            guard press.modifiers.isDisjoint(with: [.command, .option, .control]) else { return .ignored }
            model.selection = model.selection.moved(
                by: press.key == .downArrow ? 1 : -1, extending: press.modifiers.contains(.shift), count: songs.count)
            if case .rows(_, _, let lead) = model.selection { model.reveal(shape.frame(of: lead)) }
            return .handled
        }
        .onKeyPress(.return) {
            guard case .rows(let rows, _, _) = model.selection, let first = rows.first else { return .ignored }
            model.play(first)
            return .handled
        }
        .onCommand(#selector(NSResponder.selectAll(_:))) { model.selection = .all(of: songs.count) }
        .onKeyPress(keys: ["a"]) { press in
            guard press.modifiers == .command else { return .ignored }
            model.selection = .all(of: songs.count)
            return .handled
        }
        .onChange(of: songs) { old, new in
            guard model.selection != .none else { return }
            model.selection = model.selection.following(from: old.map(\.videoId), to: new.map(\.videoId))
        }
        .confirmationDialog(
            "Remove \(model.downloadsToRemove.count) Downloads?",
            isPresented: Binding(
                get: { !model.downloadsToRemove.isEmpty }, set: { if !$0 { model.downloadsToRemove = [] } }),
            presenting: model.downloadsToRemove
        ) { ids in
            Button("Remove", role: .destructive) { services.listening.removeDownloads(ids) }
        } message: { ids in
            Text("This frees \(DownloadSize.text(DownloadsMath.freedBytes(songs: ids, in: services.downloads))). "
                + "They can be downloaded again later.")
        }
        .onAppear { model.takeKeys = { hasKeys = true } }
        .onGeometryChange(for: Bool.self) { $0.size.width >= TrackColumns.wideFrom } action: { isWide = $0 }
    }

    private var columns: TrackColumns {
        let artist = songs.first?.artistLine
        return TrackColumns(
            isWide: isWide, lead: lead,
            showsArtist: lead != .number || !songs.allSatisfy { $0.artistLine == artist },
            showsAlbum: lead != .number && songs.contains { $0.album != nil },
            detail: detail.map { .init(kind: $0.kind, width: $0.width) }
                ?? (songs.contains { $0.playsText != nil } ? .init(kind: .plays, width: 72) : nil))
    }

    private func detailText(_ place: Int) -> String {
        let text = detail.map { $0.texts.indices.contains(place) ? $0.texts[place] : "" } ?? songs[place].playsText ?? ""
        guard isWide, detail?.kind != .download else { return text }
        return text.split(separator: " ").first.map(String.init) ?? ""
    }

    private func playFromHere(_ place: Int) {
        services.player.play(songs: songs, startAt: place, source: source)
    }
}

/// What a table's rows share: the selection, and the songs and actions of the moment. Rows hold this and not the list
/// itself, so songs joining a long list draw none of them again.
@MainActor
@Observable
final class TrackTableModel {
    var selection = TrackSelection.none
    /// The listener is being asked whether these leave the Mac; empty: nothing is asked.
    var downloadsToRemove: Set<String> = []
    @ObservationIgnored private(set) var songs: [Song] = []
    @ObservationIgnored private(set) var action: TrackMenuAction?
    @ObservationIgnored private var playRow: (Int) -> Void = { _ in }
    @ObservationIgnored var takeKeys: () -> Void = {}
    @ObservationIgnored fileprivate weak var revealer: NSView?

    fileprivate func holding(
        _ songs: [Song], action: TrackMenuAction?, play: @escaping (Int) -> Void
    ) -> TrackTableModel {
        self.songs = songs
        self.action = action
        playRow = play
        return self
    }

    func play(_ place: Int) {
        guard songs.indices.contains(place), songs[place].isAvailable else { return }
        playRow(place)
    }

    /// Scrolls the page as far as needed to show that part of the table.
    func reveal(_ frame: CGRect) {
        revealer?.scrollToVisible(frame)
    }
}

/// The columns a table shows and how a width is shared among them.
struct TrackColumns: Equatable {
    struct Detail: Equatable {
        var kind: TrackDetail.Kind
        var width: CGFloat

        var title: String { kind == .plays ? "Plays" : "Size" }
    }

    /// Narrower than this, a page has no room for columns.
    static let wideFrom: CGFloat = 700
    static let gap: CGFloat = 12

    var isWide: Bool
    var lead: TrackLead
    var showsArtist: Bool
    var showsAlbum: Bool
    var detail: Detail?

    var rowHeight: CGFloat { isWide ? 40 : 48 }
    var cover: CGFloat { isWide ? 32 : 40 }
    var titlesHeight: CGFloat { isWide ? 28 : 0 }

    private var leadWidth: CGFloat {
        switch lead {
        case .number: 28
        case .cover: cover
        case .rank: 28 + 8 + cover
        }
    }

    /// From the leading edge: what is in front, the title, artist, album, detail, time, and the menu's button.
    func widths(in width: CGFloat) -> [CGFloat] {
        let shares: [CGFloat] = isWide ? [5] + (showsArtist ? [3.5] : []) + (showsAlbum ? [3.5] : []) : [1]
        let ends: [CGFloat] = (isWide ? detail.map { [$0.width] } ?? [] : []) + [44, BoomMetrics.minimumTarget]
        let gaps = Self.gap * CGFloat(shares.count + ends.count)
        let room = max(0, width - leadWidth - ends.reduce(0, +) - gaps)
        let whole = shares.reduce(0, +)
        return [leadWidth] + shares.map { (room * $0 / whole).rounded(.down) } + ends
    }
}

/// Where a table's rows are, all of one height, under each group's heading and column titles.
struct TrackTableShape: Equatable {
    struct Section: Equatable {
        var title: String?
        var first: Int
        var count: Int
    }

    static let headingHeight: CGFloat = 52

    let columns: TrackColumns
    let sections: [Section]

    init(columns: TrackColumns, groups: [TrackGroup], count: Int) {
        self.columns = columns
        var first = 0
        sections = groups.isEmpty ? [Section(title: nil, first: 0, count: count)] : groups.map { group in
            defer { first += group.count }
            return Section(title: group.title, first: first, count: group.count)
        }
    }

    func headerHeight(_ section: Section) -> CGFloat {
        (section.title == nil ? 0 : Self.headingHeight) + columns.titlesHeight
    }

    /// A row's place in the table, with the room its header covers when it is the first row in view.
    func frame(of row: Int) -> CGRect {
        var top: CGFloat = 0
        for section in sections {
            let header = headerHeight(section)
            if row < section.first + section.count {
                return CGRect(
                    x: 0, y: top + CGFloat(row - section.first) * columns.rowHeight, width: 1,
                    height: header + columns.rowHeight)
            }
            top += header + CGFloat(section.count) * columns.rowHeight
        }
        return .zero
    }
}

/// Puts one cell in each column. It takes the width it is offered and asks for none: nothing of a page may tell the
/// window how small it can get.
private struct TrackCells: Layout {
    let columns: TrackColumns
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (cell, width) in zip(subviews, columns.widths(in: bounds.width)) {
            cell.place(
                at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
                proposal: ProposedViewSize(width: width, height: height))
            x += width + TrackColumns.gap
        }
    }
}

/// A group's heading over the column titles. Its ground shows only while it stays at the top with songs under it.
private struct TrackTableHeader: View {
    let title: String?
    let columns: TrackColumns
    let height: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                Text(title)
                    .font(BoomFont.shelfTitle)
                    .foregroundStyle(BoomColor.textPrimary)
                    .lineLimit(1)
                    .padding(.bottom, 6)
                    .frame(height: TrackTableShape.headingHeight, alignment: .bottom)
                    .accessibilityAddTraits(.isHeader)
            }
            if columns.isWide { titles }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .frame(height: height)
        .padding(.horizontal, BoomMetrics.margin)
        .background {
            // Drawn, not a material: blurring what passes under it cost every third frame of a scroll.
            Color(white: 0.08, opacity: 0.95)
                .visualEffect { ground, place in
                    ground.opacity(place.frame(in: .scrollView(axis: .vertical)).minY < 0.5 ? 1 : 0)
                }
        }
    }

    private var titles: some View {
        TrackCells(columns: columns, height: columns.titlesHeight) {
            Text(columns.lead == .cover ? "" : "#").frame(width: 28)
            cell("Title")
            if columns.showsArtist { cell("Artist") }
            if columns.showsAlbum { cell("Album") }
            if let detail = columns.detail { cell(detail.title, alignment: .trailing) }
            cell("Time", alignment: .trailing)
            Color.clear
        }
        .font(.system(.subheadline))
        .foregroundStyle(BoomColor.textSecondary)
        .lineLimit(1)
        .overlay(alignment: .bottom) { BoomColor.separator.frame(height: 0.5) }
        .accessibilityHidden(true)
    }

    private func cell(_ text: String, alignment: Alignment = .leading) -> some View {
        Text(text).frame(maxWidth: .infinity, alignment: alignment)
    }
}

/// One song of the table.
private struct TrackRow: View {
    let song: Song
    let place: Int
    let number: Int
    let detail: String
    let columns: TrackColumns
    let run: TrackSelection.Run?
    let table: TrackTableModel

    @Environment(AppServices.self) private var services
    @State private var likeOverride: LikeStatus?
    @State private var isHovered = false
    /// Stays once made: the pointer leaves the row while its menu is open, and the menu must not go with it.
    @State private var hasMenu = false

    var body: some View {
        let isCurrent = services.player.current?.videoId == song.videoId
        TrackCells(columns: columns, height: columns.rowHeight) {
            front(isCurrent: isCurrent)
            title(isCurrent: isCurrent)
            if columns.isWide {
                if columns.showsArtist { cell(song.artistLine) }
                if columns.showsAlbum { cell(song.album?.name ?? "") }
                if columns.detail != nil { cell(detail, alignment: .trailing) }
            }
            cell(song.duration.map(boomTime) ?? "", alignment: .trailing)
            more
        }
        .padding(.horizontal, BoomMetrics.margin)
        .opacity(song.isAvailable ? 1 : 0.4)
        .background { ground }
        .contentShape(Rectangle())
        .onTapGesture(perform: clicked)
        .onPointerOver { isOver in
            isHovered = isOver
            if isOver { hasMenu = true }
        }
        .contextMenu { TrackMenu(place: place, likeOverride: $likeOverride, table: table) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(run == nil ? [] : [.isSelected])
        .accessibilityValue(isCurrent ? "Current song" : "")
        .accessibilityHint("Plays")
        .accessibilityAction { table.play(place) }
        .accessibilityIdentifier("row.song")
    }

    /// The second click of two plays; the first has already selected.
    private func clicked() {
        let event = NSApp.currentEvent
        table.takeKeys()
        if event?.clickCount == 2 { return table.play(place) }
        let keys = event?.modifierFlags ?? []
        table.selection = table.selection.clicked(
            place, keys.contains(.shift) ? .extending : keys.contains(.command) ? .toggling : .plain)
    }

    // MARK: Cells

    @ViewBuilder
    private func front(isCurrent: Bool) -> some View {
        switch columns.lead {
        case .number:
            ZStack {
                if isHovered, song.isAvailable {
                    playButton(isCurrent: isCurrent).foregroundStyle(BoomColor.textPrimary)
                } else if isCurrent {
                    NowPlayingBars(isAnimating: services.player.isPlayingOrAboutTo, color: BoomColor.accent)
                        .frame(width: 14, height: 12)
                } else {
                    numberText
                }
            }
            .frame(width: 28, height: columns.rowHeight)
        case .cover:
            cover(isCurrent: isCurrent)
        case .rank:
            HStack(spacing: 8) {
                numberText.frame(width: 28)
                cover(isCurrent: isCurrent)
            }
        }
    }

    private var numberText: some View {
        Text("\(number)")
            .font(BoomFont.itemSubtitle.monospacedDigit())
            .foregroundStyle(BoomColor.textSecondary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }

    private func cover(isCurrent: Bool) -> some View {
        ArtworkView(song.artwork, width: columns.cover, cornerRadius: 4)
            .overlay {
                if isCurrent || (isHovered && song.isAvailable) {
                    ZStack {
                        Color.black.opacity(0.5)
                        if isHovered {
                            playButton(isCurrent: isCurrent).foregroundStyle(.white)
                        } else {
                            NowPlayingBars(isAnimating: services.player.isPlayingOrAboutTo)
                                .frame(width: 14, height: 12)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                }
            }
    }

    private func playButton(isCurrent: Bool) -> some View {
        let pauses = isCurrent && services.player.isPlayingOrAboutTo
        return Button {
            if isCurrent { services.player.togglePlayPause() } else { table.play(place) }
        } label: {
            Image(systemName: pauses ? "pause.fill" : "play.fill")
                .font(.system(size: 13, weight: .bold))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressButtonStyle())
        .accessibilityLabel(pauses ? "Pause" : "Play \(song.title)")
    }

    private func title(isCurrent: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(song.title)
                    .font(BoomFont.itemTitle)
                    .foregroundStyle(isCurrent ? BoomColor.accent : BoomColor.textPrimary)
                    .lineLimit(1)
                if song.isExplicit { ExplicitBadge() }
                let download = services.downloads.state(of: song.videoId)
                DownloadBadge(download == .downloaded && columns.detail?.kind == .download ? nil : download, size: 11)
                PlaylistBadge(services.playlists.isSaved(song.videoId), size: 11)
            }
            if !columns.isWide {
                Text([song.artistLine, columns.detail == nil ? "" : detail].filter { !$0.isEmpty }.joined(separator: " • "))
                    .font(BoomFont.itemSubtitle)
                    .foregroundStyle(BoomColor.textSecondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func cell(_ text: String, alignment: Alignment = .leading) -> some View {
        Text(text)
            .font(BoomFont.itemSubtitle.monospacedDigit())
            .foregroundStyle(BoomColor.textSecondary)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: alignment)
    }

    @ViewBuilder
    private var more: some View {
        if hasMenu {
            Menu {
                TrackMenu(place: place, likeOverride: $likeOverride, table: table)
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: BoomMetrics.minimumTarget, height: BoomMetrics.minimumTarget)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .opacity(isHovered ? 1 : 0)
            .accessibilityLabel("More actions for \(song.title)")
        } else {
            Color.clear.frame(width: BoomMetrics.minimumTarget)
        }
    }

    /// Selected rows are one yellow shape; of the others every second is a shade lighter.
    @ViewBuilder
    private var ground: some View {
        if let run {
            UnevenRoundedRectangle(
                topLeadingRadius: run.startsHere ? 8 : 0, bottomLeadingRadius: run.endsHere ? 8 : 0,
                bottomTrailingRadius: run.endsHere ? 8 : 0, topTrailingRadius: run.startsHere ? 8 : 0,
                style: .continuous)
                .fill(BoomColor.accent.opacity(0.2))
                .padding(.horizontal, BoomMetrics.margin - 10)
        } else if number.isMultiple(of: 2) == false {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.white.opacity(0.045))
                .padding(.horizontal, BoomMetrics.margin - 10)
        }
    }
}

/// A row's menu: the usual one for a song, or what can be done with all the selected songs at once.
private struct TrackMenu: View {
    let place: Int
    @Binding var likeOverride: LikeStatus?
    let table: TrackTableModel

    @Environment(AppServices.self) private var services
    @Environment(\.boomNavigator) private var navigator

    var body: some View {
        let songs = table.selection.targets(of: place).compactMap { place in
            table.songs.indices.contains(place) ? table.songs[place] : nil
        }
        if songs.count == 1, let song = songs.first {
            ItemMenu(.song(song), likeOverride: $likeOverride)
        } else {
            entries(for: songs)
        }
        if let action = table.action, case let chosen = songs.filter(action.applies), !chosen.isEmpty {
            Section {
                Button(action.title, systemImage: action.systemImage, role: .destructive) { action.perform(chosen) }
            }
        }
    }

    @ViewBuilder
    private func entries(for songs: [Song]) -> some View {
        let playable = songs.filter(\.isAvailable)
        let downloads = services.downloads
        let missing = playable.filter { downloads.state(of: $0.videoId) == nil }
        let kept = songs.map(\.videoId).filter { downloads.state(of: $0) != nil }
        Section("\(songs.count) songs") {
            Button(DeviceText.title("Play next"), systemImage: "text.line.first.and.arrowtriangle.forward") {
                services.player.playNext(playable)
            }
            Button(DeviceText.title("Add to queue"), systemImage: "text.line.last.and.arrowtriangle.forward") {
                services.player.addToQueue(playable)
            }
        }
        Section {
            Button(DeviceText.title("Save to playlist"), systemImage: "text.badge.plus") {
                navigator.addToPlaylist(songs)
            }
            if !missing.isEmpty {
                Button("Download", systemImage: "arrow.down.circle") {
                    for song in missing { downloads.download(song) }
                }
            }
            if !kept.isEmpty {
                Button(DeviceText.title("Remove downloads…"), systemImage: "trash", role: .destructive) {
                    table.downloadsToRemove = Set(kept)
                }
            }
        }
    }
}

/// Lies behind the table to scroll the page to a row, which may not be made yet.
private struct RowRevealer: NSViewRepresentable {
    let model: TrackTableModel

    func makeNSView(context: Context) -> NSView { FlippedView() }

    func updateNSView(_ view: NSView, context: Context) { model.revealer = view }

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
#endif

/// The stack of a page with a long list. The Mac's `TrackTable` is lazy itself, and one lazy stack in another draws its
/// rows over and over while they scroll. What must wait until it is scrolled to goes into a lazy stack below the table.
struct TrackPageStack<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) { content }
        #else
        LazyVStack(spacing: 0) { content }
        #endif
    }
}
