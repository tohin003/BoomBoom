#if os(macOS)
import AppKit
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
        case .search, .tab(.search): section = .search; path = []
        case .page(let endpoint): section = .home; path = [.page(endpoint)]
        case .charts: section = .explore; path = [.charts]
        case .moods: section = .explore; path = [.moods]
        case .downloads: section = .downloads; path = []
        case .topSongs: section = .topSongs; path = []
        case .history: section = .history; path = []
        }
    }

    var isAtHome: Bool { section == .home && path.isEmpty }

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

/// Tells the sidebar's button from the split view in what arrives at the split view's binding. The button only writes there
/// what it wants, always the opposite of what is shown. The split view writes there too, once for each fold: when that has
/// ended, or, turned round on its way, just after the next one has begun, and then it is the state before. Changed only by
/// `next(_:)`.
enum FoldReport: Equatable {
    case none
    /// A fold has begun and is not reported yet.
    case due
    /// So has the next one, before the report of the first.
    case overtaken

    enum Event {
        case folds
        /// Something was written to the binding.
        case written(isShown: Bool)
        /// The edge lies still: the report of a fold turned round is long past.
        case rests
    }

    func next(_ event: Event) -> FoldReport {
        switch (self, event) {
        case (.none, .folds): .due
        case (.due, .folds), (.overtaken, .folds): .overtaken
        case (_, .written(isShown: true)): .none
        case (.overtaken, .written(isShown: false)), (.overtaken, .rests): .due
        case (_, .written(isShown: false)), (_, .rests): self
        }
    }

    /// Whether what was written, `isShown` or not, is a press of the button.
    func isPress(isShown: Bool) -> Bool { !isShown && self != .overtaken }
}

/// How far the app's full Now Playing covers the window. Changed only by `next(_:)`.
public enum WindowCover: Equatable, Sendable {
    /// The pages are in use (Now Playing may still be sliding away over them).
    case none
    /// Sliding up: the pages are still drawn around it, and already out of reach.
    case rising
    /// Over every pixel: nothing behind it is drawn.
    case full

    public enum Event: Sendable {
        case asked(open: Bool)
        /// Now Playing has finished sliding up.
        case arrived
    }

    public func next(_ event: Event) -> WindowCover {
        switch (self, event) {
        case (.none, .asked(open: true)): .rising
        case (.rising, .arrived): .full
        case (_, .asked(open: false)): .none
        case (.rising, .asked), (.full, .asked), (.none, .arrived), (.full, .arrived): self
        }
    }
}

/// The side panel's place at the window's right edge.
enum SidePanelRoom {
    static let widths: ClosedRange<CGFloat> = 280...420
    /// From this width the sidebar and the panel both fit beside the pages.
    static let forBoth: CGFloat = 1100
    /// What the pages keep, as long as the panel can give way.
    static let pagesLeast: CGFloat = 400

    /// The panel's width for the one the listener chose, in a window `window` wide with `sidebar` of it taken.
    static func width(chosen: CGFloat, window: CGFloat, sidebar: CGFloat) -> CGFloat {
        let most = window - sidebar - pagesLeast
        return max(min(chosen, widths.upperBound, most), widths.lowerBound)
    }
}

/// What SwiftUI cannot tell the split view it sits in:
/// - `isCovered` has it give up the keyboard.
/// - `isHidden` hides it whole. SwiftUI only makes a covered view transparent and disables it: its lists still took the
///   keyboard with Tab, and each column still drew its background in the title bar. A hidden view does neither, and
///   keeps its pages as they are.
/// - The sidebar folds and comes back at its holding priority, which is below what keeps a window's size, so its room
///   comes from the pages. Any other way AppKit widens the window, "prefer resizing siblings" included.
/// - The room hears of the sidebar's folding and coming back as they start, and folds it itself for the side panel.
private struct SplitViewRules: NSViewRepresentable {
    let isCovered: Bool
    let isHidden: Bool
    let room: WindowRoom

    func makeNSView(context: Context) -> Probe { Probe() }

    func updateNSView(_ probe: Probe, context: Context) {
        probe.hidesSplit = isHidden
        probe.isCovered = isCovered
        probe.room = room
        probe.apply()
    }

