import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

#if os(iOS)
/// The Search tab: the system's search field over recent searches and the moods and genres, suggestions while typing,
/// and results with filters.
struct SearchScreen: View {
    /// What the app was launched onto: words to begin with, or nothing.
    private let start: BrowseStart

    @Environment(AppServices.self) private var services
    @State private var model: SearchModel
    @State private var moods = MoodsModel()
    @State private var didStart = false
    @FocusState private var isFieldFocused: Bool

    init(start: BrowseStart, api: any MusicAPI) {
        self.start = start
        _model = State(initialValue: SearchModel(api: api))
    }

    var body: some View {
        Group {
            switch model.mode {
            case .suggestions:
                if model.text.trimmingCharacters(in: .whitespaces).isEmpty {
                    SearchLanding(model: model, moods: moods)
                } else {
                    SuggestionsList(model: model)
                }
            case .results:
                ResultsView(model: model)
            }
        }
        .background(BoomColor.background.ignoresSafeArea())
        .tabRootBar("Search")
        .searchable(text: $model.text, prompt: "Songs, albums, artists")
        .searchFocused($isFieldFocused)
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .onSubmit(of: .search) { model.submit() }
        .onChange(of: model.text) { model.textChanged() }
        // Results are for reading: however the search was started (the keyboard's key, a suggestion, a recent
        // search), the keyboard goes away and stops covering half of them. Tapping the field brings it back.
        .onChange(of: model.isShowingResults) { _, isShowingResults in
            if isShowingResults { isFieldFocused = false }
        }
        .onAppear {
            moods.loadIfNeeded(api: services.api)
            guard !didStart else { return }
            didStart = true
            guard case .search(let query?, let submitted) = start else { return }
            model.text = query
            if submitted { model.submit() } else { isFieldFocused = true }
        }
    }
}

/// Search before typing: the recent searches, then the moods and genres.
private struct SearchLanding: View {
    let model: SearchModel
    let moods: MoodsModel

    @Environment(AppServices.self) private var services
    @Environment(\.tabReselect) private var reselect
    @State private var position = ScrollPosition()
    @State private var showsAllRecents = false

    /// More than this many earlier searches would push the tiles off the screen; the rest open on "Show all".
    private static let recentLimit = 5

    var body: some View {
        let all = model.recents.all
        let recents = showsAllRecents ? all : Array(all.prefix(Self.recentLimit))
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if !recents.isEmpty {
                    RecentsHeader(model: model)
                        .padding(.horizontal, BoomMetrics.margin)
                    ForEach(recents, id: \.self) { query in
                        RecentRow(query: query, model: model)
                            .padding(.leading, BoomMetrics.margin)
                            .padding(.trailing, 4)
                            .hairline(from: BoomMetrics.margin + SearchLine.textStart, isShown: query != recents.last)
                    }
                    if recents.count < all.count {
                        Button("Show all \(all.count)") { withAnimation { showsAllRecents = true } }
                            .font(BoomFont.button)
                            .foregroundStyle(BoomColor.textSecondary)
                            .frame(minHeight: BoomMetrics.minimumTarget)
                            .padding(.leading, BoomMetrics.margin + SearchLine.textStart)
                    }
                }
                switch moods.state {
                case .loading:
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 60)
                case .failed(let message):
                    PageErrorView(message) { moods.retry(api: services.api) }
                case .loaded(let groups):
                    MoodGroups(groups: groups)
                }
            }
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.immediately)
        .scrollPosition($position)
        .onChange(of: reselect) { withAnimation { position.scrollTo(edge: .top) } }
    }
}
#else
/// Earlier searches, newest first, each removable.
struct RecentsList: View {
    let model: SearchModel

