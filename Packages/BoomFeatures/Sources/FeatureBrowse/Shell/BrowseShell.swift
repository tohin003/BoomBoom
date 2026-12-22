#if os(iOS)
import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

/// The iPhone app's frame: the system's tab bar with Home, Explore, Library and Search, each with its own navigation
/// stack, and the mini player as the bar's accessory while a song is loaded.
///
/// The app owns the `ShellRouter`, gives its `open` to the `boomNavigator`, and presents the router's covers.
public struct BrowseShell<PlayerBar: View>: View {
    private let router: ShellRouter
    private let playerBar: PlayerBar

    @Environment(AppServices.self) private var services

    public init(router: ShellRouter, @ViewBuilder playerBar: () -> PlayerBar) {
        self.router = router
        self.playerBar = playerBar()
    }

    public var body: some View {
        TabView(selection: Binding(get: { router.tab }, set: { router.select($0) })) {
            ForEach(BrowseTab.allCases, id: \.self) { tab in
                Tab(tab.title, systemImage: tab.symbol, value: tab, role: tab == .search ? .search : nil) {
                    TabStack(tab: tab, router: router)
                }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        // Search is a button beside the bar: a tap turns it into the field, ready to type; its cross goes back.
        .tabViewSearchActivation(.searchTabSelection)
        .modifier(PlayerAccessory(hasSong: services.player.current != nil, bar: playerBar))
        .environment(router)
        .tint(BoomColor.accent)
        .preferredColorScheme(.dark)
        .showsDownloadNotices(isFront: router.cover == nil)
    }
}

/// The mini player over the tab bar, only while a song is loaded.
private struct PlayerAccessory<Bar: View>: ViewModifier {
    let hasSong: Bool
    let bar: Bar

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: hasSong) { bar }
        } else {
            // iOS 26.0 cannot take the accessory away, and leaving it out would make every page again: it says so.
            content.tabViewBottomAccessory {
                if hasSong {
                    bar
                } else {
                    Text("Not playing").font(BoomFont.itemSubtitle).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// One tab's navigation stack.
private struct TabStack: View {
    let tab: BrowseTab
    let router: ShellRouter

    @Environment(AppServices.self) private var services

    var body: some View {
        NavigationStack(path: router.path(tab)) {
            root
                .navigationDestination(for: BrowseRoute.self) { RouteScreen(route: $0) }
        }
        .environment(\.tabReselect, router.topRequests(tab))
        // The tab bar's yellow is for the selected tab, not for every button of the pages.
        .tint(BoomColor.textPrimary)
    }

    @ViewBuilder
    private var root: some View {
        switch tab {
        case .home: HomeScreen()
        case .explore: ExploreScreen()
        case .library: LibraryHome()
        case .search: SearchScreen(start: router.start, api: services.api)
        }
    }
}

extension View {
    /// Says when an album or playlist could not be collected for downloading, or was cut at the song limit: the
    /// download may have been started from a menu whose screen is gone. Put it on the frame and on what covers it;
    /// only the one in front (`isFront`) can show it.
    public func showsDownloadNotices(isFront: Bool = true) -> some View {
        modifier(DownloadNotices(isFront: isFront))
    }
}

private struct DownloadNotices: ViewModifier {
    let isFront: Bool
    private var collector: DownloadCollector { DownloadCollector.shared }

    func body(content: Content) -> some View {
        content.alert(
            collector.notice?.title ?? "", isPresented: Binding(
                get: { isFront && collector.notice != nil }, set: { if !$0, isFront { collector.notice = nil } }),
            presenting: collector.notice
        ) { _ in
            Button("OK") {}
        } message: { notice in
            Text(notice.message)
        }
    }
}
#endif
