#if os(macOS)
import AppKit
import BoomModels
import BoomPlayer
@testable import FeatureBrowse
@testable import FeaturePlayer
import SwiftUI
import Testing

/// Pages that asked for more room than the window gave them aborted or hung the Mac app ("more Update Constraints in
/// Window passes than there are views in the window"). With no app around it to hold the window's size, the same
/// demand shows here as a window that will not keep the size it was given. Inside `SelfCheckTests`, so it runs one
/// test at a time with the self-checks that time their answers.
extension SelfCheckTests {
    @MainActor
    struct WindowLayoutTests {
        /// Liked Music, chosen in the sidebar of a window at its least height: the playlist's backdrop set the least
        /// height of the window's first page above what the window had. At the app's least window (900 × 580 under
        /// the 52-point toolbar), and a wide one.
        @Test(arguments: [900.0, 1180.0])
        func playlistChosenInTheSidebarFitsTheLeastHeight(width: Double) async throws {
            let size = NSSize(width: width, height: 632)
            let window = Self.window(size)
            try await settle(window)

            // As a click does: through the sidebar list's own selection.
            let sidebar = try #require(window.contentView.flatMap { Self.all(NSOutlineView.self, in: $0).first })
            let rows = (0..<sidebar.numberOfRows).filter { row in
                sidebar.item(atRow: row)
                    .map { sidebar.delegate?.outlineView?(sidebar, isGroupItem: $0) != true } ?? false
            }
            // Home, Explore, the library's sections, Downloads, My Top 100 and History come before Liked Music.
            let likedMusic = 2 + LibrarySection.allCases.count + 3
            try #require(rows.count > likedMusic)
            sidebar.selectRowIndexes(IndexSet(integer: rows[likedMusic]), byExtendingSelection: false)
            try await settle(window)

            #expect(sidebar.selectedRow == rows[likedMusic])
            #expect(window.frame.size == size, "the window was made \(size), the page made it \(window.frame.size)")
            window.close()
        }

        /// Home's grid shelf sized its columns from the width it drew last, and that width became the least it
        /// could take: after a wide window, a narrower one left the page cut off at both sides and the sidebar folded
        /// away, and with the side panel open the page grew wider on every pass until the app hung and aborted.
        @Test func homeFollowsAWindowThatNarrows() async throws {
            let window = Self.window(NSSize(width: 1512, height: 900))
            try await settle(window)
            let narrow = NSSize(width: 900, height: 632)
            window.setFrame(NSRect(origin: .zero, size: narrow), display: false)
            try await settle(window)
            #expect(window.frame.size == narrow, "the window was made \(narrow), the page made it \(window.frame.size)")
            window.close()
        }

        /// The side panel was a split view's column: opening it widened the window by its own width (1180 to 1510) and
        /// closing it left the window so, and an album's buttons, which set the least width of their page, made the
        /// layout go on until AppKit aborted the app. The panel's room now comes from the pages.
        @Test(arguments: [900.0, 1180.0, 1512.0])
        func sidePanelNeverChangesTheWindow(width: Double) async throws {
            let size = NSSize(width: width, height: 760)
            let outside = Outside()
            let window = Self.window(size, outside: outside)
            defer { window.close() }
            try await settle(window)
            let resizes = Resizes(of: window)
            for page in [nil, BrowseEndpoint(browseId: "MPREb_afterhoursatlas", pageType: .album)] {
                outside.page = page
                try await settle(window)
                for panel in [NowPlayingPanel.upNext, .related, nil, .lyrics, nil] {
                    outside.panel = panel
                    try await settle(window)
                    #expect(window.frame.size == size, "panel \(panel?.name ?? "closed"): \(window.frame.size)")
                }
            }
            #expect(resizes.count == 0)
        }

        /// AppKit widens the window for a sidebar that is shown again (900 to 1204) unless told otherwise. It
        /// does so only in the app in front, never here, so this checks what it is told.
        @Test func sidebarTakesItsRoomFromThePages() async throws {
            let window = Self.window(NSSize(width: 900, height: 760))
            defer { window.close() }
            try await settle(window)
            let split = try #require(window.contentView.flatMap { Self.all(NSSplitView.self, in: $0).first })
            let columns = try #require(split.delegate as? NSSplitViewController)
            #expect(columns.splitViewItems.first?.collapseBehavior == .useConstraints)
        }

