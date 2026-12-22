import BoomDesign
import SwiftUI

extension View {
    /// Opens a page of the Mac window with its title, large, above this view; the toolbar shows the title once that
    /// has scrolled away. Put it on what the page's scroll view holds (its stack), not on the scroll view. The
    /// iPhone's bar draws the title itself (`tabRootBar`, `headingTitle`).
    func pageTitle(_ title: String) -> some View {
        #if os(macOS)
        modifier(PageTitle(title: title))
        #else
        navigationTitle(title)
        #endif
    }
}

#if os(macOS)
private struct PageTitle: ViewModifier {
    let title: String
    @State private var isScrolledAway = false

    func body(content: Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(BoomFont.pageTitle)
                .foregroundStyle(BoomColor.textPrimary)
                .lineLimit(2)
                .padding(.horizontal, BoomMetrics.margin)
                .padding(.top, 8)
                .padding(.bottom, 12)
                .accessibilityAddTraits(.isHeader)
                .onGeometryChange(for: Bool.self) { proxy in
                    // The last line of the title is about to pass under the toolbar.
                    proxy.frame(in: .scrollView).maxY < 20
                } action: { isScrolledAway = $0 }
            content
        }
        .navigationTitle(isScrolledAway ? title : "")
        .toolbarBand(isScrolledAway)
    }
}
#endif
