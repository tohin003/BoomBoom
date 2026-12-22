import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

/// The one sheet the Library can have up.
private enum LibrarySheet: Identifiable {
    case newPlaylist
    case edit(PlaylistItem)

    var id: String {
        switch self {
        case .newPlaylist: "new"
        case .edit(let playlist): "edit:" + playlist.id
        }
    }
}

/// What starts a (re)load: the section, the sign-in, and the Retry button.
private struct LibraryLoadKey: Hashable {
    var section: LibrarySection
    var revision: Int
    var isSignedIn: Bool
    var retry: Int
}

/// One section of the Library: the listener's playlists, songs, albums, artists or subscriptions.
struct LibraryScreen: View {
    @Environment(AppServices.self) private var services
    @Environment(\.boomNavigator) private var navigator
    @Environment(\.tabReselect) private var reselect
    #if os(macOS)
    @AppStorage("library.showsGrid") private var showsGrid = true
    #else
    @AppStorage("library.showsGrid") private var showsGrid = false
    #endif
    #if os(iOS)
    @State private var model = LibraryModel.shared
    #else
    @State private var model = LibraryModel()
    #endif
    @State private var songs = SongList()
    private let section: LibrarySection
    @State private var sheet: LibrarySheet?
    @State private var playlistToDelete: PlaylistItem?
    @State private var retryCount = 0

    private var api: any MusicAPI { services.api }

