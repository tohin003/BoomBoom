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

/// The Library tab: the listener's playlists, songs, albums, artists and subscriptions.
struct LibraryScreen: View {
    @Environment(AppServices.self) private var services
    @Environment(\.boomNavigator) private var navigator
    @Environment(\.tabReselect) private var reselect
    @AppStorage("library.showsGrid") private var showsGrid = false
    @State private var model = LibraryModel()
    @State private var chosenSection = LibrarySection.playlists
    /// Set on the Mac, where the window's sidebar picks the section: the page shows that one alone, without the
    /// section pills, and Downloads and the top songs have sidebar rows of their own. Nil: the iPhone's tab.
    private let fixedSection: LibrarySection?
    @State private var sheet: LibrarySheet?
    @State private var playlistToDelete: PlaylistItem?
    @State private var retryCount = 0

    private var api: any MusicAPI { services.api }
    private var section: LibrarySection { fixedSection ?? chosenSection }

    init(section: LibrarySection? = nil) {
        fixedSection = section
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 0).id("top")
                    if fixedSection == nil {
                        // First, and signed out too: downloads are on the phone and play without a connection.
                        DownloadsEntryRow()
                            .padding(.top, 4)
                        // Also from the phone alone: the listener's own top songs.
                        TopSongsSection()
                    }
                    if services.session.isSignedIn {
                        signedInContent
                    } else {
                        SignedOutView(
                            title: "Your music, all in one place",
                            message: "Your playlists, liked songs, albums and artists come from your own account. "
                                + "Sign in to see them here.")
                    }
                }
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
        #if os(iOS)
        .safeAreaInset(edge: .top, spacing: 0) {
            LibraryTopBar().background(BoomColor.background)
        }
        #endif
        .background(BoomColor.background.ignoresSafeArea())
        .hidesNavigationBar()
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
        if fixedSection == nil {
            ChipBar(LibrarySection.allCases, selection: section, title: \.title) { chosen in
                guard chosen != section else { return }
                model.cancelLoadingMore()
                chosenSection = chosen
            }
            .padding(.vertical, 4)
        }
        switch model.state(of: section) {
        case .loading:
            LoadingView(.list).padding(.top, 8)
        case .failed(let message):
            PageErrorView(message) { retryCount += 1 }
        case .loaded(let content):
            loaded(content)
        }
    }

    private var layoutToggle: some View {
        HStack {
            Spacer()
            Button {
                showsGrid.toggle()
            } label: {
                Image(systemName: showsGrid ? "list.bullet" : "square.grid.2x2")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(BoomColor.textSecondary)
                    .frame(width: BoomMetrics.minimumTarget, height: 36)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(showsGrid ? "Show as list" : "Show as grid")
        }
        .padding(.trailing, 8)
    }

    @ViewBuilder
    private func loaded(_ content: LibraryContent) -> some View {
        if section != .songs && !content.items.isEmpty {
            layoutToggle
        }
        if section == .playlists {
            PinnedRow(kind: .newPlaylist) { sheet = .newPlaylist }
            PinnedRow(kind: .likedMusic) {
                navigator.open(BrowseEndpoint(browseId: "LM", pageType: .playlist))
            }
        }
        if content.items.isEmpty {
            MessageView(
                emptyTitle, message: emptyMessage, systemImage: emptyImage)
        } else if showsGrid && section != .songs {
            LibraryGrid(items: content.items, onEdit: { sheet = .edit($0) }, onDelete: { playlistToDelete = $0 })
                .padding(.top, 8)
        } else {
            let songs = content.songs
            let source = QueueSource(kind: .library, label: "Library", title: "Songs")
            ForEach(content.items) { item in
                row(item, songs: songs, source: source)
            }
        }
        if content.continuation != nil {
            LoadMoreRow(token: content.continuation, isLoading: model.loadingMore.contains(section)) {
                model.loadMore(section, api: api)
            }
        }
    }

    @ViewBuilder
    private func row(_ item: MusicItem, songs: [Song], source: QueueSource) -> some View {
        switch item {
        case .playlist(let playlist) where playlist.isOwn:
            OwnPlaylistRow(
                playlist: playlist, onEdit: { sheet = .edit(playlist) }, onDelete: { playlistToDelete = playlist })
        case .song:
            ItemRow(item, context: .list(songs, source: source), showsKind: false)
        default:
            ItemRow(item)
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

    private var emptyImage: String {
        switch section {
        case .playlists: "music.note.list"
        case .songs: "music.note"
        case .albums: "square.stack"
        case .artists, .subscriptions: "person.2"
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
