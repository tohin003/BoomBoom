#if os(macOS)
import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

/// A section of the Mac window: what its sidebar selects. Search has no row: its field sits above the list, and the
/// window shows it while the field is in use.
enum WindowSection: Hashable {
    case home, explore
    case library(LibrarySection)
    case downloads, topSongs, history
    /// One of the listener's playlists, by browse id ("LM" is Liked music).
    case playlist(String)
    case search

    /// The library's sections share one page, so switching between them keeps what each has loaded.
    var rootKey: String {
        switch self {
        case .library: "library"
        case .playlist(let id): "playlist:" + id
        default: String(describing: self)
        }
    }

    /// The toolbar's title over a section's first page, for the pages that have no heading of their own. The others
    /// name themselves, and so do the pages pushed on top: the toolbar shows a page's name once its heading has
    /// scrolled away, so the name never shows twice.
    var title: String? {
        switch self {
        case .home: "Home"
        case .explore: "Explore"
        case .library(let section): section.title
        case .downloads, .topSongs, .history, .playlist, .search: nil
        }
    }
}

/// The Mac window's navigation: the section the sidebar shows and the one stack of pages over it.
@MainActor
@Observable
final class WindowRouter {
    private(set) var section: WindowSection
    var path: [BrowseRoute]
    /// Goes up each time the first page is made afresh: another section's page, or ⌘R on it.
    private(set) var rootVersion = 0
    /// ⌘R makes the page on top again, which loads it afresh: one count per pushed page.
    private(set) var reloads: [BrowseRoute: Int] = [:]

    init(start: BrowseStart) {
        switch start {
        case .tab(.home), .settings: section = .home; path = []
        case .tab(.explore): section = .explore; path = []
        case .tab(.library): section = .library(.playlists); path = []
        case .search: section = .search; path = []
        case .page(let endpoint): section = .home; path = [.page(endpoint)]
        case .charts: section = .explore; path = [.charts]
        case .moods: section = .explore; path = [.moods]
        case .downloads: section = .downloads; path = []
        case .topSongs: section = .topSongs; path = []
        case .history: section = .history; path = []
        }
    }

    /// A sidebar choice: that section's first page, whatever was pushed before.
    func show(_ new: WindowSection) {
        guard new != section || !path.isEmpty else { return }
        if new.rootKey != section.rootKey { rootVersion += 1 }
        section = new
        path = []
    }

    /// The stack's path. A link clicked twice before its page slides in would push that page twice: the second is
    /// dropped, as in `push(_:)`.
    var pathBinding: Binding<[BrowseRoute]> {
        Binding(get: { self.path }, set: { new in
            let old = self.path
            if new.count == old.count + 1, new.dropLast().elementsEqual(old), new.last == old.last { return }
            self.path = new
        })
    }

    func push(_ route: BrowseRoute) {
        guard path.last != route else { return }
        path.append(route)
    }

    func back() {
        if !path.isEmpty { path.removeLast() }
    }

    func reload() {
        if let top = path.last {
            reloads[top, default: 0] += 1
        } else {
            rootVersion += 1
        }
    }
}

/// Whether the window's sidebar shows, and if not, who hid it: the listener (its button, ⌃⌘S) or the room (the side
/// panel opened in a narrow window). Changed only by `next(_:)`, so the room gives back only what the room took.
enum SidebarState: Equatable {
    case shown
    case hiddenByListener
    case hiddenForRoom

    enum Event {
        /// The side panel leaves the pages too little room, or no longer does.
        case crowded(Bool)
        /// The sidebar's button or menu item.
        case button(show: Bool)
    }

    func next(_ event: Event) -> SidebarState {
        switch (self, event) {
        case (.shown, .crowded(true)): .hiddenForRoom
        case (.hiddenForRoom, .crowded(false)): .shown
        case (_, .crowded): self
        case (_, .button(let show)): show ? .shown : .hiddenByListener
        }
    }

    var columns: NavigationSplitViewVisibility { self == .shown ? .all : .detailOnly }
}

