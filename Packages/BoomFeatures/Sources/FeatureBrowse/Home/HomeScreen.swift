import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

/// Home: the brand bar, the mood chips, then the shelves.
struct HomeScreen: View {
    @Environment(AppServices.self) private var services
    @Environment(\.tabReselect) private var reselect
    @State private var model: HomeModel

    /// - Parameter model: Given by a caller that keeps Home's model itself (the Mac window); otherwise Home makes one.
    init(model: HomeModel? = nil) {
        _model = State(initialValue: model ?? HomeModel())
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                #if os(macOS)
                // Every shelf is made as its part of the feed arrives, not as it scrolls into view: one made in the
                // middle of a scroll held up that frame by 40 to 60 ms. Only the row asking for the next part waits
                // until it comes near.
                VStack(alignment: .leading, spacing: 0) {
                    page(proxy)
                    LazyVStack { moreRow }
                }
                .padding(.bottom, 24)
                .restsPointerWhileScrolling()
                #else
                LazyVStack(alignment: .leading, spacing: 0) {
                    page(proxy)
                    moreRow
                }
                .padding(.bottom, 24)
                #endif
            }
            .refreshable { await model.refresh(api: services.api) }
            .onChange(of: reselect) {
                withAnimation { proxy.scrollTo("top", anchor: .top) }
            }
        }
        #if os(iOS)
        .safeAreaInset(edge: .top, spacing: 0) {
            TopBar().background(BoomColor.background)
        }
        #endif
        .background(BoomColor.background.ignoresSafeArea())
        .hidesNavigationBar()
        .task(id: services.session.revision) {
            model.sync(revision: services.session.revision, api: services.api)
        }
    }

    @ViewBuilder
    private func page(_ proxy: ScrollViewProxy) -> some View {
        Color.clear.frame(height: 0).id("top")
        if !model.chips.isEmpty {
            ChipBar(model.chips, selection: model.selectedChip.flatMap { selected in
                model.chips.first { $0.title == selected.title }
            }, title: \.title) { chip in
                model.select(chip, api: services.api)
                withAnimation { proxy.scrollTo("top", anchor: .top) }
            }
            .padding(.vertical, 4)
        }
        #if os(macOS)
        // The Mac opens on Top picks, then Recently played, which keeps its place before the first play.
        TopPicksSection(feed: model.state) { model.loadMore(api: services.api) }
            .padding(.top, 16)
        RecentlyPlayedSection(shelf: recentlyPlayed)
            .padding(.top, BoomMetrics.shelfSpacing)
        #else
        // From the phone's own counts: there while the feed loads or fails, and above its shelves. A tap
        // plays that song with the service's recommendations, as a song tapped anywhere else does.
        if let recent = recentlyPlayed {
            ShelfView(recent)
                .padding(.top, 16)
        }
        #endif
        content
    }

    private var recentlyPlayed: Shelf? {
        ListeningShelves.recentlyPlayed(services.listening.listens)
    }

    @ViewBuilder
    private var content: some View {
        #if os(macOS)
        let hasRecent = true
        #else
        let hasRecent = recentlyPlayed != nil
        #endif
        switch model.state {
        case .loading:
            LoadingView(.shelves).padding(.top, hasRecent ? BoomMetrics.shelfSpacing : 16)
        case .failed(let message):
            PageErrorView(message) { model.retry(api: services.api) }
        case .loaded(let feed):
            let shelves = feed.content
            ForEach(shelves) { shelf in
                ShelfView(shelf)
                    .padding(.top, BoomMetrics.shelfSpacing - (shelf.id == shelves.first?.id && !hasRecent ? 12 : 0))
            }
        }
    }

    /// Asks for the feed's next part as it comes near.
    @ViewBuilder
    private var moreRow: some View {
        if case .loaded(let feed) = model.state, feed.more != .end {
            LoadMoreRow(more: feed.more) {
                model.loadMore(api: services.api)
            }
        }
    }
}
