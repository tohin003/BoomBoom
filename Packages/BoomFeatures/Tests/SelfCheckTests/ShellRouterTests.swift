import BoomModels
@testable import FeatureBrowse
import Testing

/// The moves of the iPhone app's navigation (`ShellRouter`): links, tabs, and what lies over the pages.
@MainActor
struct ShellRouterTests {
    private let album = BrowseEndpoint(browseId: "MPREb_one", pageType: .album)
    private let artist = BrowseEndpoint(browseId: "UC_two", pageType: .artist)

    @Test(arguments: BrowseTab.allCases)
    func aLinkPushesOntoTheTabShowing(tab: BrowseTab) {
        let router = ShellRouter(start: .tab(.home))
        if tab != .home { router.select(tab) }
        router.open(album)
        #expect(router.tab == tab)
        #expect(router.path(tab).wrappedValue == [.page(album)])
        for other in BrowseTab.allCases where other != tab { #expect(router.path(other).wrappedValue.isEmpty) }
    }

    @Test func aLinkInThePlayerOrTheAccountSheetClosesItFirst() {
        let router = ShellRouter(start: .tab(.library))
        for cover in [ShellRouter.Cover.player, .account] {
            router.show(cover)
            #expect(router.isShowing(cover).wrappedValue)
            router.open(cover == .player ? album : artist)
            #expect(router.cover == nil)
        }
        #expect(router.tab == .library)
        #expect(router.path(.library).wrappedValue == [.page(album), .page(artist)])
    }

    @Test func aDoubleTapOpensAPageOnce() {
        let router = ShellRouter(start: .tab(.home))
        router.open(album)
        router.open(album)
        #expect(router.path(.home).wrappedValue == [.page(album)])
        // The same from a link inside the page, which writes the stack's path itself.
        router.path(.home).wrappedValue = [.page(album), .page(album)]
        #expect(router.path(.home).wrappedValue == [.page(album)])
        // The page before may be opened again from the one after it.
        router.open(artist)
        router.open(album)
        #expect(router.path(.home).wrappedValue == [.page(album), .page(artist), .page(album)])
    }

    @Test func theSelectedTabGoesToItsRootThenToTheTop() {
        let router = ShellRouter(start: .page(album))
        router.open(artist)
        router.select(.home)
        #expect(router.path(.home).wrappedValue.isEmpty)
        #expect(router.topRequests(.home) == 0)
        router.select(.home)
        #expect(router.topRequests(.home) == 1)
        #expect(router.topRequests(.explore) == 0)
    }

    @Test func eachTabKeepsItsPlace() {
        let router = ShellRouter(start: .tab(.home))
        router.open(album)
        router.select(.search)
        router.open(artist)
        router.select(.home)
        #expect(router.path(.home).wrappedValue == [.page(album)])
        router.select(.search)
        #expect(router.path(.search).wrappedValue == [.page(artist)])
        #expect(BrowseTab.allCases.allSatisfy { router.topRequests($0) == 0 })
    }

    /// The system reports a cover closed after the drag; by then another may already be up.
    @Test func aLateCloseDoesNotTakeAwayAnotherCover() {
        let router = ShellRouter(start: .tab(.home))
        router.show(.player)
        router.show(.account)
        router.isShowing(.player).wrappedValue = false
        #expect(router.cover == .account)
        router.isShowing(.account).wrappedValue = false
        #expect(router.cover == nil)
    }

    @Test func launchesOntoAScreen() {
        #expect(ShellRouter(start: .search("night")).tab == .search)
        #expect(ShellRouter(start: .settings).cover == .account)
        let downloads = ShellRouter(start: .downloads)
        #expect(downloads.tab == .library)
        #expect(downloads.path(.library).wrappedValue == [.downloads])
    }
}