/// What the app's menus can ask of the window in front (see `BrowseCommands`).
struct WindowActions {
    var canGoBack: Bool
    var back: @MainActor () -> Void
    var reload: @MainActor () -> Void
    var search: @MainActor () -> Void
    /// Nil while signed out: a playlist needs an account.
    var newPlaylist: (@MainActor () -> Void)?
}

extension FocusedValues {
    @Entry var browseWindow: WindowActions?
}

/// The Mac app's window: a sidebar (search, Home, Explore, the library, the listener's playlists, the account) and
/// one navigation stack beside it, with the player floating over the bottom of the pages.
///
/// Like `BrowseShell`, it reads the `boomNavigator` the app set and hands its pages a copy whose `open` pushes onto
/// the stack; the other actions (equaliser, save to playlist, sign-in) pass through untouched.
public struct BrowseWindow<PlayerBar: View>: View {
    private let start: BrowseStart
    private let willOpen: (@MainActor () -> Void)?
    private let isCrowded: Bool
    private let isCovered: Bool
    private let playerBar: () -> PlayerBar
    @Binding private var request: BrowseEndpoint?

    @Environment(AppServices.self) private var services
    @Environment(\.boomNavigator) private var incoming
    @Environment(\.openSettings) private var openSettings
    @State private var router: WindowRouter
    @State private var search: SearchModel?
    @State private var playlists = SidebarPlaylists()
    @State private var home = WindowHome()
    @State private var isMakingPlaylist = false
    @State private var barHeight: CGFloat = 0
    @State private var sidebar = SidebarState.shown
    /// The sidebar's width, which the player bar over the pages keeps clear of.
    @State private var sidebarWidth: CGFloat = 0
    @FocusState private var isSearchFocused: Bool
    /// Says when an album or playlist could not be collected for downloading, or was cut at the song limit.
    private var collector: DownloadCollector { DownloadCollector.shared }

    /// The gap between the floating player and the window's edges.
    private static var barMargin: CGFloat { 12 }

    /// - Parameters:
    ///   - start: The section or page shown first.
    ///   - request: A page asked for from outside the window (another window, the menu bar): the window opens it
    ///     and sets this back to nil.
    ///   - willOpen: Called before `navigator.open` pushes a page, so the app can close a player that covers it.
    ///   - isCrowded: True while something beside the window (the app's side panel) leaves the pages too little
    ///     room: the sidebar hides, and comes back when it turns false unless the listener hid it meanwhile. The
    ///     sidebar's button still shows it.
    ///   - isCovered: True while the app's full Now Playing lies over the whole window: the toolbar keeps only the
    ///     window's own buttons, so no page title, sidebar button or Back shows over it.
    ///   - playerBar: Always drawn, floating over the bottom of the pages; it draws its own glass, and its own look
    ///     for when nothing is loaded. The pages keep their last rows clear of whatever height it takes.
    public init(
        start: BrowseStart = .tab(.home), request: Binding<BrowseEndpoint?> = .constant(nil),
        willOpen: (@MainActor () -> Void)? = nil, isCrowded: Bool = false, isCovered: Bool = false,
        @ViewBuilder playerBar: @escaping () -> PlayerBar
    ) {
        self.start = start
        _request = request
        self.willOpen = willOpen
        self.isCrowded = isCrowded
        self.isCovered = isCovered
        self.playerBar = playerBar
        _router = State(initialValue: WindowRouter(start: start))
    }

