import BoomModels
import SwiftUI

/// The app's four tabs.
public enum BrowseTab: String, CaseIterable, Hashable, Sendable {
    case home, explore, library, search

    var title: String {
        switch self {
        case .home: "Home"
        case .explore: "Explore"
        case .library: "Library"
        case .search: "Search"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house.fill"
        case .explore: "square.grid.2x2.fill"
        case .library: "music.note.square.stack.fill"
        case .search: "magnifyingglass"
        }
    }
}

/// Where the frame opens: the Home tab, or straight onto a screen (for deep links and demo apps).
public enum BrowseStart: Hashable, Sendable {
    case tab(BrowseTab)
    /// Search, optionally with words in the field: submitted (results show) or not (suggestions show).
    case search(String?, submitted: Bool = true)
    /// An album, an artist, a playlist or a page of shelves, pushed onto Home.
    case page(BrowseEndpoint)
    case charts
    case moods
    /// Settings: the iPhone's account sheet, the Mac's Settings window.
    case settings
    /// The Downloads screen, pushed onto Library.
    case downloads
    /// The "My Top 100" screen, pushed onto Library.
    case topSongs
    /// History, pushed onto Library; in the Mac's sidebar.
    case history
}

/// Where the iPhone app is: the tab showing, each tab's stack of pages, and what lies over them. One per app; the
/// frame draws it, and the app presents the covers.
@MainActor
@Observable
public final class ShellRouter {
    /// What lies over the whole frame.
    public enum Cover: Hashable, Sendable {
        case player
        /// Account and settings.
        case account
    }

    public private(set) var tab: BrowseTab
    public private(set) var cover: Cover?
    private var paths: [BrowseTab: [BrowseRoute]]
    private var topRequests: [BrowseTab: Int] = [:]
    /// What the app was launched onto; Search takes its first words from it.
    @ObservationIgnored let start: BrowseStart

    public init(start: BrowseStart = .tab(.home)) {
        self.start = start
        var tab = BrowseTab.home
        var path: [BrowseRoute] = []
        switch start {
        case .tab(let chosen): tab = chosen
        case .search: tab = .search
        case .page(let endpoint): path = [.page(endpoint)]
        case .charts: tab = .explore; path = [.charts]
        case .moods: tab = .explore; path = [.moods]
        case .settings: cover = .account
        case .downloads: tab = .library; path = [.downloads]
        case .topSongs: tab = .library; path = [.topSongs]
        case .history: tab = .library; path = [.history]
        }
        self.tab = tab
        paths = [tab: path]
    }

    /// Opens a page on the tab showing, closing whatever covers it. A second tap for the same page is dropped.
    public func open(_ endpoint: BrowseEndpoint) {
        cover = nil
        guard paths[tab]?.last != .page(endpoint) else { return }
        paths[tab, default: []].append(.page(endpoint))
    }

    public func show(_ cover: Cover) {
        self.cover = cover
    }

    /// For the system's presentations, which write false once the listener dragged the cover away.
    public func isShowing(_ cover: Cover) -> Binding<Bool> {
        Binding(get: { self.cover == cover }, set: { isShown in
            if isShown { self.cover = cover } else if self.cover == cover { self.cover = nil }
        })
    }

    /// A tab bar tap: switch tabs; on the selected tab, back to its root, then to the top.
    func select(_ new: BrowseTab) {
        guard new == tab else {
            tab = new
            return
        }
        if paths[tab]?.isEmpty == false {
            paths[tab] = []
        } else {
            topRequests[tab, default: 0] += 1
        }
    }

    /// How often the listener asked for the top of that tab's root.
    func topRequests(_ tab: BrowseTab) -> Int { topRequests[tab] ?? 0 }

    /// The stack's path. A link tapped twice before its page slides in would push that page twice: the second is
    /// dropped, as in `open(_:)`.
    func path(_ tab: BrowseTab) -> Binding<[BrowseRoute]> {
        Binding(get: { self.paths[tab] ?? [] }, set: { new in
            let old = self.paths[tab] ?? []
            if new.count == old.count + 1, new.dropLast().elementsEqual(old), new.last == old.last { return }
            self.paths[tab] = new
        })
    }
}