    init(section: LibrarySection) {
        self.section = section
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                stack {
                    Color.clear.frame(height: 0).id("top")
                    if services.session.isSignedIn {
                        signedInContent
                    } else {
                        SignedOutView(
                            title: "Your music, all in one place",
                            message: "Your playlists, liked songs, albums and artists come from your own account. "
                                + "Sign in to see them here.")
                    }
                }
                #if os(macOS)
                .pageTitle(section.title)
                #endif
                .padding(.bottom, 24)
            }
            .refreshable {
                guard services.session.isSignedIn else { return }
                await model.refresh(section, api: api)
            }
            .onChange(of: reselect) {
                withAnimation { proxy.scrollTo("top", anchor: .top) }
            }
        }
        .background(BoomColor.background.ignoresSafeArea())
        #if os(iOS)
        .navigationTitle(section.title)
        .inlineTitle()
        #endif
        .toolbar {
            if canShowGrid {
                ToolbarItem(placement: .barTrailing) { layoutToggle }
            }
        }
        .task(id: LibraryLoadKey(
            section: section, revision: services.session.revision, isSignedIn: services.session.isSignedIn,
            retry: retryCount)
        ) {
            model.sync(revision: services.session.revision)
            guard services.session.isSignedIn else { return }
            await model.loadIfNeeded(section, api: api)
        }
        .onDisappear { model.cancelLoadingMore() }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .newPlaylist:
                NewPlaylistSheet { id in
                    Task { await model.refresh(.playlists, api: api) }
                    navigator.open(BrowseEndpoint(browseId: id, pageType: .playlist))
                }
            case .edit(let playlist):
                PlaylistEditorLoader(playlist: playlist) {
                    Task { await model.refresh(.playlists, api: api) }
                }
            }
        }
        .confirmationDialog(
            playlistToDelete.map { "Delete “\($0.title)”?" } ?? "Delete this playlist?",
            isPresented: Binding(get: { playlistToDelete != nil }, set: { if !$0 { playlistToDelete = nil } }),
            titleVisibility: .visible, presenting: playlistToDelete
        ) { playlist in
            Button("Delete", role: .destructive) {
                let playlists = services.playlists
                Task {
                    await model.deletePlaylist(playlist, api: api)
                    // Its songs may no longer be in any playlist (a refused delete is read again harmlessly).
                    await playlists.refresh()
                }
            }
        } message: { _ in
            Text("The playlist and the order of its songs will be gone. The songs themselves stay on BoomBoom.")
        }
        .alert(
            model.notice?.title ?? "", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } }),
            presenting: model.notice
        ) { _ in
            Button("OK") {}
        } message: { notice in
            Text(notice.message)
        }
    }

    // MARK: Signed in

    @ViewBuilder
    private var signedInContent: some View {
        switch model.state(of: section) {
        case .loading:
            LoadingView(.list).padding(.top, 8)
        case .failed(let message):
            PageErrorView(message) { retryCount += 1 }
        case .loaded(let content):
            loaded(content.hiding(services.listening.sharedPlaylists))
        }
    }

    private var layoutToggle: some View {
        Button(
            DeviceText.title(showsGrid ? "Show as list" : "Show as grid"),
            systemImage: showsGrid ? "list.bullet" : "square.grid.2x2"
        ) {
            showsGrid.toggle()
        }
        .help(DeviceText.title(showsGrid ? "Show as list" : "Show as grid"))
        // The toolbar's own look: the Mac's pages take the chrome off the buttons inside them.
        .buttonStyle(.automatic)
        .sensoryFeedback(.selection, trigger: showsGrid)
    }

    /// Songs are always a list, and an empty section has nothing to lay out.
    private var canShowGrid: Bool {
        section != .songs && services.session.isSignedIn && model.state(of: section).content?.hiding(services.listening.sharedPlaylists).items.isEmpty == false
    }

    @ViewBuilder
    private func loaded(_ content: LibraryContent) -> some View {
        if section == .playlists {
            #if os(iOS)
            // The Mac's window has it in the toolbar and the sidebar.
            PinnedRow(kind: .newPlaylist) { sheet = .newPlaylist }
                .rowHairline()
            #endif
            PinnedRow(kind: .likedMusic) {
                navigator.open(BrowseEndpoint(browseId: "LM", pageType: .playlist))
            }
            .rowHairline(isShown: !showsGrid && !content.items.isEmpty)
        }
        if content.items.isEmpty {
            MessageView(
                emptyTitle, message: emptyMessage, systemImage: section.symbol)
        } else if showsGrid && section != .songs {
            LibraryGrid(items: content.items, onEdit: { sheet = .edit($0) }, onDelete: { playlistToDelete = $0 })
                .padding(.top, 8)
        } else {
            let source = QueueSource(kind: .library, label: "Library", title: "Songs")
            #if os(macOS)
            if section == .songs {
                TrackTable(content.songs, source: source)
            } else {
                ForEach(content.items) { item in
                    row(item, songs: songs, source: source)
                }
            }
            #else
            let songs = songs.holding(content.songs)
            ForEach(content.items) { item in
                row(item, songs: songs, source: source)
                    .rowHairline(isShown: item.id != content.items.last?.id, isVideo: item.isVideo)
            }
            #endif
        }
        if content.continuation != nil {
            let more = LoadMoreRow(token: content.continuation, isLoading: model.loadingMore.contains(section)) {
                model.loadMore(section, api: api)
            }
            if section == .songs {
                // Lazy: their stack is not, and would ask for more before it is scrolled to.
                LazyVStack { more }
            } else {
                more
            }
        }
    }

    /// The songs' table brings its own lazy stack; the other sections' rows need one here.
    @ViewBuilder
    private func stack(@ViewBuilder _ content: () -> some View) -> some View {
        if section == .songs {
            PageStack(alignment: .leading, content: content)
        } else {
            LazyVStack(alignment: .leading, spacing: 0, content: content)
        }
    }

    @ViewBuilder
    private func row(_ item: MusicItem, songs: SongList, source: QueueSource) -> some View {
        switch item {
        case .playlist(let playlist) where playlist.isOwn:
            OwnPlaylistRow(
                playlist: playlist, onEdit: { sheet = .edit(playlist) }, onDelete: { playlistToDelete = playlist })
        case .song:
            ItemRow(item, context: .growing(songs, source: source), showsKind: false)
        default:
            // "Album" may also be "Single" or "EP"; the other sections hold one kind.
            ItemRow(item, showsKind: section == .albums)
        }
    }

    private var emptyTitle: String {
        switch section {
        case .playlists: "No playlists yet"
        case .songs: "No songs yet"
        case .albums: "No albums yet"
        case .artists: "No artists yet"
        case .subscriptions: "No subscriptions yet"
        }
    }

    private var emptyMessage: String {
        switch section {
        case .playlists: "Playlists you make or save show up here."
        case .songs: "Songs you add to your library show up here."
        case .albums: "Albums you add to your library show up here."
        case .artists: "Artists you follow show up here."
        case .subscriptions: "Channels you subscribe to show up here."
        }
    }
}

/// The items two across, with the listener's own playlists carrying Edit and Delete in their menu.
private struct LibraryGrid: View {
    let items: [MusicItem]
    let onEdit: (PlaylistItem) -> Void
    let onDelete: (PlaylistItem) -> Void
    @State private var width: CGFloat = 0

    var body: some View {
        let spacing: CGFloat = 12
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
                if case .playlist(let playlist) = item, playlist.isOwn {
                    OwnPlaylistCard(
                        playlist: playlist, width: cover, onEdit: { onEdit(playlist) },
                        onDelete: { onDelete(playlist) })
                } else {
                    ItemCard(item, width: cover)
                }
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
