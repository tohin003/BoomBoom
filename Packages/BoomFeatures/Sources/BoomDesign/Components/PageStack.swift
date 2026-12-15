import SwiftUI

/// A page's column of shelves in its scroll view: made whole on the Mac, where a shelf or row made in the middle of
/// a scroll held up that frame (30 to 60 ms); made as it comes into view on the iPhone. For pages of a bounded
/// length: a list that grows as it is scrolled keeps its rows lazy.
public struct PageStack<Content: View>: View {
    private let alignment: HorizontalAlignment
    private let content: Content

    public init(alignment: HorizontalAlignment = .center, @ViewBuilder content: () -> Content) {
        self.alignment = alignment
        self.content = content()
    }

    public var body: some View {
        #if os(macOS)
        VStack(alignment: alignment, spacing: 0) { content }
        #else
        LazyVStack(alignment: alignment, spacing: 0) { content }
        #endif
    }
}
