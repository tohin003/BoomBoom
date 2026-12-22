import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

/// A playlist: the cover over its own colours, title, author, Play and Shuffle, the songs (more as you scroll), then
/// shelves.
struct PlaylistScreen: View {
    let id: String

    @Environment(AppServices.self) private var services
    @Environment(\.boomNavigator) private var navigator
    @State private var model: PlaylistModel
    @State private var songs = SongList()
    #if os(macOS)
    @State private var tracker = ScrollTracker()
    #else
    @State private var width: CGFloat = 0
    @State private var card: Paged<PlaylistPage>?
    #endif
    /// The editor is up (the listener's own playlists only).
    @State private var isEditing = false
    @Environment(\.dismiss) private var dismiss

    init(id: String) {
        self.id = id
        _model = State(initialValue: PlaylistModel(id: id))
        #if os(iOS)
        if case .playlist(let playlist) = TappedCard.last, playlist.id == id {
            _card = State(initialValue: Paged(content: PlaylistPage(playlist: playlist), more: .end))
        }
        #endif
    }

    var body: some View {
        page
            .task { model.loadIfNeeded(api: services.api) }
            .sheet(isPresented: $isEditing) {
                if let page = model.state.value?.content {
                    PlaylistEditorSheet(
                        page: page,
                        onChanged: { Task { await model.refresh(api: services.api) } },
                        // The playlist is gone: leave its page.
                        onDeleted: { dismiss() })
                }
            }
    }

    #if os(macOS)
    private var page: some View {
        LoadStateView(state: model.state, style: .collection, retry: { model.retry(api: services.api) }) { list in
            let page = list.content
            ZStack(alignment: .top) {
                CollectionBackdrop(artwork: page.playlist.artwork, tracker: tracker)
                ScrollView {
                    TrackPageStack {
                        header(page, continuation: list.more.token)
                        let source = ItemActions.source(for: page.playlist)
                        #if os(macOS)
                        TrackTable(page.tracks, source: source)
                        #else
                        let context = PlayContext.growing(songs.holding(page.tracks), source: source)
                        // Append-only, and songs may repeat: rows are keyed by position.
                        ForEach(Array(page.tracks.enumerated()), id: \.offset) { _, track in
                            SongRow(track, context: context, showsKind: false)
                        }
                        #endif
                        if list.more != .end {
                            let loadMore = LoadMoreRow(more: list.more) {
                                model.loadMore(api: services.api)
                            }
                            #if os(macOS)
                            LazyVStack { loadMore }
                            #else
                            loadMore
                            #endif
                        } else if page.tracks.isEmpty {
                            MessageView("This playlist is empty")
                        }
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
        .modifier(TrackedTitle(title: model.state.value?.content.playlist.title ?? "", tracker: tracker))
    }

    private func header(_ page: PlaylistPage, continuation: String?) -> some View {
        CollectionHeader(artwork: page.playlist.artwork, title: page.playlist.title, description: page.description) {
            lines(page)
        } actions: {
            let download = download(page, continuation: continuation)
            VStack(spacing: 0) {
                CollectionActions(play: { play(page, shuffled: $0) }) {
                    if page.isEditable {
                        CircleIconButton("pencil", label: "Edit playlist") { isEditing = true }
                    } else {
                        CircleIconButton(
                            model.saved.isOn ? "checkmark" : "plus", label: savedLabel, isActive: model.saved.isOn,
                            action: toggleSaved)
                    }
                    CollectionDownloadButton(source: download)
                    CircleMenuButton(item: .playlist(page.playlist))
                }
                CollectionDownloadStatus(source: download)
            }
        }
    }
    #else
    private var page: some View {
        ArrivingCollection(state: model.state, card: card, retry: { model.retry(api: services.api) }) { list, part in
            let page = list.content
            let download = download(page, continuation: list.more.token)
            CollectionList(
                artwork: page.playlist.artwork, title: page.playlist.title, description: page.description,
                shelves: page.shelves, closing: list.more == .end && !page.tracks.isEmpty ? closing(page) : nil,
                download: download, width: width, part: part, play: { play(page, shuffled: $0) }
            ) {
                lines(page)
            } songs: {
                let context = PlayContext.growing(
                    songs.holding(page.tracks), source: ItemActions.source(for: page.playlist))
                // Songs may repeat: rows are keyed by position.
                ForEach(Array(page.tracks.enumerated()), id: \.offset) { index, track in
                    CollectionSongRow(song: track, context: context, editable: page.isEditable ? model : nil)
                        .onAppear {
                            // Asked for before the end shows, so that a flick runs on; `LoadMoreRow` has the rest.
                            if index + 25 >= page.tracks.count, case .ready = list.more {
                                model.loadMore(api: services.api)
                            }
                        }
                }
                if list.more != .end {
                    LoadMoreRow(more: list.more) { model.loadMore(api: services.api) }
                        .clearListRow()
                } else if page.tracks.isEmpty {
                    MessageView("This playlist is empty")
                        .clearListRow()
                }
            }
            .refreshable { await model.refresh(api: services.api) }
            .toolbar {
                if part == .whole {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        if page.isEditable {
                            Button("Edit playlist", systemImage: "pencil") { isEditing = true }
                        } else {
                            Button(savedLabel, systemImage: model.saved.isOn ? "checkmark" : "plus", action: toggleSaved)
                                .tint(model.saved.isOn ? BoomColor.accent : BoomColor.textPrimary)
                        }
                        CollectionDownloadButton(source: download)
                        Menu("More actions", systemImage: "ellipsis") { ItemMenu(.playlist(page.playlist)) }
                    }
                }
            }
        }
        .inlineTitle()
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .alert(
            "Couldn't remove the song", isPresented: Binding(
                get: { model.removalNotice != nil }, set: { if !$0 { model.removalNotice = nil } }),
            presenting: model.removalNotice
        ) { _ in
            Button("OK") {}
        } message: { notice in
            Text(notice)
        }
    }

    /// "50 songs, 3 hours, 2 minutes".
    private func closing(_ page: PlaylistPage) -> String? {
        page.statsText?.replacingOccurrences(of: " • ", with: ", ")
    }
    #endif

    @ViewBuilder
    private func lines(_ page: PlaylistPage) -> some View {
        if let author = page.authorName {
            HStack(spacing: 6) {
                if let artwork = page.authorArtwork {
                    ArtworkView(artwork, width: 22, isCircle: true)
                }
                Text(author)
                    .font(.system(.subheadline))
                    .foregroundStyle(BoomColor.textPrimary)
            }
            .frame(minHeight: 28)
        }
        if let facts = page.statsText ?? page.playlist.detailText {
            Text(facts)
        }
    }

    private func download(_ page: PlaylistPage, continuation: String?) -> CollectionDownloadSource {
        CollectionDownloadSource(
            kind: .playlist, entry: DownloadCollector.entry(for: page), songs: page.tracks, continuation: continuation)
    }

    private func play(_ page: PlaylistPage, shuffled: Bool) {
        ItemActions(services: services, navigator: navigator)
            .playList(page.tracks, shuffled: shuffled, source: ItemActions.source(for: page.playlist))
    }

    private var savedLabel: String { model.saved.isOn ? "Remove from library" : "Save to library" }

    private func toggleSaved() {
        if services.session.isSignedIn {
            model.toggleSaved(api: services.api)
        } else {
            navigator.signIn()
        }
    }
}