        /// A page that asks for more than any window has, in the pages' column as `BrowseWindow` lays it out.
        @Test(arguments: [900.0, 1512.0])
        func aPageWiderThanItsRoomLeavesTheWindowAlone(width: Double) async throws {
            let size = NSSize(width: width, height: 632)
            let window = KeyWindow.hosting(NavigationSplitView {
                List { Text("Home") }.navigationSplitViewColumnWidth(min: 220, ideal: 230, max: 320)
            } detail: {
                AsksForNothing {
                    NavigationStack { Color.clear.frame(minWidth: 2000, minHeight: 1500) }
                }
            }, size: size)
            defer { window.close() }
            try await settle(window)
            #expect(window.frame.size == size)
        }

        /// The search field kept the keyboard, and its focus ring, under the full Now Playing.
        @Test func nowPlayingTakesTheKeyboardAndGivesThePageBack() async throws {
            let outside = Outside()
            let window = Self.window(NSSize(width: 1180, height: 760), outside: outside)
            defer { window.close() }
            try await settle(window)
            let content = try #require(window.contentView)
            let page = try #require(Self.all(NSScrollView.self, in: content).max {
                ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0)
            })
            page.contentView.scroll(to: NSPoint(x: 0, y: 300))
            page.reflectScrolledClipView(page.contentView)
            try await settle(window)
            let place = page.contentView.bounds.origin

            outside.isNowPlayingOpen = true
            try await settle(window)
            try await settle(window)
            #expect(outside.nowPlaying == .full)
            outside.isNowPlayingOpen = false
            try await settle(window)
            #expect(page.window === window && page.contentView.bounds.origin == place, "the page moved")

            let field = try #require(Self.all(NSSearchField.self, in: content).first)
            #expect(window.makeFirstResponder(field))
            (field.currentEditor() as? NSTextView)?.insertText("moon", replacementRange: NSRange(location: NSNotFound, length: 0))
            try await settle(window)
            #expect(field.stringValue == "moon" && field.currentEditor() != nil)

            outside.isNowPlayingOpen = true
            try await settle(window)
            try await settle(window)
            #expect(field.currentEditor() == nil, "the search field still has the keyboard")
            // Tab, all the way round: nothing behind Now Playing takes the keyboard.
            let split = try #require(Self.all(NSSplitView.self, in: content).first)
            for _ in 0..<60 {
                window.selectNextKeyView(nil)
                let view = window.firstResponder as? NSView
                #expect(view?.isDescendant(of: split) != true, "\(String(describing: view))")
            }

            outside.isNowPlayingOpen = false
            try await settle(window)
            #expect(field.stringValue == "moon")
            #expect(window.makeFirstResponder(field) && field.currentEditor() != nil)
        }

        @Test func coverMoves() {
            #expect(WindowCover.none.next(.asked(open: true)) == .rising)
            #expect(WindowCover.rising.next(.arrived) == .full)
            // Closed while still sliding up: the arrival that comes late does not cover the pages.
            #expect(WindowCover.rising.next(.asked(open: false)).next(.arrived) == .none)
            #expect(WindowCover.full.next(.asked(open: true)) == .full)
            #expect(WindowCover.full.next(.asked(open: false)) == .none)
        }

        @Test func panelWidthKeepsToItsRoom() {
            #expect(SidePanelRoom.width(chosen: 330, window: 1180, sidebar: 230) == 330)
            #expect(SidePanelRoom.width(chosen: 420, window: 1100, sidebar: 320) == 372)
            #expect(SidePanelRoom.width(chosen: 420, window: 900, sidebar: 320) == 280)
            #expect(SidePanelRoom.width(chosen: 9000, window: 2560, sidebar: 0) == 420)
            #expect(SidePanelRoom.width(chosen: 0, window: 0, sidebar: 0) == 280)
        }

        /// Without a pick: lyrics when there are some, Up Next otherwise, and no change while the answer is awaited.
        @Test func unpickedSideFollowsTheLyrics() {
            let some = Lyrics(lines: [.init(text: "La", start: nil)], source: nil)
            let none = Lyrics(lines: [], source: nil)
            #expect(MacNowPlayingSide.unpicked(lyrics: .loaded(some), last: .upNext) == .lyrics)
            #expect(MacNowPlayingSide.unpicked(lyrics: .loaded(none), last: .lyrics) == .upNext)
            #expect(MacNowPlayingSide.unpicked(lyrics: .loaded(nil), last: .lyrics) == .upNext)
            #expect(MacNowPlayingSide.unpicked(lyrics: .failed, last: .lyrics) == .upNext)
            #expect(MacNowPlayingSide.unpicked(lyrics: .loading, last: .upNext) == .upNext)
            #expect(MacNowPlayingSide.unpicked(lyrics: .loading, last: .lyrics) == .lyrics)
        }

        /// The cover's column and the side, from the least window to a large screen.
        @Test(arguments: [900.0, 1180, 1512, 1920, 2560])
        func nowPlayingIsCentredAsAPair(width: Double) async throws {
            let places = Places()
            let window = KeyWindow.hosting(NowPlayingColumns(hasSide: true) { _ in
                Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { places.column = $0 }
            } side: {
                Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { places.side = $0 }
            }, size: NSSize(width: width, height: 800))
            defer { window.close() }
            try await settle(window)
            #expect(places.column.minX >= 40)
            #expect(places.side.width >= 400)
            #expect(abs(places.column.minX - (width - places.side.maxX)) <= 1, "\(places.column) \(places.side)")
        }

        /// The Mac window on the previews' made-up account, opening on Home, as `MacRootView` puts it together.
        private static func window(_ size: NSSize, outside: Outside = Outside()) -> NSWindow {
            let services = AppServices.preview(
                api: PreviewMusicAPI(delays: false), account: PreviewMusicAPI.previewAccount)
            return KeyWindow.hosting(OutsideWindow(outside: outside).environment(services), size: size)
        }

        /// Lets the window lay itself out as its display cycle would, a few times over (the page loads meanwhile).
        private func settle(_ window: NSWindow) async throws {
            for _ in 0..<20 {
                window.updateConstraintsIfNeeded()
                window.layoutIfNeeded()
                window.displayIfNeeded()
                try await Task.sleep(for: .milliseconds(25))
            }
        }

        private static func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
            ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
        }
    }
}

