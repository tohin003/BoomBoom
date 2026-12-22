import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

/// An album: the cover over its own colours, title, artist, Play and Shuffle, the tracklist, then shelves.
struct AlbumScreen: View {
    let id: String

    @Environment(AppServices.self) private var services
    @Environment(\.boomNavigator) private var navigator
    @State private var model: AlbumModel
    #if os(macOS)
    @State private var tracker = ScrollTracker()
    #else
    @State private var width: CGFloat = 0
    @State private var card: AlbumPage?
    #endif

    init(id: String) {
        self.id = id
        _model = State(initialValue: AlbumModel(id: id))
        #if os(iOS)
        if case .album(let album) = TappedCard.last, album.id == id { _card = State(initialValue: AlbumPage(album: album)) }
        #endif
    }

    #if os(macOS)
    var body: some View {
        LoadStateView(state: model.state, style: .collection, retry: { model.retry(api: services.api) }) { page in
            ZStack(alignment: .top) {
                CollectionBackdrop(artwork: page.album.artwork, tracker: tracker)
                ScrollView {
                    PageStack {
                        header(page)
                        tracklist(page)
                        ForEach(page.shelves) { shelf in
                            ShelfView(shelf).padding(.top, BoomMetrics.shelfSpacing)
                        }
                    }
                    .padding(.bottom, 24)
                }
                .refreshable { await model.refresh(api: services.api) }
                .onScrollOffset { tracker.offset = $0 }
                .onScrolledPast(230) { tracker.isTitleShown = $0 }
            }
        }
        .modifier(TrackedTitle(title: model.state.value?.album.title ?? "", tracker: tracker))
        .task { model.loadIfNeeded(api: services.api) }
    }

    private func header(_ page: AlbumPage) -> some View {
        CollectionHeader(
            artwork: page.album.artwork, title: page.album.title, isExplicit: page.album.isExplicit,
            description: page.description
        ) {
            lines(page.album)
        } actions: {
            VStack(spacing: 0) {
                CollectionActions(play: { play(page, shuffled: $0) }) {
                    if page.libraryTokens != nil {
                        CircleIconButton(
                            model.library.isOn ? "checkmark" : "plus", label: libraryLabel,
                            isActive: model.library.isOn, action: toggleLibrary)
                    }
                    CollectionDownloadButton(source: download(page))
                    CircleMenuButton(item: .album(page.album))
                }
                CollectionDownloadStatus(source: download(page))
            }
        }
    }

    @ViewBuilder
    private func tracklist(_ page: AlbumPage) -> some View {
        #if os(macOS)
        TrackTable(page.tracks, lead: .number, source: ItemActions.source(for: page.album))
        #else
        let context = PlayContext.list(page.tracks, source: ItemActions.source(for: page.album))
        ForEach(Array(page.tracks.enumerated()), id: \.offset) { index, track in
            SongRow(track, leading: .trackNumber(index + 1), context: context)
        }
        #endif
        if let stats = page.statsText {
            Text(stats)
                .font(BoomFont.itemSubtitle)
                .foregroundStyle(BoomColor.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, BoomMetrics.margin)
                .padding(.top, 16)
        }
    }
    #else
    var body: some View {
        ArrivingCollection(state: model.state, card: card, retry: { model.retry(api: services.api) }) { page, part in
            let album = page.album
            CollectionList(
                artwork: album.artwork, title: album.title, isExplicit: album.isExplicit, description: page.description,
                shelves: page.shelves, closing: closing(page), download: download(page), width: width, part: part,
                play: { play(page, shuffled: $0) }
            ) {
                lines(album)
            } songs: {
                let context = PlayContext.list(page.tracks, source: ItemActions.source(for: album))
                ForEach(Array(page.tracks.enumerated()), id: \.offset) { index, track in
                    CollectionSongRow(song: track, number: index + 1, context: context)
                }
            }
            .refreshable { await model.refresh(api: services.api) }
            .toolbar {
                if part == .whole {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        if page.libraryTokens != nil {
                            Button(libraryLabel, systemImage: model.library.isOn ? "checkmark" : "plus", action: toggleLibrary)
                                .tint(model.library.isOn ? BoomColor.accent : BoomColor.textPrimary)
                        }
                        CollectionDownloadButton(source: download(page))
                        Menu("More actions", systemImage: "ellipsis") { ItemMenu(.album(album)) }
                    }
                }
            }
        }
        .inlineTitle()
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .task { model.loadIfNeeded(api: services.api) }
    }

    /// "12 songs, 45 minutes" and the year.
    private func closing(_ page: AlbumPage) -> String? {
        let lines = [page.statsText?.replacingOccurrences(of: " • ", with: ", "), page.album.year].compactMap { $0 }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
    #endif

    @ViewBuilder
    private func lines(_ album: AlbumItem) -> some View {
        if let artist = album.artists.first {
            Button {
                if let id = artist.id { navigator.open(BrowseEndpoint(browseId: id, pageType: .artist)) }
            } label: {
                Text(album.artists.map(\.name).joined(separator: ", "))
                    .font(.system(.title3))
                    .frame(minHeight: BoomMetrics.minimumTarget - 12)
                    .foregroundStyle(artist.id == nil ? BoomColor.textPrimary : BoomColor.accent)
            }
            .buttonStyle(PressButtonStyle())
            .disabled(artist.id == nil)
            .accessibilityHint(artist.id == nil ? "" : "Opens the artist")
            .accessibilityIdentifier("album.artist")
        }
        Text([album.typeText ?? "Album", album.year ?? ""].filter { !$0.isEmpty }.joined(separator: " • "))
    }

    private func download(_ page: AlbumPage) -> CollectionDownloadSource {
        CollectionDownloadSource(
            kind: .album, entry: DownloadCollector.entry(for: page), songs: page.tracks, continuation: nil)
    }

    private func play(_ page: AlbumPage, shuffled: Bool) {
        ItemActions(services: services, navigator: navigator)
            .playList(page.tracks, shuffled: shuffled, source: ItemActions.source(for: page.album))
    }

    private var libraryLabel: String { model.library.isOn ? "Remove from library" : "Save to library" }

    private func toggleLibrary() {
        if services.session.isSignedIn {
            model.toggleLibrary(api: services.api)
        } else {
            navigator.signIn()
        }
    }
}