    public var body: some View {
        NavigationSplitView(columnVisibility: columns) {
            WindowSidebar(router: router, playlists: playlists, onNewPlaylist: { isMakingPlaylist = true })
                .navigationSplitViewColumnWidth(min: 220, ideal: 230, max: 320)
                // The split view opens the column at its own narrow default otherwise (144 points), cutting the
                // section names and the account.
                .frame(minWidth: 220, idealWidth: 230)
                .onGeometryChange(for: CGFloat.self, of: \.size.width) { sidebarWidth = $0 }
                .toolbar(removing: isCovered ? .sidebarToggle : nil)
        } detail: {
            detail
                .toolbar(removing: isCovered ? .title : nil)
        }
        // Over the whole split view, beside the sidebar: inside the pages' column, a pushed page is drawn over
        // anything laid over the stack, and the bar was hidden on every page but the first.
        .overlay(alignment: .bottomTrailing) {
            floatingBar
                .padding(.leading, sidebar == .shown ? sidebarWidth : 0)
        }
        .onChange(of: isCrowded, initial: true) { _, crowded in
            withAnimation { sidebar = sidebar.next(.crowded(crowded)) }
        }
        .searchable(text: searchText, placement: .sidebar, prompt: "Search")
        .searchFocused($isSearchFocused)
        .onSubmit(of: .search) {
            router.show(.search)
            search?.submit()
        }
        // Every change of the words, typed or set (a suggestion's arrow, a launch query), as `SearchScreen` does.
        .onChange(of: search?.text) { search?.textChanged() }
        .onChange(of: isSearchFocused) { _, isFocused in
            if isFocused { router.show(.search) }
        }
        .environment(\.boomNavigator, navigator)
        .focusedSceneValue(\.browseWindow, actions)
        .task {
            guard search == nil else { return }
            let model = SearchModel(api: services.api)
            search = model
            if case .search(let query, let submitted) = start, let query, !query.isEmpty {
                model.text = query
                if submitted { model.submit() } else { isSearchFocused = true }
            }
            if start == .settings { openSettings() }
        }
        .task(id: services.session.revision) {
            await playlists.load(
                api: services.api, signedIn: services.session.isSignedIn, account: services.session.revision)
        }
        .onChange(of: request, initial: true) { _, wanted in
            guard let wanted else { return }
            request = nil
            navigator.open(wanted)
        }
        .sheet(isPresented: $isMakingPlaylist) {
            NewPlaylistSheet { id in
                Task {
                    await playlists.load(
                        api: services.api, signedIn: services.session.isSignedIn, account: services.session.revision)
                }
                router.show(.playlist(id))
            }
        }
        .alert(
            collector.notice?.title ?? "", isPresented: Binding(
                get: { collector.notice != nil }, set: { if !$0 { collector.notice = nil } }),
            presenting: collector.notice
        ) { _ in
            Button("OK") {}
        } message: { notice in
            Text(notice.message)
        }
        .toggleStyle(SwitchRowToggleStyle())
        .background(BoomColor.background)
        .preferredColorScheme(.dark)
    }

    // MARK: The pages

    private var detail: some View {
        NavigationStack(path: router.pathBinding) {
            root
                .id(RootIdentity(key: router.section.rootKey, version: router.rootVersion))
                .modifier(SectionTitle(title: router.section.title))
                .reservesShellBars()
                .pageControls()
                .navigationDestination(for: BrowseRoute.self) { route in
                    RouteScreen(route: route)
                        .id(router.reloads[route, default: 0])
                        .reservesShellBars()
                        .pageControls()
                        .navigationBarBackButtonHidden(isCovered)
                }
        }
        .environment(\.shellBarsHeight, barsHeight)
        .tint(BoomColor.textPrimary)
        .toolbar {
            if router.section == .library(.playlists), services.session.isSignedIn, !isCovered {
                ToolbarItem(placement: .primaryAction) {
                    Button("New Playlist", systemImage: "plus") { isMakingPlaylist = true }
                        .help("Make a new playlist")
                }
            }
        }
    }

    @ViewBuilder
    private var root: some View {
        switch router.section {
        case .home: HomeScreen(model: home.model(for: router.rootVersion))
        case .explore: ExploreScreen()
        case .library(let section): LibraryScreen(section: section)
        case .downloads: DownloadsScreen()
        case .topSongs: TopSongsScreen()
        case .history: HistoryScreen()
        case .playlist(let id): PlaylistScreen(id: id)
        case .search:
            if let search { WindowSearch(model: search) } else { Color.clear }
        }
    }