/// A window that counts as the key one although the tests' process is never in front: only a key window's fields and
/// buttons take the keyboard.
private final class KeyWindow: NSWindow {
    override var isKeyWindow: Bool { true }

    static func hosting(_ view: some View, size: NSSize) -> NSWindow {
        let window = KeyWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: view)
        window.setFrame(NSRect(origin: .zero, size: size), display: false)
        return window
    }
}

/// How often a window changed its size.
@MainActor
private final class Resizes: NSObject {
    private(set) var count = 0

    init(of window: NSWindow) {
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(resized), name: NSWindow.didResizeNotification, object: window)
    }

    @objc private func resized() { count += 1 }
}

@MainActor
private final class Places {
    var column = CGRect.zero
    var side = CGRect.zero
}

/// What the app changes in the window from outside it, as its `MacLinks`: a page to open, the side panel, and the full
/// Now Playing.
@MainActor
@Observable
private final class Outside {
    var page: BrowseEndpoint?
    var panel: NowPlayingPanel?
    var nowPlaying = WindowCover.none
    var isNowPlayingOpen: Bool {
        get { nowPlaying != .none }
        set { nowPlaying = nowPlaying.next(.asked(open: newValue)) }
    }
}

private struct OutsideWindow: View {
    @Bindable var outside: Outside

    var body: some View {
        ZStack {
            BrowseWindow(request: $outside.page, isPanelOpen: outside.panel != nil, cover: outside.nowPlaying) {
                MacPlayerBar(panel: $outside.panel, onOpenNowPlaying: { outside.isNowPlayingOpen = true })
            } sidePanel: {
                MacPlayerPanel(panel: $outside.panel)
            }
            MacNowPlaying(isPresented: $outside.isNowPlayingOpen, onCovered: {
                outside.nowPlaying = outside.nowPlaying.next(.arrived)
            })
        }
    }
}
#endif