    final class Probe: NSView {
        var hidesSplit = false
        var isCovered = false
        var room: WindowRoom?
        private weak var sidebar: NSSplitViewItem?
        /// Its window is the window: this view is in none while a pushed page is shown.
        private weak var split: NSSplitView?
        private var watch: NSKeyValueObservation?
        private weak var button: NSToolbarItem?
        private var names: [NSKeyValueObservation] = []
        private let titlebar = FullScreenTitlebar()

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            center.addObserver(self, selector: #selector(toolbarAdds), name: NSToolbar.willAddItemNotification, object: nil)
            // AppKit makes and moves the title bar's views later than the cover changes. Of any window: see `split`.
            for name in [NSWindow.didUpdateNotification, NSWindow.didEnterFullScreenNotification,
                         NSWindow.didExitFullScreenNotification] {
                center.addObserver(self, selector: #selector(windowChanged), name: name, object: nil)
            }
            if window != nil { apply() }
        }

        func apply() {
            tidyTitlebar()
            guard let split = sequence(first: superview, next: \.?.superview).lazy.compactMap({ $0 as? NSSplitView }).first
            else { return }
            if isCovered, let holder = window?.firstResponder as? NSView, holder.isDescendant(of: split) {
                window?.makeFirstResponder(nil)
            }
            split.isHidden = hidesSplit
            guard let item = (split.delegate as? NSSplitViewController)?.splitViewItems.first else { return }
            item.collapseBehavior = .useConstraints
            guard item !== sidebar else { return }
            sidebar = item
            self.split = split
            room?.foldSidebar = { [weak item] isFolded in item?.animator().isCollapsed = isFolded }
            room?.finishUpdates = { [weak split] in split?.window?.contentView?.layoutSubtreeIfNeeded() }
            // The side panel can be open as the window opens, in one too narrow for both.
            DispatchQueue.main.async { [weak self, weak item] in
                guard let item, let room = self?.room else { return }
                let isFolded = room.sidebar.columns == .detailOnly
                if item.isCollapsed != isFolded { item.isCollapsed = isFolded }
            }
            watch = item.observe(\.isCollapsed, options: [.prior]) { [weak self] _, change in
                let isPrior = change.isPrior
                MainActor.assumeIsolated {
                    guard let self, let item = self.sidebar else { return }
                    // Before the change: the split view's animation has not begun.
                    if isPrior { self.folds(!item.isCollapsed) } else { self.nameButton() }
                }
            }
        }

        /// Says what the sidebar's button will do. SwiftUI works that out only when the split view is made again, and until
        /// then writes the name it had: each of those is put right.
        private func nameButton() {
            guard let sidebar, let button = split?.window?.toolbar?.items.first(where: {
                $0.itemIdentifier.rawValue.hasSuffix("toggleSidebar")
            }) else { return }
            let name = sidebar.isCollapsed ? "Show Sidebar" : "Hide Sidebar"
            if button.label != name { button.label = name }
            if button.toolTip != name { button.toolTip = name }
            guard button !== self.button else { return }
            self.button = button
            names = [
                button.observe(\.label) { [weak self] _, _ in MainActor.assumeIsolated { self?.nameButton() } },
                button.observe(\.toolTip) { [weak self] _, _ in MainActor.assumeIsolated { self?.nameButton() } },
            ]
        }

        private func folds(_ isFolded: Bool) {
            guard room?.sidebarMoves(isFolded: isFolded) == true else { return }
            // The pages take their width for the movement now, not in its first picture.
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                context.allowsImplicitAnimation = false
                window?.contentView?.layoutSubtreeIfNeeded()
            }
        }

        /// After Now Playing the window gets a new toolbar, filled before it is the window's.
        @objc private func toolbarAdds() {
            DispatchQueue.main.async { [weak self] in
                self?.nameButton()
                self?.tidyTitlebar()
            }
        }

        @objc private func windowChanged(_ note: Notification) {
            guard let window = split?.window, note.object as? NSWindow === window else { return }
            tidyTitlebar()
        }

        private func tidyTitlebar() {
            let columns = split?.delegate as? NSSplitViewController
            titlebar.tidy(split?.window ?? window, page: columns?.splitViewItems.last?.viewController.view)
        }
    }
}

/// The title bar in full screen, where it is a strip over the window with a window of its own, as it is in a window.
/// Views known by class name only: a macOS that renames them just brings AppKit's own look back.
@MainActor
final class FullScreenTitlebar {
    private var cleared: [NSView: NSKeyValueObservation] = [:]
    private let pages = NSMapTable<NSScrollView, PageStyle>.weakToStrongObjects()
    /// Laying the title bar out makes the window's next update: a toolbar that stays outside must not go round for ever.
    private var triesLeft = 10

    func tidy(_ window: NSWindow?, page: NSView?) {
        guard let window else { return }
        guard window.styleMask.contains(.fullScreen) else { return giveBackBands() }
        guard let strip = window.standardWindowButton(.closeButton)?.superview else { return }
        clearBands(in: strip.superview)
        if let page { blurUnderTitle(in: page) }
        if !Self.isToolbarOutside(strip) {
            triesLeft = 10
        } else if triesLeft > 0 {
            triesLeft -= 1
            Self.relayTitlebar(of: window)
        }
    }

    /// The grey bands behind the split view's columns, over the pages and over Now Playing alike: in a window AppKit
    /// hides them, in full screen it moves them into the strip and shows them, again after every fold of the sidebar.
    /// So they are made clear, and stay it when AppKit gives the whole title bar its strength back or moves a band.
    func clearBands(in container: NSView?) {
        for view in container?.subviews ?? [] where view.className == "NSTitlebarBackgroundView" && cleared[view] == nil {
            view.alphaValue = 0
            cleared[view] = view.observe(\.alphaValue) { view, _ in
                MainActor.assumeIsolated { if view.alphaValue != 0 { view.alphaValue = 0 } }
            }
        }
    }

