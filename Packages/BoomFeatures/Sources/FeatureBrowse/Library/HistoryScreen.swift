import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

/// What the listener played, by day.
@MainActor
@Observable
final class HistoryModel {
    private(set) var state: LoadState<[Shelf]> = .loading
    private(set) var continuation: String?
    private(set) var isLoadingMore = false

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var moreTask: Task<Void, Never>?
    @ObservationIgnored private var knownRevision: Int?

    /// Forgets the history when the sign-in changed since the last call.
    func sync(revision: Int) {
        guard revision != knownRevision else { return }
        if knownRevision != nil {
            generation += 1
            cancelLoadingMore()
            state = .loading
            continuation = nil
        }
        knownRevision = revision
    }

    func cancelLoadingMore() {
        moreTask?.cancel()
        moreTask = nil
        isLoadingMore = false
    }

    func loadIfNeeded(api: any MusicAPI) async {
        guard !state.isLoaded else { return }
        await load(api: api, keepContent: false)
    }

    func refresh(api: any MusicAPI) async {
        await load(api: api, keepContent: true)
    }

    private func load(api: any MusicAPI, keepContent: Bool) async {
        generation += 1
        let request = generation
        cancelLoadingMore()
        let hasContent = state.isLoaded
        if !keepContent || !hasContent { state = .loading }
        do {
            let page = try await api.history()
            guard request == generation, !Task.isCancelled else { return }
            state = .loaded(page.shelves.filter { !$0.items.isEmpty })
            continuation = page.continuation
        } catch {
            guard request == generation, !Task.isCancelled else { return }
            if !keepContent || !hasContent { state = .failed(userMessage(for: error)) }
        }
    }

    func loadMore(api: any MusicAPI) {
        guard !isLoadingMore, let token = continuation, case .loaded = state else { return }
        isLoadingMore = true
        let request = generation
        moreTask = Task {
            defer {
                if request == generation {
                    isLoadingMore = false
                    moreTask = nil
                }
            }
            guard let page = try? await api.browseContinuation(token), request == generation, !Task.isCancelled,
                  case .loaded(let days) = state else { return }
            state = .loaded(Self.merged(page.shelves, into: days))
            continuation = page.continuation
        }
    }

    /// More days after the ones shown. A day that continues ("Yesterday" again) joins the day already there.
    private static func merged(_ new: [Shelf], into days: [Shelf]) -> [Shelf] {
        var result = days
        for shelf in new where !shelf.items.isEmpty {
            if let index = result.firstIndex(where: { $0.title == shelf.title }) {
                result[index].items += shelf.items
            } else {
                result.append(shelf)
            }
        }
        return result
    }
}

/// History: the songs played, a titled list per day. A tap plays the song with its radio.
public struct HistoryScreen: View {
    @Environment(AppServices.self) private var services
    @State private var model = HistoryModel()
    @State private var retryCount = 0

    public init() {}

    public var body: some View {
        Group {
            if services.session.isSignedIn {
                signedIn
            } else {
                ScrollView {
                    SignedOutView(
                        title: "Sign in to see your history",
                        message: "The songs you play are kept in your own account, so there is nothing to show yet.")
                        #if os(macOS)
                        .pageTitle("History")
                        #endif
                }
            }
        }
        #if os(iOS)
        .navigationTitle("History")
        .navigationBarTitleDisplayMode(.large)
        #endif
        .background(BoomColor.background.ignoresSafeArea())
        .task(id: [services.session.revision, retryCount]) {
            model.sync(revision: services.session.revision)
            guard services.session.isSignedIn else { return }
            await model.loadIfNeeded(api: services.api)
        }
        .onDisappear { model.cancelLoadingMore() }
    }

    #if os(macOS)
    private var signedIn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                content
            }
            .pageTitle("History")
            .padding(.bottom, 24)
        }
        .refreshable { await model.refresh(api: services.api) }
    }
    #else
    private var signedIn: some View {
        List { content }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 1)
            .refreshable { await model.refresh(api: services.api) }
    }
    #endif

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .loading:
            LoadingView(.list).padding(.top, 16).plainListRow()
        case .failed(let message):
            ErrorView(message) { retryCount += 1 }.plainListRow()
        case .loaded(let days):
            if days.isEmpty {
                MessageView(
                    "Nothing played yet", message: "Songs you play show up here, newest first.",
                    systemImage: "clock.arrow.circlepath")
                    .plainListRow()
            }
            #if os(macOS)
            // One table for all days, so one selection.
            let songs = days.map { $0.items.compactMap(\.song) }
            let all = songs.flatMap(\.self)
            TrackTable(
                all, groups: zip(days, songs).map { TrackGroup(title: $0.title, count: $1.count) }, source: nil,
                play: { services.player.play(all[$0]) })
            #else
            ForEach(days) { day in
                Section {
                    // The same song may be played twice in a day, so rows are keyed by position.
                    ForEach(Array(day.items.enumerated()), id: \.offset) { _, item in
                        ItemRow(item, showsKind: false).plainListRow()
                    }
                } header: {
                    Text(day.title)
                        .font(BoomFont.shelfTitle)
                        .foregroundStyle(BoomColor.textPrimary)
                        .textCase(nil)
                        .listRowInsets(EdgeInsets(
                            top: 8, leading: BoomMetrics.margin, bottom: 8, trailing: BoomMetrics.margin))
                }
            }
            #endif
            if model.continuation != nil {
                let loadMore = LoadMoreRow(token: model.continuation, isLoading: model.isLoadingMore) {
                    model.loadMore(api: services.api)
                }
                #if os(macOS)
                LazyVStack { loadMore }
                #else
                loadMore.plainListRow()
                #endif
            }
        }
    }
}
