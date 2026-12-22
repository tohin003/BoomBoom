#if os(macOS)
import AppKit
import BoomDesign
import SwiftUI

/// How the pages keep up with the sidebar's edge. A page is laid out once for a movement and not for every picture of it:
/// while the edge moves, the pages keep one width, the wider of the two, so that nothing is uncovered at their right, and
/// are moved with the edge as one finished piece; where it rests they are laid out for good. Changed only by `next(_:)`.
enum PagesHold: Equatable {
    /// The window is opening: the pages are wherever the split view puts them.
    case opening
    case still
    /// The edge moves; the pages are laid out this wide.
    case moving(width: CGFloat)

    enum Event {
        /// The sidebar folds or comes back in a window this wide.
        case folds(window: CGFloat)
        /// The edge is somewhere else than it was: dragged, if nothing folds.
        case edgeMoved(window: CGFloat)
        /// It has not moved for a moment.
        case edgeRests
    }

    func next(_ event: Event) -> PagesHold {
        switch (self, event) {
        case (.opening, .folds), (.opening, .edgeMoved): .opening
        case (_, .folds(let window)): .moving(width: window)
        case (.still, .edgeMoved(let window)): .moving(width: window - WindowRoom.sidebarWidths.lowerBound)
        case (.moving, .edgeMoved): self
        case (_, .edgeRests): .still
        }
    }

    var width: CGFloat? { if case .moving(let width) = self { width } else { nil } }
}

/// The side panel's way in and out. The page under it is laid out once, while the panel lies still: when it has come, and
/// before it goes. So is the panel itself, before it comes. Changed only by `next(_:)`.
enum SidePanelMove: Equatable {
    case closed
    /// Asked for, just past the window's right edge.
    case ready
    case comingIn
    /// In its place, over pages that have not yet left it its room.
    case landed
    /// In its place, and the pages leave it its room.
    case open
    /// Still in its place, over pages that have theirs back.
    case leaving
    case goingOut

    enum Event {
        case asked(open: Bool)
        /// What the state shows has been drawn.
        case drawn
        /// The slide has ended.
        case arrived
    }

    func next(_ event: Event) -> SidePanelMove {
        switch (self, event) {
        case (.closed, .asked(open: true)): .ready
        case (.ready, .drawn), (.goingOut, .asked(open: true)): .comingIn
        case (.comingIn, .arrived): .landed
        case (.landed, .drawn), (.leaving, .asked(open: true)): .open
        case (.open, .asked(open: false)): .leaving
        case (.leaving, .drawn), (.comingIn, .asked(open: false)), (.landed, .asked(open: false)): .goingOut
        case (.goingOut, .arrived), (.ready, .asked(open: false)): .closed
        case (_, .asked), (_, .drawn), (_, .arrived): self
        }
    }

    var isSliding: Bool { [.comingIn, .goingOut].contains(self) }
    var isInPlace: Bool { [.comingIn, .landed, .open, .leaving].contains(self) }
}

extension ShelfRoom {
    /// In a window this wide whose sidebar's edge rests here. Folded away, the sidebar counts with the width it last had,
    /// and with its least before it ever showed.
    func next(window: CGFloat, edge: CGFloat) -> ShelfRoom {
        let least = WindowRoom.sidebarWidths.lowerBound
        return ShelfRoom(cards: window - (edge >= least ? edge : max(least, reach - cards)), reach: window)
    }
}

/// The window's room as it is in this picture, and who has it: the sidebar, the pages, the side panel. Apart from the window's own state, and written only when a value
/// changes: a movement changes some of it with every picture, and only the views that read that part follow.
@MainActor
@Observable
final class WindowRoom {
    nonisolated static let sidebarWidths: ClosedRange<CGFloat> = 220...320

    /// Where the sidebar ends. Changes with every picture of a movement: the window's own body must not read it.
    private(set) var edge: CGFloat = 0
    /// The edge the pages are laid out for: where it last rested.
    private(set) var pagesEdge: CGFloat = 0
    /// Too narrow for the sidebar and the side panel both.
    private(set) var isNarrow = false
    /// Each changed only by its `next(_:)`.
    @ObservationIgnored private(set) var sidebar = SidebarState.shown
    @ObservationIgnored private var report = FoldReport.none
    /// What a press of the toolbar's button asks for, until the split view folds for it.
    @ObservationIgnored private var asksToFold: Bool?
    private(set) var panel = SidePanelMove.closed
    private var isPanelDragged = false
    private(set) var panelWidth = SidePanelRoom.widths.lowerBound
    private(set) var hold = PagesHold.opening
    /// Nil until the window has a width.
    private(set) var shelves: ShelfRoom?