    private var floatingBar: some View {
        playerBar()
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { barHeight = $0 }
            .padding([.horizontal, .bottom], Self.barMargin)
    }

    /// What the pages keep clear at their bottom: the floating player and its margins.
    private var barsHeight: CGFloat {
        barHeight + Self.barMargin * 2
    }

    /// The split view's columns, from `sidebar`. The split view writes here only for the sidebar's button and menu
    /// item; a write that changes nothing is not a press.
    private var columns: Binding<NavigationSplitViewVisibility> {
        Binding(get: { sidebar.columns }, set: { new in
            guard new != sidebar.columns else { return }
            sidebar = sidebar.next(.button(show: new != .detailOnly))
        })
    }

    // MARK: Search

    private var searchText: Binding<String> {
        Binding(get: { search?.text ?? "" }, set: { new in
            guard let search, new != search.text else { return }
            search.text = new
            if !new.isEmpty { router.show(.search) }
        })
    }

    // MARK: Actions

    private var navigator: BoomNavigator {
        var copy = incoming
        let router = router
        let willOpen = willOpen
        copy.open = { endpoint in
            willOpen?()
            router.push(.page(endpoint))
        }
        return copy
    }

    private var actions: WindowActions {
        let router = router
        let isMakingPlaylist = $isMakingPlaylist
        let newPlaylist: (@MainActor () -> Void)? = { isMakingPlaylist.wrappedValue = true }
        return WindowActions(
            canGoBack: !router.path.isEmpty,
            back: { router.back() },
            reload: { router.reload() },
            search: { isSearchFocused = true },
            newPlaylist: services.session.isSignedIn ? newPlaylist : nil)
    }
}

extension View {
    /// The pages' buttons and menus without the Mac's push-button and pop-up chrome, as the iPhone draws them: a page
    /// styles the controls it means to stand out (Play, the pill buttons) itself.
    func pageControls() -> some View {
        buttonStyle(.borderless)
            .menuStyle(.button)
            .menuIndicator(.hidden)
    }
}

/// The toolbar's title for a first page that does not name itself.
private struct SectionTitle: ViewModifier {
    let title: String?

    func body(content: Content) -> some View {
        if let title { content.navigationTitle(title) } else { content }
    }
}

/// Which first page is shown, and which making of it: a change makes the page again.
private struct RootIdentity: Hashable {
    var key: String
    var version: Int
}

/// Home's model for one showing of Home. The split view makes its first page a second time as the window opens: with
/// a model of its own each time, Home asked for its feed twice.
@MainActor
final class WindowHome {
    private var kept: (version: Int, model: HomeModel)?

    func model(for version: Int) -> HomeModel {
        if let kept, kept.version == version { return kept.model }
        let model = HomeModel()
        kept = (version, model)
        return model
    }
}

/// Search in the window's pages: recent searches while the field is empty, suggestions while typing, results with
/// their filters once Return is pressed. The field itself is the sidebar's.
private struct WindowSearch: View {
    let model: SearchModel

    var body: some View {
        Group {
            switch model.mode {
            case .suggestions:
                if model.text.trimmingCharacters(in: .whitespaces).isEmpty {
                    RecentsList(model: model)
                } else {
                    SuggestionsList(model: model)
                }
            case .results:
                ResultsView(model: model)
            }
        }
        .navigationTitle(model.isShowingResults ? "Results for “\(model.results.query)”" : "Search")
        .background(BoomColor.background.ignoresSafeArea())
    }
}

/// The listener's own playlists, for the sidebar. Read when the window opens, when the sign-in changes, and after
/// the sidebar made a new one.
@MainActor
@Observable
final class SidebarPlaylists {
    /// The playlists and the account they belong to (the session's `revision`), kept together so that another
    /// account's never show.
    private var shown: (account: Int, items: [PlaylistItem]) = (0, [])
    @ObservationIgnored private var generation = 0

    var items: [PlaylistItem] { shown.items }

