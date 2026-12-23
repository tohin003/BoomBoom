import BoomDesign
import BoomModels
import BoomPlayer
import FeatureBrowse
import FeatureNotch
import FeaturePlayer
import SwiftUI

/// The main window: the browsing frame with the player bar floating over its pages, the side panel (Up Next, Lyrics,
/// Related) at its right, and the full Now Playing over all of it.
struct MacRootView: View {
    let app: MacAppDelegate

    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @State private var sheet: MacSheet?

    var body: some View {
        @Bindable var links = app.links
        ZStack {
            BrowseWindow(
                start: Diagnostics.launchStart, request: $links.pageToOpen,
                willOpen: { links.isNowPlayingOpen = false },
                isPanelOpen: { links.panel != nil }, cover: { links.nowPlaying }
            ) {
                MacPlayerBar(panel: $links.panel, onOpenNowPlaying: { links.isNowPlayingOpen = true })
            } sidePanel: {
                MacPlayerPanel(panel: $links.panel)
            }
            UpdateHolder(links: links, updates: app.model.updates)
            NowPlayingHolder(links: links)
        }
        // While the window cannot be seen, nothing in it follows the clock or animates.
        .watchesOnScreen()
        .modifier(LeastSize(links: links))
        .presentsSheets($sheet, app: app)
        .onAppear {
            let openWindow = openWindow
            app.openMainWindow = { openWindow(id: MacAppDelegate.mainWindowID) }
        }
        .task {
            // Diagnostic launches can open a screen without a click: -BoomShow player | upnext | lyrics | related |
            // equalizer | signin | settings | newplaylist | save (Save to Playlist, for the playing song) |
            // editplaylist (the playlist editor on a made-up playlist, which needs no account) | about.
            guard let show = UserDefaults.standard.string(forKey: "BoomShow") else { return }
            try? await Task.sleep(for: Diagnostics.showDelay)
            switch show {
            case "player": links.isNowPlayingOpen = true
            case "upnext": links.panel = .upNext
            case "lyrics": links.panel = .lyrics
            case "related": links.panel = .related
            case "equalizer": openWindow(id: MacAppDelegate.equalizerWindowID)
            case "signin": sheet = .signIn(profile: app.model.browser.activeProfileID)
            case "settings": openSettings()
            case "about": showAboutPanel()
            case "newplaylist": sheet = .newPlaylist
            case "save": sheet = .saveToPlaylist(app.model.services.player.current.map { [$0] } ?? [])
            case "editplaylist":
                if let page = try? await PreviewMusicAPI(delays: false).playlist(id: "LM") { sheet = .editPlaylist(page) }
            default: break
            }
        }
    }
}

// Both apart from the root's body, which would make the whole window again for each step of Now Playing's way: a binding
// made there counts as read there.

private struct NowPlayingHolder: View {
    @Bindable var links: MacLinks

    var body: some View {
        MacNowPlaying(isPresented: $links.isNowPlayingOpen, onCovered: links.nowPlayingArrived)
    }
}

/// The question about a newer version waits until Now Playing is gone.
private struct UpdateHolder: View {
    let links: MacLinks
    let updates: UpdateStore

    var body: some View {
        ZStack {
            if links.nowPlaying == .none { UpdateCard(updates: updates) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }
}

private struct LeastSize: ViewModifier {
    let links: MacLinks

    func body(content: Content) -> some View {
        // Under the toolbar, which is 20 points higher than the bare title bar left once Now Playing covers the window:
        // the least height stays the same, so the toolbar's return does not make the smallest window grow.
        content.frame(minWidth: 900, minHeight: links.nowPlaying == .full ? 600 : 580)
    }
}

/// The Settings window (⌘,): the same settings as on the iPhone, and the notch's. Pages it opens show in the main
/// window.
struct MacSettingsRoot: View {
    let app: MacAppDelegate
    @State private var sheet: MacSheet?

    var body: some View {
        BrowseSettings(notchTitle: NotchSettings.sectionTitle, showDownloads: { app.showMainWindow() }) {
            NotchSettingsRows()
        }
            .presentsSheets($sheet, app: app)
    }
}

/// The sheets any page can ask for, shown on the window that asked.
enum MacSheet: Identifiable {
    /// Google's sign-in, into this browser profile: the active one, or a new one for another account.
    case signIn(profile: String)
    case saveToPlaylist([Song])
    /// Only for `-BoomShow newplaylist`: the window's own New Playlist (⌘N) shows the same form.
    case newPlaylist
    /// Only for `-BoomShow editplaylist`: the Library's own Edit shows the same form, inside the main window.
    case editPlaylist(PlaylistPage)

    var id: String {
        switch self {
        case .signIn(let profile): "signIn:" + profile
        case .saveToPlaylist(let songs): "save:" + songs.map(\.videoId).joined(separator: ",")
        case .newPlaylist: "newPlaylist"
        case .editPlaylist(let page): "edit:" + page.playlist.id
        }
    }
}

extension View {
    /// Gives a window's pages the app's services and a navigator, and shows the sheets that navigator asks for.
    func presentsSheets(_ sheet: Binding<MacSheet?>, app: MacAppDelegate) -> some View {
        modifier(SheetPresenter(sheet: sheet, app: app))
    }
}

private struct SheetPresenter: ViewModifier {
    @Binding var sheet: MacSheet?
    let app: MacAppDelegate

    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        let model = app.model
        let services = app.windowServices
        content
            .environment(services)
            .environment(model.updates)
            .environment(\.boomNavigator, navigator)
            .sheet(item: $sheet) { sheet in
                switch sheet {
                case .signIn(let profile):
                    SignInSheet(browser: model.browser, session: services.session, profile: profile)
                case .saveToPlaylist(let songs):
                    SaveToPlaylistSheet(songs: songs)
                        .environment(services)
                        .environment(\.boomNavigator, navigator)
                case .newPlaylist:
                    NewPlaylistSheet { _ in }
                        .environment(services)
                case .editPlaylist(let page):
                    PlaylistEditorSheet(page: page, onChanged: {})
                        .environment(services)
                }
            }
    }

    private var navigator: BoomNavigator {
        let app = app
        let model = app.model
        let services = app.windowServices
        let openWindow = openWindow
        let sheet = $sheet
        return BoomNavigator(
            open: { endpoint in
                app.links.pageToOpen = endpoint
                app.showMainWindow()
            },
            openEqualizer: { openWindow(id: MacAppDelegate.equalizerWindowID) },
            addToPlaylist: { songs in
                sheet.wrappedValue = services.session.isSignedIn
                    ? .saveToPlaylist(songs) : .signIn(profile: model.browser.activeProfileID)
            },
            signIn: { sheet.wrappedValue = .signIn(profile: model.browser.activeProfileID) },
            addAccount: {
                guard let profile = services.session.beginAddingAccount() else { return }
                sheet.wrappedValue = .signIn(profile: profile)
            })
    }
}
