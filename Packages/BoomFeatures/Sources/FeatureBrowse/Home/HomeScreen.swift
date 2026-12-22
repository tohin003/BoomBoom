import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

/// Home: the mood chips, Top picks, Recently played, then the feed's shelves.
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
                .pageTitle("Home")
                .id("top")
                #else
                VStack(alignment: .leading, spacing: 0) {
                    page(proxy)
                    LazyVStack {
                        if model.hasShelvesToMake {
                            // The finger was faster: it has come to the end of what is made.
                            Color.clear.frame(height: 300)
                                .onAppear { model.makeNextShelf() }
                                .id(model.made)
                        } else {
                            moreRow
                        }
                    }
                }
                .padding(.bottom, 24)
                #endif
            }
            .refreshable { await model.refresh(api: services.api) }
            .onChange(of: reselect) {
                withAnimation { proxy.scrollTo("top", anchor: .top) }
            }
        }
        .background(BoomColor.background.ignoresSafeArea())
        .tabRootBar("Home")
        #if os(iOS)
        .task(id: model.hasShelvesToMake) {
            while model.hasShelvesToMake {
                await idleMoment()
                guard !Task.isCancelled else { return }
                model.makeNextShelf()
            }
        }
        #endif
        .task(id: services.session.revision) {
            model.sync(revision: services.session.revision, api: services.api)
        }
    }

    @ViewBuilder
    private func page(_ proxy: ScrollViewProxy) -> some View {
        #if os(iOS)
        Color.clear.frame(height: 0).id("top")
        #endif
        if !model.chips.isEmpty {
            ChipBar(model.chips, selection: model.selectedChip.flatMap { selected in
                model.chips.first { $0.title == selected.title }
            }, title: \.title) { chip in
                model.select(chip, api: services.api)
                withAnimation { proxy.scrollTo("top", anchor: .top) }
            }
            .padding(.vertical, 4)
        } else if model.state == .loading {
            ChipBarPlaceholder()
                .padding(.vertical, 4)
        }
        TopPicksSection(feed: model.state) { model.loadMore(api: services.api) }
            .padding(.top, BoomMetrics.shelfSpacing / 2)
        // From the device's own counts: there while the feed loads or fails, and above its shelves. A tap plays that
        // song with the service's recommendations, as a song tapped anywhere else does.
        if let recent = recentlyPlayed {
            ShelfView(recent)
                .padding(.top, BoomMetrics.shelfSpacing)
        }
        content
    }

    private var recentlyPlayed: Shelf? {
        ListeningShelves.recentlyPlayed(services.listening.listens)
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .loading:
            LoadingView(.shelves).padding(.top, BoomMetrics.shelfSpacing)
        case .failed(let message):
            PageErrorView(message) { model.retry(api: services.api) }
        case .loaded(let feed):
            #if os(macOS)
            ForEach(feed.content) { shelf in
                ShelfView(shelf)
                    .padding(.top, BoomMetrics.shelfSpacing)
            }
            #else
            ForEach(feed.content.prefix(model.made)) { shelf in
                ShelfView(shelf)
                    .loadsArtworkWhenNear()
                    .padding(.top, BoomMetrics.shelfSpacing)
            }
            #endif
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
