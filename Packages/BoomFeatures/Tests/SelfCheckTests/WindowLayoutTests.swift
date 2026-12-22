#if os(macOS)
import AppKit
import BoomDesign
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

        /// The closing panel turned to Up Next, whose whole list was then made in the first picture of its way out.
        @Test func theClosingPanelKeepsItsTab() async throws {
            let outside = Outside()
            let window = Self.window(NSSize(width: 1180, height: 760), outside: outside)
            defer { window.close() }
            outside.panel = .lyrics
            try await settle(window)
            let tabs = try #require(window.contentView.flatMap { Self.all(NSSegmentedControl.self, in: $0).first })
            let lyrics = NowPlayingPanel.allCases.firstIndex(of: .lyrics)
            #expect(tabs.selectedSegment == lyrics)
            outside.panel = nil
            try await settle(window)
            #expect(tabs.selectedSegment == lyrics)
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

        /// In full screen AppKit puts the toolbar that comes back after Now Playing just above the strip it belongs in, and
        /// the sidebar's button was gone until the side panel opened. Moved there by hand here.
        @Test func aToolbarAboveItsStripIsPutBack() async throws {
            let window = Self.window(NSSize(width: 1180, height: 760))
            defer { window.close() }
            try await settle(window)
            let strip = try #require(window.standardWindowButton(.closeButton)?.superview)
            let bar = try #require(strip.subviews.first { $0.className == "NSToolbarView" })
            #expect(!FullScreenTitlebar.isToolbarOutside(strip))
            bar.setFrameOrigin(NSPoint(x: 0, y: strip.bounds.maxY))
            try await settle(window)
            #expect(FullScreenTitlebar.isToolbarOutside(strip), "nothing else puts it back")
            FullScreenTitlebar.relayTitlebar(of: window)
            try await settle(window)
            #expect(!FullScreenTitlebar.isToolbarOutside(strip))
            #expect(window.titlebarAccessoryViewControllers.isEmpty)
        }

        /// The toolbar's own button did nothing: it only writes to the split view's binding, which dropped it. Clicked as
        /// the pointer would, slowly and then again before the sidebar has arrived.
        @Test func theSidebarsButtonFoldsItAndBringsItBack() async throws {
            let window = Self.window(NSSize(width: 1180, height: 760))
            defer { window.close() }
            // A window that is not on the screen takes no clicks: this one is, unseen, and lets the pointer through.
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            window.orderBack(nil)
            try await settle(window)
            let split = try #require(window.contentView.flatMap { Self.all(NSSplitView.self, in: $0).first })
            let sidebar = try #require((split.delegate as? NSSplitViewController)?.splitViewItems.first)
            func button() -> NSToolbarItem? {
                window.toolbar?.items.first { $0.itemIdentifier.rawValue.hasSuffix("toggleSidebar") }
            }
            func click() throws {
                let view = try #require(button()?.view)
                let middle = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let event = try #require(NSEvent.mouseEvent(
                        with: type, location: middle, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                    window.sendEvent(event)
                }
            }
            #expect(!sidebar.isCollapsed)
            for isFolded in [true, false, true, false] {
                try click()
                try await settle(window)
                try await settle(window)
                #expect(sidebar.isCollapsed == isFolded)
                #expect(button()?.label == (isFolded ? "Show Sidebar" : "Hide Sidebar"))
                #expect(button()?.toolTip == button()?.label)
            }
            for clicks in [2, 3] {
                let before = sidebar.isCollapsed
                for _ in 0..<clicks {
                    try click()
                    try await Task.sleep(for: .milliseconds(100))
                }
                try await settle(window)
                try await settle(window)
                #expect(sidebar.isCollapsed == (clicks % 2 == 1 ? !before : before), "after \(clicks) quick clicks")
            }
        }

        @Test func aLateReportIsNoPress() {
            func after(_ events: [FoldReport.Event]) -> FoldReport { events.reduce(.none) { $0.next($1) } }
            // Nothing under way, or one fold: what is not shown can only be the button's wish.
            #expect(FoldReport.none.isPress(isShown: false))
            #expect(after([.folds]).isPress(isShown: false))
            // Turned round on the way: the first fold's report comes first, and says the state before; then a press counts.
            let turned = after([.folds, .folds])
            #expect(!turned.isPress(isShown: false))
            #expect(turned.next(.written(isShown: false)).isPress(isShown: false))
            // A report that never came does not swallow a later press.
            #expect(turned.next(.rests).isPress(isShown: false))
            #expect(turned.next(.written(isShown: true)) == .none)
            // What is shown already is never a press.
            for report in [FoldReport.none, .due, .overtaken] { #expect(!report.isPress(isShown: true)) }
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

        @Test func pagesKeepOneWidthWhileTheSidebarMoves() {
            // Folding: the window's whole width from the start, whatever the edge does, until it rests.
            let folding = PagesHold.still.next(.folds(window: 1280))
            #expect(folding.width == 1280)
            #expect(folding.next(.edgeMoved(window: 1280)) == folding)
            #expect(folding.next(.edgeRests).width == nil)
            // Dragged: the most the narrowest sidebar leaves; dragged shut, the whole window.
            let dragged = PagesHold.still.next(.edgeMoved(window: 1280))
            #expect(dragged.width == 1060)
            #expect(dragged.next(.folds(window: 1280)).width == 1280)
            // While the window opens, the pages are where the split view puts them.
            #expect(PagesHold.opening.next(.edgeMoved(window: 1280)) == .opening)
            #expect(PagesHold.opening.next(.edgeRests) == .still)
        }

        /// Covers take their size from this alone: only the window's width and the sidebar's own change it.
        @Test func theSidebarsFoldingLeavesTheShelvesTheirRoom() {
            let start = ShelfRoom(cards: 1280, reach: 1280)
            // Never shown yet: its least width counts.
            #expect(start.next(window: 1280, edge: 0) == ShelfRoom(cards: 1060, reach: 1280))
            let shown = start.next(window: 1280, edge: 250)
            #expect(shown == ShelfRoom(cards: 1030, reach: 1280))
            #expect(shown.next(window: 1280, edge: 0) == shown)
            // The window made wider while it is folded, then the sidebar back, then dragged.
            let wider = shown.next(window: 1500, edge: 0)
            #expect(wider == ShelfRoom(cards: 1250, reach: 1500))
            #expect(wider.next(window: 1500, edge: 250) == wider)
            #expect(wider.next(window: 1500, edge: 300).cards == 1200)
        }

        @Test func panelMoves() {
            func after(_ events: [SidePanelMove.Event]) -> SidePanelMove { events.reduce(.closed) { $0.next($1) } }
            #expect(after([.asked(open: true)]) == .ready)
            #expect(after([.asked(open: true), .drawn]) == .comingIn)
            #expect(after([.asked(open: true), .drawn, .arrived]) == .landed)
            #expect(SidePanelMove.landed.next(.asked(open: false)) == .goingOut)
            let open = after([.asked(open: true), .drawn, .arrived, .drawn])
            #expect(open == .open)
            #expect([.asked(open: false), .drawn, .arrived].reduce(open) { $0.next($1) } == .closed)
            // Closed and opened again before anything moved, and turned round on the way.
            #expect(after([.asked(open: true), .asked(open: false), .drawn]) == .closed)
            #expect(open.next(.asked(open: false)).next(.asked(open: true)).next(.drawn) == .open)
            #expect(SidePanelMove.comingIn.next(.asked(open: false)) == .goingOut)
            #expect(SidePanelMove.goingOut.next(.asked(open: true)) == .comingIn)
        }

        /// The sidebar folds and comes back: the page ends as wide as the room beside it, where it was before, and it was
        /// laid out for the way once, not at every width between.
        @Test func aPageIsLaidOutOnceForTheSidebarsWay() async throws {
            let room = WindowRoom()
            room.resize(window: 1000)
            let widths = Widths()
            let window = KeyWindow.hosting(NavigationSplitView {
                List { Text("Home") }.navigationSplitViewColumnWidth(min: 220, ideal: 230, max: 320)
            } detail: {
                PagesBesideSidebar(room: room) {
                    // Its width, and the safe area that has every shelf laid out again.
                    Color.clear.onGeometryChange(for: [CGFloat].self) { [$0.size.width, $0.safeAreaInsets.leading] } action: {
                        widths.seen.append($0)
                    }
                }
            }, size: NSSize(width: 1000, height: 632))
            defer { window.close() }
            try await settle(window)
            let split = try #require(window.contentView.flatMap { Self.all(NSSplitView.self, in: $0).first })
            let columns = try #require(split.delegate as? NSSplitViewController)
            let beside = try #require(widths.seen.last?.first)
            #expect(beside == 1000 - room.edge && room.edge >= 220)

            for isFolded in [true, false] {
                widths.seen = []
                room.sidebarFolds()
                columns.splitViewItems.first?.animator().isCollapsed = isFolded
                try await settle(window)
                try await settle(window)
                #expect(widths.seen.last?.first == (isFolded ? 1000 : beside))
                #expect(widths.seen.count <= 2, "laid out at \(widths.seen)")
            }
        }

        private final class Widths { var seen: [[CGFloat]] = [] }

        @Test func panelWidthKeepsToItsRoom() {
            #expect(SidePanelRoom.width(chosen: 330, window: 1180, sidebar: 230) == 330)
            #expect(SidePanelRoom.width(chosen: 420, window: 1100, sidebar: 320) == 380)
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

        /// Shuffle was a white capsule without a word in the window in front: the white tint of a stack's first page filled it.
        @Test func shuffleIsReadableUnderAWhiteTint() async throws {
            let window = KeyWindow.hosting(
                PlayShuffleButtons { _ in }.tint(BoomColor.textPrimary).padding(20).background(.black)
                    .environment(\.colorScheme, .dark), size: NSSize(width: 400, height: 100))
            defer { window.close() }
            try await settle(window)
            let view = try #require(window.contentView)
            let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: image)
            // The right half holds Shuffle alone. A button filled with its tint is missing from such a picture, words and all.
            let isWordDrawn = (0..<image.pixelsHigh).contains { y in
                (image.pixelsWide / 2..<image.pixelsWide).contains { x in
                    image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB).map { $0.alphaComponent > 0.9 && $0.brightnessComponent > 0.9 } ?? false
                }
            }
            #expect(isWordDrawn)
        }

        /// In full screen beside a notch the full Now Playing rises out of the black strip above it without a line;
        /// everywhere else it looks as it always did.
        @Test func nowPlayingRisesOutOfTheNotchStrip() throws {
            let off = try Self.rows(CoverBackdrop().risesFromNotchStrip())
            let on = try Self.rows(CoverBackdrop().risesFromNotchStrip().environment(\.meetsNotchStrip, true))
            let plain = try Self.rows(CoverBackdrop())
            func apart(_ a: [[Int]], _ b: [[Int]], from: Int = 0) -> Int {
                zip(a, b).dropFirst(from).flatMap { zip($0, $1).map { abs($0 - $1) } }.max() ?? 255
            }
            func light(_ row: [Int]) -> Double { Double(row.reduce(0, +)) / Double(row.count) }
            #expect(light(plain[0]) > 20, "the picture has the colours")
            #expect(apart(off, plain) <= 1)
            #expect(on[0].max()! <= 2)
            #expect(apart(on, off, from: on.count * 55 / 100) <= 1)
            // Of the light each row has without the strip: the drifting colours themselves can darken a little downwards.
            let share = zip(on, off).map { light($0) / light($1) }
            var steepest = 0, falls = 0.0
            for y in 1...(on.count / 2) {
                steepest = max(steepest, zip(on[y], on[y - 1]).map { abs($0 - $1) }.max()!)
                falls = max(falls, share[y - 1] - share[y])
            }
            #expect(steepest <= 3)
            #expect(falls <= 0.01, "a row shows less of its colour than the one above it")
        }

        /// The view's picture at a full screen's size, row by row, each channel of every eighth pixel.
        private static func rows(_ view: some View) throws -> [[Int]] {
            let renderer = ImageRenderer(content: view.frame(width: 1512, height: 949))
            let image = try #require(renderer.cgImage)
            var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
            let context = try #require(CGContext(
                data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return (0..<image.height).map { y in
                stride(from: 0, to: image.width, by: 8).flatMap { x in
                    (0..<3).map { Int(bytes[(y * image.width + x) * 4 + $0]) }
                }
            }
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
    // What AppKit asks before it draws a control in its active colours.
    @objc var hasKeyAppearance: Bool { true }
    @objc var hasMainAppearance: Bool { true }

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
            BrowseWindow(request: $outside.page, isPanelOpen: { outside.panel != nil }, cover: { outside.nowPlaying }) {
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
