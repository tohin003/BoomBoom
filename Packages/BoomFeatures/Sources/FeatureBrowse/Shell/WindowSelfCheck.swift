#if os(macOS)
import BoomDesign
import BoomModels

/// Checks of the Mac window's sidebar: who hid it, and when it comes back (`SidebarState`), whose playlists it lists
/// (`SidebarPlaylists`), when the first page is made afresh (`WindowRouter`, `WindowHome`), and of the Mac's title
/// case (`DeviceText.title`). `swift test` in this package runs them.
public enum WindowSelfCheck {
    /// One line per check, starting with "PASS" or "FAIL".
    @MainActor
    public static func run() async -> [String] {
        var report: [String] = []
        func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
            report.append((condition ? "PASS " : "FAIL ") + name + (condition ? "" : " (\(detail()))"))
        }
        func after(_ events: [SidebarState.Event], from start: SidebarState = .shown) -> SidebarState {
            events.reduce(start) { $0.next($1) }
        }

        // A narrow window: the listener hides the sidebar, then opens and closes the side panel.
        let narrow = after([.button(show: false), .crowded(true), .crowded(false)])
        check("sidebar: hidden by the listener stays hidden when the side panel closes", narrow == .hiddenByListener,
              "\(narrow)")
        // A wide window with the panel open: the listener hides the sidebar, the window narrows, then widens.
        let resized = after([.crowded(false), .button(show: false), .crowded(true), .crowded(false)])
        check("sidebar: hidden by the listener stays hidden when the window narrows and widens",
              resized == .hiddenByListener, "\(resized)")
        // The room alone takes it and gives it back.
        check("sidebar: hidden for room while the panel crowds the pages", after([.crowded(true)]) == .hiddenForRoom)
        check("sidebar: back when the panel stops crowding", after([.crowded(true), .crowded(false)]) == .shown)
        // The listener can show it over the room, and it stays once there is room again.
        let over = after([.crowded(true), .button(show: true)])
        check("sidebar: the button shows it over the room", over == .shown, "\(over)")
        check("sidebar: shown over the room stays when the panel closes", over.next(.crowded(false)) == .shown)
        check("sidebar: hidden and shown again by the listener",
              after([.button(show: false), .button(show: true)]) == .shown)
        check("sidebar: the split view shows both columns only when shown",
              SidebarState.shown.columns == .all && SidebarState.hiddenByListener.columns == .detailOnly
                  && SidebarState.hiddenForRoom.columns == .detailOnly)

        // The sidebar's playlists: a switch of account whose read fails shows none, never the earlier account's.
        let playlists = SidebarPlaylists()
        await playlists.load(api: PreviewMusicAPI(delays: false), signedIn: true, account: 1)
        check("sidebar playlists: the account's own are listed", !playlists.items.isEmpty)
        await playlists.load(api: PreviewMusicAPI(delays: false, failsBrowsing: true), signedIn: true, account: 1)
        check("sidebar playlists: a failed read for the same account keeps its playlists", !playlists.items.isEmpty)
        await playlists.load(api: PreviewMusicAPI(delays: false, failsBrowsing: true), signedIn: true, account: 2)
        check("sidebar playlists: a failed read after a switch of account leaves none of the earlier account's",
              playlists.items.isEmpty, "\(playlists.items.count) shown")

        // Folded headings come back over a relaunch, which reads the same words.
        var folds = SidebarFolds()
        folds.set(.playlists, expanded: false)
        folds.set(.library, expanded: false)
        folds.set(.library, expanded: true)
        let relaunched = SidebarFolds(rawValue: folds.rawValue)
        check("sidebar folds: a folded heading stays folded, an opened one open",
              !relaunched.isExpanded(.playlists) && relaunched.isExpanded(.library), folds.rawValue)
        check("sidebar folds: nothing stored leaves both open",
              SidebarFolds(rawValue: "").isExpanded(.library) && SidebarFolds(rawValue: "").isExpanded(.playlists))

        // A playlist's menu, and Delete from it.
        check("sidebar menu: Liked Music can be played, not edited or deleted",
              SidebarPlaylistAction.offered(for: "LM") == [.play, .shuffle, .playNext, .addToQueue])
        check("sidebar menu: one's own playlist can be edited and deleted",
              SidebarPlaylistAction.offered(for: "PL1") == [.play, .shuffle, .playNext, .addToQueue, .edit, .delete])
        let api = PreviewMusicAPI(delays: false)
        await playlists.load(api: api, signedIn: true, account: 3)
        let before = playlists.items
        if let first = before.first {
            let refusing = PreviewMusicAPI(
                delays: false, signedIn: true, failsBrowsing: false, delayOverride: nil,
                failOverride: { call, _ in call == "deletePlaylist" })
            let why = await playlists.delete(first, api: refusing)
            check("sidebar menu: a refused delete puts the playlist back and says why",
                  playlists.items == before && why != nil, "\(playlists.items.count) of \(before.count)")
            let none = await playlists.delete(first, api: api)
            check("sidebar menu: delete takes the playlist out of the list",
                  none == nil && !playlists.items.contains(first), none ?? "still listed")
        }

        // The first page is made afresh for another section or ⌘R, and Home keeps one model per making: the split
        // view's second making of the page as the window opens asks for nothing again.
        let router = WindowRouter(start: .tab(.home))
        let home = WindowHome()
        let first = home.model(for: router.rootVersion)
        check("home: the page made again for the same showing keeps its model",
              home.model(for: router.rootVersion) === first)
        router.push(.charts)
        router.show(.home)
        check("home: back to Home's first page keeps it", home.model(for: router.rootVersion) === first)
        router.show(.library(.playlists))
        let library = router.rootVersion
        router.show(.library(.songs))
        check("window: the library's sections share one page", router.rootVersion == library)
        router.show(.home)
        let second = home.model(for: router.rootVersion)
        check("home: shown again from another section, a new model", second !== first)
        router.reload()
        check("home: ⌘R makes a new model", home.model(for: router.rootVersion) !== second)

        // The app's own names in the Mac's title case.
        let titles = [
            "Show all": "Show All", "Sign in with Google": "Sign In with Google", "Save to playlist": "Save to Playlist",
            "Remove from Top 100": "Remove from Top 100", "Try the missing songs again": "Try the Missing Songs Again",
            "Turn off timer": "Turn Off Timer", "Moods & genres": "Moods & Genres", "Sign out": "Sign Out",
            "Go to artist": "Go to Artist", "Use Wi-Fi only": "Use Wi-Fi Only", "Clear up next": "Clear Up Next",
            "You can't edit this playlist": "You Can't Edit This Playlist",
        ]
        for (sentence, expected) in titles.sorted(by: { $0.key < $1.key }) {
            let shown = DeviceText.title(sentence)
            check("title case: \(sentence)", shown == expected, shown)
        }
        return report
    }
}
#endif