    /// - Parameter account: The session's `revision`. A new one drops the earlier account's playlists at once, so a
    ///   read that fails shows none rather than theirs.
    func load(api: any MusicAPI, signedIn: Bool, account: Int) async {
        generation += 1
        let request = generation
        if account != shown.account || !signedIn { shown = (account, []) }
        guard signedIn else { return }
        guard let page = try? await api.library(.playlists), request == generation else { return }
        shown = (account, page.shelves.flatMap(\.items).compactMap { item in
            if case .playlist(let playlist) = item, playlist.isOwn { return playlist }
            return nil
        })
    }
}

/// The sidebar: Home and Explore, the library's sections, the listener's playlists, and the account at the bottom.
private struct WindowSidebar: View {
    let router: WindowRouter
    let playlists: SidebarPlaylists
    let onNewPlaylist: () -> Void

    @Environment(AppServices.self) private var services

    private var selection: Binding<WindowSection?> {
        Binding(get: { router.section == .search ? nil : router.section }, set: { new in
            if let new { router.show(new) }
        })
    }

    var body: some View {
        List(selection: selection) {
            Section {
                row("Home", "house", .home)
                row("Explore", "safari", .explore)
            }
            Section("Library") {
                ForEach(LibrarySection.allCases, id: \.self) { section in
                    row(section.title, symbol(section), .library(section))
                }
                row("Downloads", "arrow.down.circle", .downloads)
                row(ListeningShelves.topTitle, "chart.bar", .topSongs)
                row("History", "clock.arrow.circlepath", .history)
            }
            if services.session.isSignedIn {
                Section {
                    row("Liked Music", "hand.thumbsup", .playlist("LM"))
                    ForEach(playlists.items) { playlist in
                        row(playlist.title, "music.note.list", .playlist(playlist.id))
                    }
                } header: {
                    HStack {
                        Text("Playlists")
                        Spacer()
                        Button("New Playlist", systemImage: "plus", action: onNewPlaylist)
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .help("Make a new playlist")
                    }
                }
            }
        }
        .safeAreaBar(edge: .bottom) {
            SidebarAccount()
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
        }
    }

    private func row(_ title: String, _ symbol: String, _ section: WindowSection) -> some View {
        Label(title, systemImage: symbol)
            .lineLimit(1)
            .tag(section)
    }

    private func symbol(_ section: LibrarySection) -> String {
        switch section {
        case .playlists: "music.note.list"
        case .songs: "music.note"
        case .albums: "square.stack"
        case .artists: "music.microphone"
        case .subscriptions: "person.2"
        }
    }
}

/// The account at the foot of the sidebar: who is signed in, with a menu to switch, add, sign out and reach Settings.
private struct SidebarAccount: View {
    @Environment(AppServices.self) private var services
    @Environment(\.boomNavigator) private var navigator
    @Environment(\.openSettings) private var openSettings
    @State private var signingOut: SessionAccount?