    @ObservationIgnored private(set) var window: CGFloat = 0
    @ObservationIgnored private var chosen: CGFloat = 0
    @ObservationIgnored private var rest: Task<Void, Never>?
    /// The panel's latest slide: the end of an earlier one, turned round on its way, means nothing.
    @ObservationIgnored private var slide = 0

    // MARK: The side panel

    /// What the side panel takes from the pages. While its edge is dragged they reach under it as far as it can go, and
    /// are laid out for its width once it is let go.
    var panelRoom: CGFloat {
        guard panel == .open else { return 0 }
        return isPanelDragged ? SidePanelRoom.widths.lowerBound : panelWidth
    }

    /// As the window opens, nothing slides.
    func startPanel(open: Bool) {
        guard panel == .closed, open else { return }
        panel = [.asked(open: true), .drawn, .arrived, .drawn].reduce(panel) { $0.next($1) }
    }

    /// A slide begins only after what it moves has been laid out and drawn, or it would lose its first pictures to that.
    func movePanel(open: Bool) {
        guard !panel.isSliding, panel != .landed else { return slidePanel(.asked(open: open)) }
        panel = panel.next(.asked(open: open))
        let waiting = panel
        guard waiting == .ready || waiting == .leaving else { return }
        DispatchQueue.main.async { [self] in
            if panel == waiting { slidePanel(.drawn) }
        }
    }

    private func slidePanel(_ event: SidePanelMove.Event) {
        slide += 1
        let this = slide
        withAnimation(.spring(duration: 0.35, bounce: 0), completionCriteria: .removed) {
            panel = panel.next(event)
        } completion: { [self] in
            guard this == slide else { return }
            panel = panel.next(.arrived)
            // The panel's own content comes first; the pages under it follow in a picture of their own.
            Task {
                try? await Task.sleep(for: .milliseconds(150))
                if this == slide, panel == .landed { panel = panel.next(.drawn) }
            }
        }
    }

    func choosePanel(width: CGFloat) {
        chosen = width
        fitPanel()
    }

    func dragPanel(_ isDragged: Bool) { isPanelDragged = isDragged }

    // MARK: The sidebar

    /// Folds the split view's sidebar or brings it back, as its button does. Nil until the split view is there, which then
    /// opens as `sidebar` says.
    @ObservationIgnored var foldSidebar: (@MainActor (Bool) -> Void)?
    /// Has the window do now what it has been told to change.
    @ObservationIgnored var finishUpdates: (@MainActor () -> Void)?

    /// The sidebar's button, its menu item or its dragged edge folds it or brings it back: known just before it starts,
    /// which is when the pages are laid out for it. (The split view tells its binding only once the sidebar has arrived.)
    /// False when the window folds it itself, for the side panel: the pages know by then.
    func sidebarMoves(isFolded: Bool) -> Bool {
        report = report.next(.folds)
        guard isFolded != (sidebar.columns == .detailOnly) else { return false }
        sidebarFolds()
        sidebar = sidebar.next(.button(show: !isFolded))
        return true
    }

    /// The split view's binding was written to: by the toolbar's button, which only asks, or by the split view, which has
    /// nothing new to say. The answer waits until the button's own update is over: folded in it, the split view is made
    /// again, and every page with it, in the middle of the movement.
    func columnsWritten(_ columns: NavigationSplitViewVisibility) {
        let isFolded = columns == .detailOnly, isShown = isFolded == (sidebar.columns == .detailOnly)
        let isPress = report.isPress(isShown: isShown)
        report = report.next(.written(isShown: isShown))
        guard isPress else { return }
        // Pressed again before that: taken back.
        asksToFold = asksToFold == nil ? isFolded : nil
        DispatchQueue.main.async { [self] in
            guard let isFolded = asksToFold else { return }
            finishUpdates?()
            asksToFold = nil
            foldSidebar?(isFolded)
        }
    }

    /// The side panel leaves the pages too little room, or no longer does.
    func crowds(_ isCrowded: Bool) {
        let next = sidebar.next(.crowded(isCrowded))
        guard next != sidebar else { return }
        sidebar = next
        sidebarFolds()
        // Once the pages are laid out for it.
        DispatchQueue.main.async { [self] in foldSidebar?(sidebar.columns == .detailOnly) }
    }

    func sidebarFolds() {
        change(.folds(window: window))
        waitForRest()
    }

    func moveEdge(to place: CGFloat) {
        guard place != edge else { return }
        edge = place
        change(.edgeMoved(window: window))
        if hold == .opening {
            pagesEdge = place
            fitShelves()
        }
        waitForRest()
    }

