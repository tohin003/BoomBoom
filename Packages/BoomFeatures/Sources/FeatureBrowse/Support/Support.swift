import BoomDesign
import BoomModels
import SwiftUI

/// A screen that can be pushed onto a tab's stack.
enum BrowseRoute: Hashable {
    /// An album, an artist, a playlist, or any other page of shelves.
    case page(BrowseEndpoint)
    case charts
    case moods
    /// One section of the Library, on a page of its own.
    case library(LibrarySection)
    /// The songs, albums and playlists kept on the phone.
    case downloads
    /// One downloaded album or playlist, by its browse id.
    case downloadedCollection(String)
    /// "My Top 100": the listener's most played songs, kept on the phone.
    case topSongs
    /// What the listener played, by day.
    case history
}

/// Shows skeletons, an error with Retry, or the content, from a `LoadState`.
struct LoadStateView<Value, Content: View>: View {
    let state: LoadState<Value>
    var style: LoadingView.Style = .shelves
    let retry: () -> Void
    @ViewBuilder let content: (Value) -> Content

    var body: some View {
        switch state {
        case .loading:
            ScrollView { LoadingView(style).padding(.top, 8) }
                .scrollDisabled(true)
        case .failed(let message):
            ScrollView { PageErrorView(message, retry: retry) }
        case .loaded(let value):
            content(value)
        }
    }
}

extension EnvironmentValues {
    /// Goes up when the listener taps the tab that is already selected and at its root: scroll to the top.
    @Entry var tabReselect = 0
}

/// Shows the page's name in the navigation bar once its own big title has scrolled away.
struct CollapsingTitle: ViewModifier {
    let title: String
    let isShown: Bool

    func body(content: Content) -> some View {
        content
            .navigationTitle(isShown ? title : "")
            .inlineTitle()
            .toolbarBand(isShown)
            .animation(.easeInOut(duration: 0.2), value: isShown)
    }
}

/// `CollapsingTitle` for a page with a table of songs: only this reads whether the title shows. As a state of the page
/// itself it made the page, its table and every row in view again in the frame that showed the title.
struct TrackedTitle: ViewModifier {
    let title: String
    let tracker: ScrollTracker

    func body(content: Content) -> some View {
        content.collapsingTitle(title, isShown: tracker.isTitleShown)
    }
}

extension View {
    func collapsingTitle(_ title: String, isShown: Bool) -> some View {
        modifier(CollapsingTitle(title: title, isShown: isShown))
    }

    /// The Mac toolbar's grey band and line, only while something passes under them: at a page's top they cut its colours.
    func toolbarBand(_ isShown: Bool) -> some View {
        #if os(macOS)
        toolbarBackgroundVisibility(isShown ? .automatic : .hidden, for: .windowToolbar)
        #else
        self
        #endif
    }

    /// The title of a plain page of shelves or rows. The iPhone's is in the bar alone; the Mac's page opens with a
    /// heading, and the title moves into the toolbar when that has scrolled away (`collapsingTitle`).
    func headingTitle(_ title: String, isShown: Bool) -> some View {
        #if os(macOS)
        collapsingTitle(title, isShown: isShown)
        #else
        navigationTitle(title)
            .inlineTitle()
        #endif
    }

    /// Calls `action` with whether the scroll view has moved past `threshold` points.
    func onScrolledPast(_ threshold: CGFloat, _ action: @escaping (Bool) -> Void) -> some View {
        onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top > threshold
        } action: { _, isPast in
            action(isPast)
        }
    }

    /// Calls `action` with how far the content has scrolled (negative while pulled down).
    func onScrollOffset(_ action: @escaping (CGFloat) -> Void) -> some View {
        onScrollGeometryChange(for: CGFloat.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top
        } action: { _, offset in
            action(offset)
        }
    }
}

/// The row at the end of a list that loads more when it comes near the screen: a spinner while the next part is on
/// its way, Retry when asking for it failed.
struct LoadMoreRow: View {
    let more: MoreState
    let load: () -> Void

    init(more: MoreState, load: @escaping () -> Void) {
        self.more = more
        self.load = load
    }

    /// For lists that track their next part with a flag.
    init(token: String?, isLoading: Bool, load: @escaping () -> Void) {
        more = token.map { isLoading ? .loading($0) : .ready($0) } ?? .end
        self.load = load
    }

    var body: some View {
        HStack {
            switch more {
            case .loading:
                ProgressView().tint(BoomColor.textSecondary)
            case .failed:
                Button("Retry", action: load)
                    .buttonStyle(OutlinePillButtonStyle())
                    .accessibilityHint("Loads more")
            case .ready, .end:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, minHeight: 48)
        // On appearing, and for each new token while on screen. A failed part is asked again when the row comes back.
        .task(id: more.token) { load() }
    }
}