    func giveBackBands() {
        for (view, watch) in cleared {
            watch.invalidate()
            view.alphaValue = 1
        }
        cleared = [:]
        pages.removeAllObjects()
    }

    /// A scrolled page blurs its own rows under the title, until Now Playing has been open in full screen: from then on
    /// AppKit leaves that to the grey band, again with every fold of the sidebar. The page takes it back each time.
    func blurUnderTitle(in view: NSView) {
        guard let page = view as? NSScrollView else { return view.subviews.forEach(blurUnderTitle) }
        guard page.responds(to: Selector(("setTitlebarBackgroundStyle:"))) else { return }
        if pages.object(forKey: page) == nil { pages.setObject(PageStyle(page), forKey: page) }
        pages.object(forKey: page)?.takeBack()
    }

    /// Watches who draws what is behind the title: the scroll view itself (0) or the grey band (2).
    @MainActor private final class PageStyle: NSObject {
        private nonisolated static let key = "titlebarBackgroundStyle"
        private nonisolated(unsafe) weak var page: NSScrollView?

        init(_ page: NSScrollView) {
            self.page = page
            super.init()
            page.addObserver(self, forKeyPath: Self.key, context: nil)
        }

        deinit { page?.removeObserver(self, forKeyPath: Self.key) }

        nonisolated override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?,
                                               context: UnsafeMutableRawPointer?) {
            MainActor.assumeIsolated { takeBack() }
        }

        /// Not with a clear title bar (`toolbarBand`): the page wants nothing behind its buttons then.
        func takeBack() {
            guard let page, page.window?.titlebarAppearsTransparent == false, !page.isHiddenOrHasHiddenAncestor,
                  page.value(forKey: Self.key) as? Int == 2 else { return }
            page.setValue(0, forKey: Self.key)
        }
    }

    /// The toolbar SwiftUI makes when Now Playing closes is put just above the strip, out of sight with all its buttons.
    static func isToolbarOutside(_ strip: NSView) -> Bool {
        strip.subviews.contains { $0.className == "NSToolbarView" && !$0.frame.isEmpty && !$0.frame.intersects(strip.bounds) }
    }

    /// AppKit lays the title bar out afresh for an accessory only: an empty one, there for a moment.
    static func relayTitlebar(of window: NSWindow) {
        let nothing = NSTitlebarAccessoryViewController()
        nothing.layoutAttribute = .trailing
        nothing.view = NSView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        window.addTitlebarAccessoryViewController(nothing)
        DispatchQueue.main.async { nothing.removeFromParent() }
    }
}

/// Keeps the toolbar's buttons off the side panel, which runs up beside them: an empty accessory at the title bar's
/// right end, as wide as the panel. (An empty toolbar item would not do: a page's own items come after it.)
private struct ToolbarRoom: NSViewRepresentable {
    let width: CGFloat

    func makeNSView(context: Context) -> Holder { Holder() }

    func updateNSView(_ holder: Holder, context: Context) {
        holder.width = width
        holder.apply()
    }

    final class Holder: NSView {
        var width: CGFloat = 0
        private let room = NSTitlebarAccessoryViewController()

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        func apply() {
            guard let window, width > 0 else { return room.removeFromParent() }
            if room.parent == nil {
                room.layoutAttribute = .trailing
                room.view = Clear()
                room.view.frame.size = NSSize(width: width, height: 1)
                window.addTitlebarAccessoryViewController(room)
            }
            if room.view.frame.width != width { room.view.setFrameSize(NSSize(width: width, height: room.view.frame.height)) }
        }
    }

    /// Lets the pointer through to the panel.
    private final class Clear: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

// What follows a movement of the window's room, each apart from the window's own body: every run of that hands all the
// pages a new environment (`.searchable` and `.onSubmit` take functions, which SwiftUI cannot compare), and each cover
// of the page is then made again.

/// Keeps the player bar between the sidebar's edge and the side panel, picture by picture.
private struct BarPlace: ViewModifier {
    let room: WindowRoom

    func body(content: Content) -> some View {
        content
            .padding(.leading, room.edge)
            .padding(.trailing, room.panel.isInPlace ? room.panelWidth : 0)
    }
}

/// Makes the player bar apart from the window's body: a binding made there counts as read there, and the bar's is to the
/// side panel's tab.
private struct PlayerBarHolder<Bar: View>: View {
    let cover: @MainActor () -> WindowCover
    let bar: () -> Bar

    var body: some View { bar().disabled(cover() != .none) }
}

/// Keeps a page clear of the side panel, as a safe area: only the shelves, which are as wide as the window, go on under it.
private struct BesidePanel: ViewModifier {
    let room: WindowRoom