    var body: some View {
        let recents = model.recents.all
        if recents.isEmpty {
            ScrollView {
                MessageView("Find your music", message: "Search for songs, albums, artists and playlists.",
                            systemImage: "magnifyingglass")
            }
            .scrollDismissesKeyboard(.immediately)
        } else {
            List {
                Section {
                    ForEach(recents, id: \.self) { query in
                        RecentRow(query: query, model: model)
                        .hoverHighlight(inset: -8)
                        .listRowInsets(EdgeInsets(top: 0, leading: BoomMetrics.margin, bottom: 0, trailing: 4))
                        .listRowBackground(BoomColor.background)
                        .listRowSeparator(.hidden)
                    }
                } header: {
                    RecentsHeader(model: model)
                    .textCase(nil)
                    .padding(.horizontal, BoomMetrics.margin)
                    .listRowInsets(EdgeInsets())
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.immediately)
        }
    }
}
#endif

/// The measures of the lines of words (earlier searches, suggestions): a glyph, then the words.
private enum SearchLine {
    static let glyph: CGFloat = 24
    static let gap: CGFloat = 14
    static var textStart: CGFloat { glyph + gap }
}

/// One earlier search: a tap searches again, the cross forgets it.
private struct RecentRow: View {
    let query: String
    let model: SearchModel

