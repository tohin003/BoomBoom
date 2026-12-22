import SwiftUI

// The few calls that exist only on the iPhone. Each iOS branch is the call the screens made before; on the Mac the
// window's toolbar belongs to the Mac frame, so the navigation-bar calls do nothing there.

extension View {
    /// The navigation bar's small title.
    func inlineTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }

    /// The bar of a tab's first page: its large title and the account in one row. The Mac's first pages open with their
    /// title themselves (`pageTitle`), and its sidebar has the account.
    func tabRootBar(_ title: String) -> some View {
        #if os(iOS)
        navigationTitle(title)
            .toolbarTitleDisplayMode(.inlineLarge)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { AccountButton() }
                    .sharedBackgroundVisibility(.hidden)
            }
        #else
        self
        #endif
    }

    /// A list row's swipe actions. On the Mac the same actions are also in the row's right-click menu, where a
    /// pointer finds them.
    func rowActions<Actions: View>(
        edge: HorizontalEdge = .trailing, allowsFullSwipe: Bool = true, @ViewBuilder content: () -> Actions
    ) -> some View {
        #if os(iOS)
        swipeActions(edge: edge, allowsFullSwipe: allowsFullSwipe, content: content)
        #else
        swipeActions(edge: edge, allowsFullSwipe: allowsFullSwipe, content: content)
            .contextMenu(menuItems: content)
        #endif
    }

    /// A menu in the toolbar. The pages' borderless style (`pageControls`) reaches it too, and on the Mac draws it as
    /// a narrow capsule instead of the toolbar's round button.
    func toolbarMenu() -> some View {
        #if os(iOS)
        self
        #else
        buttonStyle(.automatic)
        #endif
    }

    /// A sheet's size. The iPhone sizes sheets itself; a Mac sheet is as small as its content allows, and a list
    /// has no size of its own.
    func sheetFrame() -> some View {
        #if os(iOS)
        self
        #else
        frame(minWidth: 440, idealWidth: 480, minHeight: 420, idealHeight: 560)
        #endif
    }
}

#if os(iOS)
/// Returns a moment later, once nothing is being scrolled: while a finger or its fling moves a page, the main run loop is
/// not in its default mode.
@MainActor
func idleMoment() async {
    try? await Task.sleep(for: .milliseconds(80))
    await withCheckedContinuation { moment in
        RunLoop.main.perform(inModes: [.default]) { moment.resume() }
    }
}
#endif

extension ToolbarItemPlacement {
    /// The leading end of the navigation bar; on the Mac, the toolbar's navigation place.
    static var barLeading: ToolbarItemPlacement {
        #if os(iOS)
        .topBarLeading
        #else
        .navigation
        #endif
    }

    /// The trailing end of the navigation bar; on the Mac, the toolbar's primary place.
    static var barTrailing: ToolbarItemPlacement {
        #if os(iOS)
        .topBarTrailing
        #else
        .primaryAction
        #endif
    }
}