    func body(content: Content) -> some View {
        content.safeAreaPadding(.trailing, room.panelRoom)
    }
}

/// Keeps the toolbar clear of the side panel, and the split view to its rules.
private struct SplitViewFollows: View {
    let room: WindowRoom
    let cover: @MainActor () -> WindowCover

    var body: some View {
        let cover = cover()
        ToolbarRoom(width: cover == .none ? room.panelRoom : 0)
            .background { SplitViewRules(isCovered: cover != .none, isHidden: cover == .full, room: room) }
    }
}

/// Takes one of the system's things out of the toolbar while Now Playing covers the window.
private struct WithoutWhileCovered: ViewModifier {
    let item: ToolbarDefaultItemKind
    let cover: @MainActor () -> WindowCover

    func body(content: Content) -> some View {
        content.toolbar(removing: cover() == .none ? nil : item)
    }
}

private struct NoBackButtonWhileCovered: ViewModifier {
    let cover: @MainActor () -> WindowCover

    func body(content: Content) -> some View {
        content.navigationBarBackButtonHidden(cover() != .none)
    }
}

/// The toolbar's New Playlist, on the library's playlists.
private struct NewPlaylistButton: ViewModifier {
    let router: WindowRouter
    let session: SessionStore
    let cover: @MainActor () -> WindowCover
    @Binding var isMakingPlaylist: Bool

    func body(content: Content) -> some View {
        content.toolbar {
            if router.section == .library(.playlists), session.isSignedIn, cover() == .none {
                ToolbarItem(placement: .primaryAction) {
                    Button("New Playlist", systemImage: "plus") { isMakingPlaylist = true }
                        .help("Make a new playlist")
                }
            }
        }
    }
}

/// Puts the window's pages out of reach while Now Playing covers them, and out of sight once it covers them whole.
private struct BehindCover: ViewModifier {
    let router: WindowRouter
    let cover: @MainActor () -> WindowCover

    func body(content: Content) -> some View {
        let cover = cover()
        content
            // Disabling hands every page a new environment. Home has nothing in the toolbar, which is all that clicks
            // still reach, and gives up the keyboard in `SplitViewRules`.
            .modifier(Disabled(isDisabled: cover != .none && !router.isAtHome))
            .allowsHitTesting(cover == .none)
            .accessibilityHidden(cover != .none)
            .opacity(cover == .full ? 0 : 1)
    }

    /// Its own modifier, which runs only when the answer changes.
    private struct Disabled: ViewModifier {
        let isDisabled: Bool

        func body(content: Content) -> some View { content.disabled(isDisabled) }
    }
}

/// Gives the menus what they can ask of the window.
private struct OffersActions: ViewModifier {
    let cover: @MainActor () -> WindowCover
    let actions: @MainActor (_ isCovered: Bool) -> WindowActions

    func body(content: Content) -> some View {
        content.focusedSceneValue(\.browseWindow, actions(cover() != .none))
    }
}

/// Tells the window's room of the side panel's opening and closing.
private struct FollowsPanel: View {
    let room: WindowRoom
    let isOpen: @MainActor () -> Bool

    var body: some View {
        let isOpen = isOpen()
        Color.clear
            .onChange(of: isOpen, initial: true) { was, isOpen in
                // Open as the window opens: in its place at once.
                if was == isOpen { room.startPanel(open: isOpen) } else { room.movePanel(open: isOpen) }
            }
            .onChange(of: isOpen && room.isNarrow, initial: true) { _, crowded in room.crowds(crowded) }
    }
}

/// The side panel at its place, and its left edge, which the pointer drags.
private struct SidePanelHolder<Panel: View>: View {
    let room: WindowRoom
    let cover: @MainActor () -> WindowCover
    let panel: () -> Panel

    /// The side panel's width as the listener last dragged it.
    @AppStorage("sidePanelWidth") private var chosenWidth = 330.0
    @GestureState private var isDragged = false

    var body: some View {
        // Kept beyond the window's edge while closed, empty: made at the click, its glass and its switch held up the
        // slide's first picture.
        ZStack(alignment: .trailing) {
            if cover() != .full {
                panel()
                    .environment(\.sidePanelHasArrived, ![.closed, .ready, .comingIn].contains(room.panel))
                    .frame(width: room.panelWidth)
                    .overlay(alignment: .leading) { edge }
                    .disabled(room.panel == .closed || cover() != .none)
                    // Closed, its left edge lies on the window's right one, over the page's scroll bar.
                    .allowsHitTesting(room.panel != .closed)
                    .accessibilityHidden(room.panel == .closed)
                    .offset(x: room.panel.isInPlace ? 0 : room.panelWidth)
            }
        }
        .onChange(of: chosenWidth, initial: true) { room.choosePanel(width: chosenWidth) }
        .onChange(of: isDragged) { room.dragPanel(isDragged) }
    }

