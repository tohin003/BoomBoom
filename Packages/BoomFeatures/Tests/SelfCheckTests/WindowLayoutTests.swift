#if os(macOS)
import AppKit
import BoomModels
import BoomPlayer
@testable import FeatureBrowse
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

        /// An album's header buttons set the least width of its page, which the Mac measures whole. With an album open,
        /// the sidebar coming back (the side panel closing, or the window widening past room for both) left the layout
        /// unsettled until AppKit aborted the app. Here the album must leave the window no wider than Home does through
        /// the same steps (the panel widens a window this narrow by its own width, in the app too).
        @Test func sidebarComesBackBesideAnAlbum() async throws {
            let home = try await widthAfterThePanelCloses(on: nil)
            let album = try await widthAfterThePanelCloses(
                on: BrowseEndpoint(browseId: "MPREb_afterhoursatlas", pageType: .album))
            #expect(album == home, "Home left the window \(home) wide, the album \(album)")
        }

        /// The window's width once the side panel has opened in a 900-point window, taking the sidebar's place, and
        /// closed again.
        private func widthAfterThePanelCloses(on page: BrowseEndpoint?) async throws -> CGFloat {
            let outside = Outside()
            let window = Self.window(NSSize(width: 900, height: 760), outside: outside)
            defer { window.close() }
            try await settle(window)
            outside.page = page
            try await settle(window)
            outside.isPanelOpen = true
            try await settle(window)
            outside.isPanelOpen = false
            try await settle(window)
            return window.frame.width
        }

        /// The Mac window on the previews' made-up account, opening on Home, with a stand-in for the player bar.
        private static func window(_ size: NSSize, outside: Outside = Outside()) -> NSWindow {
            let services = AppServices.preview(
                api: PreviewMusicAPI(delays: false), account: PreviewMusicAPI.previewAccount)
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: OutsideWindow(outside: outside)
                .environment(services))
            window.setFrame(NSRect(origin: .zero, size: size), display: false)
            return window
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

/// What the app changes in the window from outside it: a page to open, and whether the side panel leaves the pages
/// too little room.
@MainActor
@Observable
private final class Outside {
    var page: BrowseEndpoint?
    var isPanelOpen = false
}

private struct OutsideWindow: View {
    @Bindable var outside: Outside

    var body: some View {
        // As the app's window narrower than `roomForBoth`: the side panel beside the pages takes the sidebar's place.
        BrowseWindow(request: $outside.page, isCrowded: outside.isPanelOpen) {
            Color.clear.frame(height: 64)
        }
        .inspector(isPresented: $outside.isPanelOpen) {
            Color.clear.inspectorColumnWidth(min: 280, ideal: 330, max: 420)
        }
    }
}
#endif