    var body: some View {
        HStack(spacing: 14) {
            Button {
                model.submit(query)
            } label: {
                HStack(spacing: SearchLine.gap) {
                    Image(systemName: "clock")
                        .font(.system(size: 17))
                        .foregroundStyle(BoomColor.textSecondary)
                        .frame(width: SearchLine.glyph)
                    Text(query)
                        .font(BoomFont.itemTitle)
                        .foregroundStyle(BoomColor.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button {
                withAnimation { model.recents.remove(query) }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(BoomColor.textSecondary)
                    .frame(width: BoomMetrics.minimumTarget, height: BoomMetrics.minimumTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(query) from recent searches")
        }
    }
}

private struct RecentsHeader: View {
    let model: SearchModel

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(DeviceText.title("Recent searches"))
                .font(BoomFont.shelfTitle)
                .foregroundStyle(BoomColor.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Button("Clear") { withAnimation { model.recents.clear() } }
                .font(BoomFont.button)
                .foregroundStyle(BoomColor.textSecondary)
                .frame(minHeight: BoomMetrics.minimumTarget)
        }
    }
}

/// The lines under the field while typing.
struct SuggestionsList: View {
    let model: SearchModel

    var body: some View {
        let shown = model.suggestions.visible(for: model.text)
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(shown) { suggestion in
                    switch suggestion {
                    case .query(let query):
                        QuerySuggestionRow(query: query) {
                            model.submit(query.text)
                        } fill: {
                            model.fill(query.text)
                        }
                        .hairline(from: BoomMetrics.margin + SearchLine.textStart, isShown: suggestion.id != shown.last?.id)
                    case .item(let item):
                        ItemRow(item)
                            .rowHairline(isShown: suggestion.id != shown.last?.id, isVideo: item.isVideo)
                    }
                }
            }
            .padding(.vertical, 4)
        }
        .scrollDismissesKeyboard(.immediately)
        .overlay(alignment: .top) {
            if model.suggestions.isLoading, shown.isEmpty {
                ProgressView()
                    .tint(BoomColor.textSecondary)
                    .padding(.top, 24)
            }
        }
    }
}

private struct QuerySuggestionRow: View {
    let query: SuggestedQuery
    let submit: () -> Void
    let fill: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: submit) {
                HStack(spacing: SearchLine.gap) {
                    Image(systemName: query.isFromHistory ? "clock" : "magnifyingglass")
                        .font(.system(size: 17))
                        .foregroundStyle(BoomColor.textSecondary)
                        .frame(width: SearchLine.glyph)
                    Text(styled)
                        .foregroundStyle(BoomColor.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.leading, BoomMetrics.margin)
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(RowButtonStyle())
            .accessibilityLabel(query.text)
            .accessibilityHint("Searches")
            Button(action: fill) {
                Image(systemName: "arrow.up.left")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(BoomColor.textSecondary)
                    .frame(width: 48, height: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressButtonStyle())
            .padding(.trailing, 4)
            .accessibilityLabel("Use \(query.text)")
        }
        .hoverHighlight(inset: BoomMetrics.margin - 8)
    }

    /// The typed part plain, the completion bold.
    private var styled: AttributedString {
        var result = AttributedString()
        for run in query.runs {
            var part = AttributedString(run.text)
            part.font = .system(.body, weight: run.isBold ? .bold : .regular)
            result += part
        }
        return result
    }
}

/// Results: the filter pills, "Showing results for …", then the shelves or the filtered list.
struct ResultsView: View {
    let model: SearchModel

    private static let filters: [SearchFilter] = [
        .songs, .videos, .albums, .artists, .communityPlaylists, .featuredPlaylists, .podcasts, .episodes, .profiles,
    ]

    var body: some View {
        let results = model.results
        ScrollViewReader { proxy in
            ScrollView {
                PageStack(alignment: .leading) {
                    #if os(macOS)
                    kinds { proxy.scrollTo(Self.top, anchor: .top) }
                        .id(Self.top)
                    #else
                    Color.clear.frame(height: 0).id(Self.top)
                    #endif
                    switch results.phase {
                    case .idle, .loading:
                        LoadingView(results.filter == nil ? .shelves : .list).padding(.top, 12)
                    case .failed(let message):
                        PageErrorView(message) { results.retry() }
                    case .loaded(let page):
                        if let corrected = page.correctedQuery {
                            CorrectionLine(corrected: corrected)
                        }
                        shelves(page)
                    case .list(let page, _):
                        if let corrected = page.correctedQuery {
                            CorrectionLine(corrected: corrected)
                        }
                        #if os(macOS)
                        // A list that grows as it is scrolled: its rows are made as they come.
                        LazyVStack(alignment: .leading, spacing: 0) { filtered }
                        #else
                        filtered
                        #endif
                    }
                }
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.immediately)
            #if os(iOS)
            // The kinds stay in reach while the results scroll under them.
            .safeAreaBar(edge: .top) { kinds { proxy.scrollTo(Self.top, anchor: .top) } }
            #endif
        }
    }

    private static let top = "results-top"

    private func kinds(_ scrollToTop: @escaping () -> Void) -> some View {
        ChipBar(Self.filters, selection: model.results.filter, title: \.title) { filter in
            model.select(filter)
            scrollToTop()
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func shelves(_ page: SearchResults) -> some View {
        let shelves = page.shelves.filter { !$0.items.isEmpty || $0.text?.isEmpty == false }
        if shelves.isEmpty {
            nothingFound
        }
        ForEach(shelves) { shelf in
            Group {
                if shelf.layout == .topResult, let top = shelf.items.first {
                    VStack(alignment: .leading, spacing: 14) {
                        ShelfHeader(shelf, action: nil)
                        TopResultRow(item: top)
                        VStack(spacing: 0) {
                            ForEach(shelf.items.dropFirst()) { item in
                                ItemRow(item)
                                    .rowHairline(isShown: item.id != shelf.items.last?.id, isVideo: item.isVideo)
                            }
                        }
                    }
                } else {
                    ShelfView(shelf) { filter in model.select(filter) }
                }
            }
            .padding(.top, shelf.id == shelves.first?.id ? 12 : BoomMetrics.shelfSpacing)
        }
    }

    private var nothingFound: some View {
        ContentUnavailableView.search(text: model.results.query)
            .padding(.top, 60)
    }

    @ViewBuilder
    private var filtered: some View {
        let results = model.results
        if results.items.isEmpty {
            nothingFound
        }
        ForEach(results.items) { item in
            // "Album" may also be "Single" or "EP"; the other filters give one kind.
            ItemRow(item, showsKind: results.filter == .albums)
                .rowHairline(isShown: item.id != results.items.last?.id, isVideo: item.isVideo)
        }
        if results.more != .end {
            LoadMoreRow(more: results.more) {
                results.loadMore()
            }
        }
    }
}

/// "Showing results for …" when the words were corrected.
private struct CorrectionLine: View {
    let corrected: String

    var body: some View {
        Text("Showing results for \(Text(corrected).bold().italic())")
            .font(BoomFont.itemSubtitle)
            .foregroundStyle(BoomColor.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, BoomMetrics.margin)
            .padding(.top, 10)
    }
}