    private var edge: some View {
        Color.clear
            .frame(width: 10)
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .updating($isDragged) { _, isDragged, _ in isDragged = true }
                .onChanged { drag in choose(room.window - drag.location.x) })
            .offset(x: -5)
            .accessibilityElement()
            .accessibilityLabel("Side panel width")
            .accessibilityValue("\(Int(room.panelWidth)) points")
            .accessibilityAdjustableAction { direction in
                choose(room.panelWidth + (direction == .increment ? 20 : -20))
            }
    }

    private func choose(_ width: CGFloat) {
        chosenWidth = min(max(width, SidePanelRoom.widths.lowerBound), SidePanelRoom.widths.upperBound)
    }
}

/// What the app's menus can ask of the window in front (see `BrowseCommands`).
struct WindowActions {
    var canGoBack: Bool
    var back: @MainActor () -> Void
    /// Nil while Now Playing covers the pages.
    var reload: (@MainActor () -> Void)?
    var search: @MainActor () -> Void
    /// Nil while signed out: a playlist needs an account.
    var newPlaylist: (@MainActor () -> Void)?
}

extension FocusedValues {
    @Entry var browseWindow: WindowActions?
}

/// The Mac app's window: a sidebar (search, Home, Explore, the library, the listener's playlists, the account) and
/// one navigation stack beside it, with the player floating over the bottom of the pages and the app's side panel at
/// their right.
///
/// Like `BrowseShell`, it reads the `boomNavigator` the app set and hands its pages a copy whose `open` pushes onto
/// the stack; the other actions (equaliser, save to playlist, sign-in) pass through untouched.
public struct BrowseWindow<PlayerBar: View, SidePanel: View>: View {
    private let start: BrowseStart
    private let willOpen: (@MainActor () -> Void)?
    private let isPanelOpen: @MainActor () -> Bool
    private let cover: @MainActor () -> WindowCover
    private let playerBar: () -> PlayerBar
    private let sidePanel: () -> SidePanel
    /// Not a binding of the window's own: see `OpensRequests`.
    private let request: () -> Binding<BrowseEndpoint?>

    @Environment(AppServices.self) private var services
    @Environment(\.boomNavigator) private var incoming
    @Environment(\.openSettings) private var openSettings
    @State private var router: WindowRouter
    @State private var pagesNavigator: PagesNavigator
    @State private var search: SearchModel?
    @State private var playlists = SidebarPlaylists()
    @State private var home = WindowHome()
    @State private var isMakingPlaylist = false
    @State private var barHeight: CGFloat = 0
    /// Not read in `body`, nor in anything it makes in place: see `BarPlace`.
    @State private var room = WindowRoom()
    @FocusState private var isSearchFocused: Bool
    /// Says when an album or playlist could not be collected for downloading, or was cut at the song limit.
    private var collector: DownloadCollector { DownloadCollector.shared }

    /// The least gap between the floating player and what is beside it, and between it and a page's last row.
    private static var barMargin: CGFloat { 12 }
    private static var barBottom: CGFloat { 20 }

    /// - Parameters:
    ///   - start: The section or page shown first.
    ///   - request: A page asked for from outside the window (another window, the menu bar): the window opens it
    ///     and sets this back to nil.
    ///   - willOpen: Called before `navigator.open` pushes a page or ⌘F goes to the search field, so the app can
    ///     close a player that covers them.
    ///   - isPanelOpen: Shows `sidePanel` at the window's right. In a window too narrow for both, the sidebar hides
    ///     meanwhile, and comes back with the panel's closing unless the listener hid it. Its button still shows it.
    ///     A function, so that only what follows the panel reads it.
    ///   - cover: How far the app's full Now Playing, laid over this view, covers it. From the first moment the
    ///     search field gives up the keyboard, nothing here can be reached, and the toolbar keeps only the window's
    ///     own buttons; once it is full, nothing here is drawn. A function, as `isPanelOpen` is.
    ///   - playerBar: Always drawn, floating over the bottom of the pages; it draws its own glass, and its own look
    ///     for when nothing is loaded. The pages keep their last rows clear of whatever height it takes.
    ///   - sidePanel: The side panel's content, below the toolbar (which takes the clicks on its own height), on a ground
    ///     of its own that runs to the window's edges. It takes its width from the pages, never from
    ///     the window, and the listener drags its left edge.
    public init(
        start: BrowseStart = .tab(.home), request: Binding<BrowseEndpoint?> = .constant(nil),
        willOpen: (@MainActor () -> Void)? = nil, isPanelOpen: @escaping @MainActor () -> Bool = { false },
        cover: @escaping @MainActor () -> WindowCover = { .none },
        @ViewBuilder playerBar: @escaping () -> PlayerBar, @ViewBuilder sidePanel: @escaping () -> SidePanel
    ) {
        self.start = start
        self.request = { request }
        self.willOpen = willOpen
        self.isPanelOpen = isPanelOpen
        self.cover = cover
        self.playerBar = playerBar
        self.sidePanel = sidePanel
        let router = WindowRouter(start: start)
        _router = State(initialValue: router)
        _pagesNavigator = State(initialValue: PagesNavigator(router: router))
    }

