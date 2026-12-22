#if os(iOS)
import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

/// The Library tab: a list of what the listener has, each line opening its page, then what was added last and what
/// is played most. Downloads, the top songs and the history are there signed out too.
struct LibraryHome: View {
    @Environment(AppServices.self) private var services
    @Environment(\.tabReselect) private var reselect
    @State private var position = ScrollPosition()
    @State private var retryCount = 0

    private let model = LibraryModel.shared

    /// What starts a (re)load: the sign-in, and the Retry button.
    private struct LoadKey: Hashable {
        var revision: Int
        var isSignedIn: Bool
        var retry: Int
    }

    var body: some View {
        let isSignedIn = services.session.isSignedIn
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                places(isSignedIn: isSignedIn)
                if isSignedIn {
                    recentlyAdded
                } else {
                    SignInCard()
                        .padding(.horizontal, BoomMetrics.margin)
                        .padding(.top, 24)
                }
                if let shelf = ListeningShelves.mostListened(services.listening.top) {
                    ShelfView(shelf, songMode: .tracklist(ListeningShelves.mostListenedSource))
                        .padding(.top, BoomMetrics.shelfSpacing)
                }
            }
            .padding(.bottom, 24)
        }
        .scrollPosition($position)
        .onChange(of: reselect) { withAnimation { position.scrollTo(edge: .top) } }
        .refreshable {
            guard services.session.isSignedIn else { return }
            async let playlists: Void = model.refresh(.playlists, api: services.api)
            async let albums: Void = model.refresh(.albums, api: services.api)
            _ = await (playlists, albums)
        }
        .background(BoomColor.background.ignoresSafeArea())
        .tabRootBar("Library")
        .task(id: LoadKey(revision: services.session.revision, isSignedIn: isSignedIn, retry: retryCount)) {
            model.sync(revision: services.session.revision)
            guard isSignedIn else { return }
            async let playlists: Void = model.loadIfNeeded(.playlists, api: services.api)
            async let albums: Void = model.loadIfNeeded(.albums, api: services.api)
            _ = await (playlists, albums)
        }
    }

    @ViewBuilder
    private func places(isSignedIn: Bool) -> some View {
        if isSignedIn {
            ForEach([LibrarySection.playlists, .artists, .albums, .songs, .subscriptions], id: \.self) { section in
                PlaceRow(title: section.title, systemImage: section.symbol, route: .library(section))
                    .accessibilityIdentifier("library.\(section.rawValue)")
            }
        }
        PlaceRow(title: "Downloads", systemImage: "arrow.down.circle", route: .downloads)
            .accessibilityIdentifier("library.downloads")
        PlaceRow(title: ListeningShelves.topTitle, systemImage: "chart.bar", route: .topSongs)
            .accessibilityIdentifier("library.top100")
        PlaceRow(title: "History", systemImage: "clock", route: .history, isLast: true)
            .accessibilityIdentifier("library.history")
    }

    @ViewBuilder
    private var recentlyAdded: some View {
        switch model.recentlyAdded(hiding: services.listening.sharedPlaylists) {
        case .loading:
            VStack(alignment: .leading, spacing: 14) {
                ShelfHeader(title: "Recently added")
                HStack(spacing: 12) {
                    ForEach(0..<2, id: \.self) { _ in
                        SkeletonBox(height: BoomMetrics.cardCover, radius: BoomMetrics.cardRadius)
                    }
                }
                .padding(.horizontal, BoomMetrics.margin)
                .shimmering()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Loading")
            }
            .padding(.top, BoomMetrics.shelfSpacing)
        case .failed(let message):
            ErrorView(message) { retryCount += 1 }
        case .loaded(let content) where !content.items.isEmpty:
            ShelfView(Shelf(id: "library.recent", title: "Recently added", layout: .grid, items: content.items))
                .padding(.top, BoomMetrics.shelfSpacing)
        case .loaded:
            EmptyView()
        }
    }
}

/// One line of the Library's list: a yellow glyph, the name, a chevron, and a hairline that starts at the name.
private struct PlaceRow: View {
    let title: String
    let systemImage: String
    let route: BrowseRoute
    var isLast = false

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .title3) private var scaledGlyphWidth: CGFloat = 30
    /// Grows with the text, so the names stay in line and clear of the glyphs, but not beyond what the longest name
    /// leaves at the largest text sizes.
    private var glyphWidth: CGFloat { min(scaledGlyphWidth, 44) }
    private let gap: CGFloat = 14

    var body: some View {
        NavigationLink(value: route) {
            HStack(spacing: gap) {
                Image(systemName: systemImage)
                    .foregroundStyle(BoomColor.accent)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .frame(width: glyphWidth)
                    .accessibilityHidden(true)
                Text(title)
                    .foregroundStyle(BoomColor.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 0)
                if !typeSize.isAccessibilitySize {
                    Image(systemName: "chevron.right")
                        .font(.system(.footnote, weight: .semibold))
                        .foregroundStyle(BoomColor.textTertiary)
                        .accessibilityHidden(true)
                }
            }
            .font(.system(.title3))
            .padding(.vertical, 8)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .padding(.horizontal, BoomMetrics.margin)
        .hairline(from: BoomMetrics.margin + glyphWidth + gap, isShown: !isLast)
    }
}

/// The quiet offer to sign in, under what the Library has without an account.
private struct SignInCard: View {
    @Environment(\.boomNavigator) private var navigator

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Your music, all in one place")
                .font(.system(.headline))
                .foregroundStyle(BoomColor.textPrimary)
            Text("Sign in to see your playlists, liked songs, albums and artists here.")
                .font(BoomFont.itemSubtitle)
                .foregroundStyle(BoomColor.textSecondary)
            Button("Sign in") { navigator.signIn() }
                .buttonStyle(FilledPillButtonStyle())
                .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(BoomColor.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
#endif