    var body: some View {
        let session = services.session
        let hasAccount = session.isSignedIn || !session.accounts.isEmpty
        Menu {
            if !session.accounts.isEmpty {
                Section {
                    ForEach(session.accounts) { entry in
                        Button {
                            guard !entry.isActive else { return }
                            Task { await session.switchAccount(to: entry.id) }
                        } label: {
                            let name = entry.account?.name ?? "Google account"
                            if entry.isActive { Label(name, systemImage: "checkmark") } else { Text(name) }
                            if let handle = entry.account?.handle { Text(handle) }
                        }
                    }
                }
            }
            Section {
                if !session.isSignedIn {
                    Button("Sign In…", systemImage: "person.crop.circle") { navigator.signIn() }
                }
                if hasAccount, session.canAddAccount {
                    Button("Add Another Account…", systemImage: "person.crop.circle.badge.plus") {
                        navigator.addAccount()
                    }
                }
                if let active = session.accounts.first(where: \.isActive), session.isSignedIn {
                    Button("Sign Out…", systemImage: "rectangle.portrait.and.arrow.right") { signingOut = active }
                }
            }
            Section {
                Button("Settings…", systemImage: "gearshape") { openSettings() }
            }
        } label: {
            HStack(spacing: 10) {
                avatar
                VStack(alignment: .leading, spacing: 1) {
                    Text(session.account?.name ?? (session.isSignedIn ? "Signed in" : "Sign In"))
                        .font(.system(.body, weight: .medium))
                        .foregroundStyle(BoomColor.textPrimary)
                        .lineLimit(1)
                    Text(session.account?.handle
                        ?? (session.isSignedIn ? "Google account" : "To see your library"))
                        .font(.caption)
                        .foregroundStyle(BoomColor.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(BoomColor.textTertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityLabel("Account and settings")
        .confirmationDialog(
            signingOut?.account.map { "Sign out of \($0.name)?" } ?? "Sign out of this account?",
            isPresented: Binding(get: { signingOut != nil }, set: { if !$0 { signingOut = nil } }),
            titleVisibility: .visible, presenting: signingOut
        ) { entry in
            Button("Sign Out", role: .destructive) {
                Task { await services.session.signOut(accountID: entry.id) }
            }
        } message: { entry in
            Text(AccountsSection.signOutMessage(for: entry, session: services.session))
        }
    }

    @ViewBuilder
    private var avatar: some View {
        if let account = services.session.account {
            ArtworkView(account.artwork, width: 28, isCircle: true)
        } else {
            Image(systemName: services.session.isSignedIn ? "person.crop.circle.fill" : "person.crop.circle")
                .font(.system(size: 24))
                .foregroundStyle(BoomColor.textSecondary)
                .frame(width: 28, height: 28)
        }
    }
}

/// The app's menu entries for browsing: New Playlist (⌘N) in the File menu, Search (⌘F) in the Edit menu, and
/// Back (⌘[), Reload Page (⌘R) and the sidebar's switch in the View menu. They act on the window in front. There is
/// one window, as in Music, so New Playlist takes the place of New Window.
public struct BrowseCommands: Commands {
    @FocusedValue(\.browseWindow) private var window

    public init() {}

    public var body: some Commands {
        SidebarCommands()
        CommandGroup(replacing: .newItem) {
            Button("New Playlist…") { window?.newPlaylist?() }
                .keyboardShortcut("n")
                .disabled(window?.newPlaylist == nil)
        }
        CommandGroup(after: .textEditing) {
            Button("Search") { window?.search() }
                .keyboardShortcut("f")
                .disabled(window == nil)
        }
        CommandGroup(before: .sidebar) {
            Button("Back") { window?.back() }
                .keyboardShortcut("[")
                .disabled(window?.canGoBack != true)
            Button("Reload Page") { window?.reload() }
                .keyboardShortcut("r")
                .disabled(window == nil)
            Divider()
        }
    }
}

/// Settings, as the Mac app's Settings window (⌘,) shows it. Its Downloads entry opens in the window.
public struct BrowseSettings: View {
    private let extra: SettingsExtra?

    public init() {
        extra = nil
    }

    /// - Parameters:
    ///   - title: The heading of a section of the app's own, after Playback (the notch's, which this package
    ///     cannot import).
    ///   - rows: That section's rows.
    public init(section title: String, @ViewBuilder rows: () -> some View) {
        extra = SettingsExtra(title: title, rows: AnyView(rows()))
    }

    public var body: some View {
        NavigationStack {
            SettingsScreen(extra: extra)
                .pageControls()
                .navigationDestination(for: BrowseRoute.self) { RouteScreen(route: $0).pageControls() }
        }
        // A fixed width, as Mac settings windows have; without it the form asks for 900 points.
        .frame(width: 600)
        .frame(minHeight: 560, idealHeight: 680)
        .toggleStyle(SwitchRowToggleStyle())
        .background(BoomColor.background)
        .tint(BoomColor.accent)
        .preferredColorScheme(.dark)
    }
}
#endif