    public var body: some View {
        let _ = pagesNavigator.follow(incoming, willOpen: willOpen)
        NavigationSplitView(columnVisibility: columns) {
            WindowSidebar(router: router, playlists: playlists, onNewPlaylist: { isMakingPlaylist = true })
                .navigationSplitViewColumnWidth(
                    min: WindowRoom.sidebarWidths.lowerBound, ideal: 230, max: WindowRoom.sidebarWidths.upperBound)
                // The split view opens the column at its own narrow default otherwise (144 points), cutting the
                // section names and the account.
                .frame(minWidth: 220, idealWidth: 230)
                .modifier(WithoutWhileCovered(item: .sidebarToggle, cover: cover))
        } detail: {
            PagesBesideSidebar(room: room, isShelves: router.isAtHome) { detail }
                .background { SplitViewFollows(room: room, cover: cover) }
                .modifier(WithoutWhileCovered(item: .title, cover: cover))
        }
        // Over the whole split view, beside the sidebar: inside the pages' column, a pushed page is drawn over
        // anything laid over the stack, and the bar was hidden on every page but the first.
        .overlay(alignment: .bottomTrailing) {
            floatingBar.modifier(BarPlace(room: room))
        }
        .overlay(alignment: .trailing) {
            SidePanelHolder(room: room, cover: cover, panel: sidePanel)
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { room.resize(window: $0) }
        .background { FollowsPanel(room: room, isOpen: isPanelOpen) }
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
        .modifier(BehindCover(router: router, cover: cover))
        .environment(\.boomNavigator, pagesNavigator.navigator)
        .modifier(OffersActions(cover: cover, actions: actions))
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
        .modifier(OpensRequests(request: request(), open: pagesNavigator.navigator.open))
        .onChange(of: DownloadsRequest.shared.isWanted, initial: true) { _, wanted in
            guard wanted else { return }
            DownloadsRequest.shared.isWanted = false
            willOpen?()
            router.show(.downloads)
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
                .reservesShellBars()
                .modifier(BesidePanel(room: room))
                .pageControls()
                .navigationDestination(for: BrowseRoute.self) { route in
                    RouteScreen(route: route)
                        .id(router.reloads[route, default: 0])
                        .reservesShellBars()
                        .modifier(BesidePanel(room: room))
                        .pageControls()
                        .modifier(NoBackButtonWhileCovered(cover: cover))
                }
        }
        .environment(\.shellBarsHeight, barsHeight)
        .tint(BoomColor.textPrimary)
        .modifier(NewPlaylistButton(
            router: router, session: services.session, cover: cover, isMakingPlaylist: $isMakingPlaylist))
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
        PlayerBarHolder(cover: cover, bar: playerBar)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { barHeight = $0 }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Self.barMargin)
            .padding(.bottom, Self.barBottom)
    }

    /// What the pages keep clear at their bottom: the floating player and its margins.
    private var barsHeight: CGFloat {
        barHeight + Self.barBottom + Self.barMargin
    }

