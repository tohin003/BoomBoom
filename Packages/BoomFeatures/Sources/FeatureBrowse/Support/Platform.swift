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

    /// The navigation bar's big title.
    func largeTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.large)
        #else
        self
        #endif
    }

    /// The navigation bar's background, once it shows.
    func navigationBarBackground(_ color: Color) -> some View {
        #if os(iOS)
        toolbarBackground(color, for: .navigationBar)
        #else
        self
        #endif
    }

    /// Hides the navigation bar of a screen that draws its own top bar.
    func hidesNavigationBar() -> some View {
        #if os(iOS)
        toolbar(.hidden, for: .navigationBar)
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