    func resize(window: CGFloat) {
        self.window = window
        let narrow = window > 0 && window < SidePanelRoom.forBoth
        if narrow != isNarrow { isNarrow = narrow }
        fitPanel()
        fitShelves()
    }

    private func waitForRest() {
        rest?.cancel()
        rest = Task { [weak self] in
            // The system's movement ends slowly: several pictures in a row can show the same whole point.
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled, let self else { return }
            if pagesEdge != edge { pagesEdge = edge }
            change(.edgeRests)
            report = report.next(.rests)
            fitPanel()
            fitShelves()
        }
    }

    private func change(_ event: PagesHold.Event) {
        let next = hold.next(event)
        if next != hold { hold = next }
    }

    private func fitShelves() {
        guard window > 0 else { return }
        let next = (shelves ?? ShelfRoom(cards: window, reach: window)).next(window: window, edge: pagesEdge)
        if next != shelves { shelves = next }
    }

    private func fitPanel() {
        let width = SidePanelRoom.width(chosen: chosen, window: window, sidebar: pagesEdge)
        if width != panelWidth { panelWidth = width }
    }
}

/// Puts the pages beside the sidebar, as `WindowRoom` says. The split view gives them the whole window and tells them of
/// the sidebar through their safe area, which changes with every picture of its movement and had every shelf of the page
/// laid out again each time: they get a safe area of their own instead, which stays still.
struct PagesBesideSidebar<Pages: View>: View {
    let room: WindowRoom
    /// The page shown is made of shelves, which look the same at any width.
    var isShelves = false
    @ViewBuilder let pages: Pages

    var body: some View {
        AsksForNothing(width: room.hold.width.map { $0 + room.pagesEdge }) {
            pages
                .safeAreaPadding(.leading, room.pagesEdge)
                .environment(\.shelfRoom, room.shelves)
        }
        .ignoresSafeArea(.container, edges: .leading)
        .background {
            // Measured beside the pages: the sidebar's own width still said its least after it had folded and come
            // back wider.
            Color.clear
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minX } action: { room.moveEdge(to: $0) }
        }
        .background { FollowsEdge(room: room, fades: !isShelves) }
    }
}

/// Apart from the pages' own view, which has nothing to do with every picture of a movement.
private struct FollowsEdge: View {
    let room: WindowRoom
    let fades: Bool

    var body: some View {
        PagesShift(
            points: room.edge - room.pagesEdge, hold: room.hold, fades: fades,
            measure: PagesMeasure(width: room.hold.width, edge: room.pagesEdge, panel: room.panelRoom))
    }
}

/// What the pages are laid out for.
struct PagesMeasure: Equatable {
    var width: CGFloat?
    var edge: CGFloat
    /// What the side panel takes: the page ends there, and only its shelves go on under the panel.
    var panel: CGFloat
}

/// Moves the split view's column that the pages are in, as it is drawn, without anything in it hearing of it. Where the
/// pages are laid out for another width, grids and tables change at once, and with the side
/// panel's room what is behind its glass: the old page fades into the new one.
private struct PagesShift: NSViewRepresentable {
    let points: CGFloat
    let hold: PagesHold
    let fades: Bool
    let measure: PagesMeasure

    final class Measured: NSView { var measure: PagesMeasure? }

    func makeNSView(context: Context) -> Measured { Measured() }

    func updateNSView(_ view: Measured, context: Context) {
        var column = view.superview
        while let above = column?.superview, !(above is NSSplitView) { column = above }
        guard let column, column.superview != nil, let layer = column.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.sublayerTransform = CATransform3DMakeTranslation(points, 0, 0)
        CATransaction.commit()
        guard hold != .opening else { return }
        defer { view.measure = measure }
        guard let old = view.measure, fades ? old != measure : old.panel != measure.panel else { return }
        let fade = CATransition()
        fade.type = .fade
        fade.duration = 0.2
        // Setting out, the old page goes along with the new one. Arrived, the shift is over in the same picture: the old
        // page fades from where the shift had it.
        (hold.width == nil ? layer : column.subviews.first?.layer)?.add(fade, forKey: "pagesMeasure")
    }
}

/// Takes the size it is offered and asks for none: an unspecified size is answered with zero. What the pages' column
/// shows sits in it, so no page can give the window a least size, which AppKit answered by widening the window, or by
/// aborting the app when the layout never settled.
struct AsksForNothing: Layout {
    /// The width the pages are laid out at in place of the one offered: what is over is cut at the window's edge.
    var width: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: .zero)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let size = CGSize(width: max(width ?? 0, bounds.width), height: bounds.height)
        for view in subviews { view.place(at: bounds.origin, proposal: ProposedViewSize(size)) }
    }
}
#endif