    /// The split view's columns, from the room's `sidebar`. Not followed: every fold goes through AppKit (`SplitViewRules`),
    /// and the split view made again for it would hand all the pages a new environment. The sidebar's button does nothing
    /// but write here; so does the split view, late (`FoldReport`).
    private var columns: Binding<NavigationSplitViewVisibility> {
        let room = room
        return Binding(get: { room.sidebar.columns }, set: { room.columnsWritten($0) })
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

    private func actions(isCovered: Bool) -> WindowActions {
        let router = router
        let isMakingPlaylist = $isMakingPlaylist
        let reload: @MainActor () -> Void = { router.reload() }
        let newPlaylist: (@MainActor () -> Void)? = { isMakingPlaylist.wrappedValue = true }
        return WindowActions(
            canGoBack: !router.path.isEmpty && !isCovered,
            back: { router.back() },
            reload: isCovered ? nil : reload,
            search: {
                willOpen?()
                isSearchFocused = true
            },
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

/// Opens the pages asked for from outside the window. Apart from the window's own view, because SwiftUI counts a
/// binding into an observable object as changed on every update: held by the window, it made the window and its page
/// again for each row that scrolled into view, 10 to 20 ms each time.
private struct OpensRequests: ViewModifier {
    @Binding var request: BrowseEndpoint?
    let open: @MainActor (BrowseEndpoint) -> Void

    func body(content: Content) -> some View {
        content.onChange(of: request, initial: true) { _, wanted in
            guard let wanted else { return }
            request = nil
            open(wanted)
        }
    }
}

/// The window's navigator, the same one for as long as the window lives. SwiftUI cannot compare one made of new
/// functions with the last: made afresh by the window's body, it had every row and card of the page made again.
@MainActor
private final class PagesNavigator {
    private let router: WindowRouter
    private var outside = BoomNavigator()
    private var willOpen: (@MainActor () -> Void)?

    init(router: WindowRouter) { self.router = router }

    func follow(_ outside: BoomNavigator, willOpen: (@MainActor () -> Void)?) {
        (self.outside, self.willOpen) = (outside, willOpen)
    }

    private(set) lazy var navigator = BoomNavigator(
        open: { [weak self] endpoint in
            self?.willOpen?()
            self?.router.push(.page(endpoint))
        },
        openEqualizer: { [weak self] in self?.outside.openEqualizer() },
        addToPlaylist: { [weak self] in self?.outside.addToPlaylist($0) },
        signIn: { [weak self] in self?.outside.signIn() },
        addAccount: { [weak self] in self?.outside.addAccount() })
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

    /// Takes the playlist out of the list at once and asks for its deletion; a refusal puts it back and returns why.
    func delete(_ playlist: PlaylistItem, api: any MusicAPI) async -> String? {
        let account = shown.account
        guard let index = shown.items.firstIndex(of: playlist) else { return nil }
        shown.items.remove(at: index)
        do {
            try await api.deletePlaylist(id: playlist.id)
            return nil
        } catch {
            // Not into another account's list, should the listener have switched meanwhile.
            if account == shown.account, !shown.items.contains(playlist) {
                shown.items.insert(playlist, at: min(index, shown.items.count))
            }
            return userMessage(for: error) + " The playlist is still in your library."
        }
    }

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
    @Environment(\.boomNavigator) private var navigator
    @AppStorage("sidebar.folded") private var folds = SidebarFolds()
    @State private var isOverPlaylistsHeading = false
    @State private var editing: PlaylistItem?
    @State private var deleting: PlaylistItem?
    @State private var refusal: String?

    private static let likedMusic = PlaylistItem(id: "LM", title: "Liked Music")

    private var selection: Binding<WindowSection?> {
        Binding(get: { router.section == .search ? nil : router.section }, set: { new in
            if let new { router.show(new) }
        })
    }

    private func isExpanded(_ heading: SidebarFolds.Heading) -> Binding<Bool> {
        Binding(get: { folds.isExpanded(heading) }, set: { folds.set(heading, expanded: $0) })
    }

    var body: some View {
        List(selection: selection) {
            Section {
                row("Home", "house", .home)
                row("Explore", "safari", .explore)
            }
            Section("Library", isExpanded: isExpanded(.library)) {
                ForEach(LibrarySection.allCases, id: \.self) { section in
                    row(section.title, section.symbol, .library(section))
                }
                row("Downloads", "arrow.down.circle", .downloads)
                row(ListeningShelves.topTitle, "chart.bar", .topSongs)
                row("History", "clock.arrow.circlepath", .history)
            }
            if services.session.isSignedIn {
                Section(isExpanded: isExpanded(.playlists)) {
                    playlistRow(Self.likedMusic, symbol: "hand.thumbsup")
                    // "My Top 100" has its own row above.
                    ForEach(playlists.items.filter { !services.listening.sharedPlaylists.contains($0.id) }) { playlist in
                        playlistRow(playlist)
                    }
                } header: {
                    HStack {
                        Text("Playlists")
                        Spacer()
                        Button("New Playlist", systemImage: "plus", action: onNewPlaylist)
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .help("Make a new playlist")
                            .opacity(isOverPlaylistsHeading ? 1 : 0)
                    }
                    .contentShape(Rectangle())
                    .onHover { isOverPlaylistsHeading = $0 }
                }
            }
        }
        // Yellow glyphs beside names in the label colour; the system greys them while the window is not in front.
        .listItemTint(.fixed(BoomColor.accent))
        .background { PlainSelection() }
        // Beside the list, not over it: no row shows through.
        .modifier(SidebarFoot())
        .sheet(item: $editing, onDismiss: reloadPlaylists) { playlist in
            PlaylistEditorLoader(playlist: playlist, onChanged: {})
                .environment(services)
        }
        .confirmationDialog(
            deleting.map { "Delete “\($0.title)”?" } ?? "Delete this playlist?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible, presenting: deleting
        ) { playlist in
            Button("Delete", role: .destructive) { delete(playlist) }
        } message: { _ in
            Text("The playlist and the order of its songs will be gone. The songs themselves stay on BoomBoom.")
        }
        .alert(
            "Couldn't delete the playlist",
            isPresented: Binding(get: { refusal != nil }, set: { if !$0 { refusal = nil } }), presenting: refusal
        ) { _ in
            Button("OK") {}
        } message: {
            Text($0)
        }
    }

    private func row(_ title: String, _ symbol: String, _ section: WindowSection) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: symbol).modifier(AccentOnSelection())
        }
        .lineLimit(1)
        .modifier(SidebarSelection(isSelected: router.section == section))
        .tag(section)
    }

    /// A playlist: its cover in the glyph's place (`symbol` for one that has none of its own), and the moving bars
    /// while its songs are what plays.
    private func playlistRow(_ playlist: PlaylistItem, symbol: String = "music.note.list") -> some View {
        let player = services.player
        let source = player.source?.endpoint
        let isPlayingThis = player.current != nil && source?.pageType == .playlist && source?.browseId == playlist.id
        return Label {
            HStack(spacing: 6) {
                Text(playlist.title)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if isPlayingThis {
                    SidebarBars(isAnimating: player.isPlayingOrAboutTo)
                }
            }
        } icon: {
            if playlist.artwork == .empty {
                Image(systemName: symbol).modifier(AccentOnSelection())
            } else {
                ArtworkView(playlist.artwork, width: 18, cornerRadius: 4)
            }
        }
        .contextMenu {
            ForEach(SidebarPlaylistAction.offered(for: playlist.id), id: \.self) { action in
                menuItem(action, playlist)
            }
        }
        .modifier(SidebarSelection(isSelected: router.section == .playlist(playlist.id)))
        .tag(WindowSection.playlist(playlist.id))
    }

    @ViewBuilder
    private func menuItem(_ action: SidebarPlaylistAction, _ playlist: PlaylistItem) -> some View {
        let actions = ItemActions(services: services, navigator: navigator)
        let item = MusicItem.playlist(playlist)
        switch action {
        case .play: Button("Play", systemImage: "play") { actions.play(item) }
        case .shuffle: Button("Shuffle", systemImage: "shuffle") { actions.play(item, shuffled: true) }
        case .playNext:
            Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                actions.enqueue(item, next: true)
            }
        case .addToQueue:
            Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") {
                actions.enqueue(item, next: false)
            }
        case .edit:
            Divider()
            Button("Edit…", systemImage: "pencil") { editing = playlist }
        case .delete:
            Button("Delete…", systemImage: "trash", role: .destructive) { deleting = playlist }
        }
    }

    private func reloadPlaylists() {
        Task {
            await playlists.load(
                api: services.api, signedIn: services.session.isSignedIn, account: services.session.revision)
            guard case .playlist(let shown) = router.section, shown != "LM",
                  !playlists.items.contains(where: { $0.id == shown }) else { return }
            router.show(.library(.playlists))
        }
    }

    private func delete(_ playlist: PlaylistItem) {
        Task {
            refusal = await playlists.delete(playlist, api: services.api)
            guard refusal == nil else { return }
            // Its songs may no longer be in any playlist.
            await services.playlists.refresh()
            if router.section == .playlist(playlist.id) {
                router.show(.library(.playlists))
            } else if router.section == .library(.playlists) {
                router.reload()
            }
        }
    }
}

/// The chosen row as Apple Music shows it: a grey ground and its name in semibold, whoever has the keyboard.
private struct SidebarSelection: ViewModifier {
    let isSelected: Bool

    func body(content: Content) -> some View {
        content
            .fontWeight(isSelected ? .semibold : nil)
            .listRowBackground(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(.white.opacity(isSelected ? 0.12 : 0))
                    .padding(.horizontal, 10))
    }
}

/// The glyph of the chosen row keeps the accent, where the system would write white for a list with the keyboard.
private struct AccentOnSelection: ViewModifier {
    @Environment(\.backgroundProminence) private var prominence

    func body(content: Content) -> some View {
        // No colour at all otherwise: any ends the system's greying of a window behind.
        if prominence == .increased { content.foregroundStyle(BoomColor.accent) } else { content }
    }
}

/// Has the sidebar's list draw no selection of its own, which is yellow while it has the keyboard (`SidebarSelection`
/// draws ours). The list keeps the selection and the keyboard.
private struct PlainSelection: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ probe: Probe, context: Context) { probe.apply() }

    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }

        func apply() {
            guard let list = sequence(first: superview, next: \.?.superview).lazy
                .compactMap({ $0.flatMap { Self.list(in: $0) } }).first else { return }
            if list.selectionHighlightStyle != .none { list.selectionHighlightStyle = .none }
        }

        private static func list(in view: NSView) -> NSOutlineView? {
            (view as? NSOutlineView) ?? view.subviews.lazy.compactMap { list(in: $0) }.first
        }
    }
}

/// The account under the list, flat, below a line over the sidebar's whole width.
private struct SidebarFoot: ViewModifier {
    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            content
            Color.white.opacity(0.1).frame(height: 1)
            SidebarAccount()
        }
    }
}

/// The moving bars of the playlist that is playing.
private struct SidebarBars: View {
    let isAnimating: Bool

    var body: some View {
        NowPlayingBars(isAnimating: isAnimating, color: BoomColor.accent)
            .frame(width: 12, height: 12)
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
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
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
            Button("Reload Page") { window?.reload?() }
                .keyboardShortcut("r")
                .disabled(window?.reload == nil)
            Divider()
        }
    }
}
#endif

