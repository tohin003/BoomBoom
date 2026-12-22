#if os(iOS)
import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

// The iPhone's album and playlist: a native list of songs under a centred cover, with the shelves after them.

/// An album's or playlist's page from the slide that brings it to its songs. `card` is what the tapped card said of it.
struct ArrivingCollection<Value, Content: View>: View {
    let state: LoadState<Value>
    let card: Value?
    let retry: () -> Void
    @ViewBuilder let content: (Value, CollectionArrival.Part) -> Content

    @State private var arrival = CollectionArrival.arriving

    var body: some View {
        let part = arrival.part(of: state, hasCard: card != nil)
        Group {
            if part != .none, let value = part == .whole ? state.value : card {
                content(value, part)
            } else {
                LoadStateView(state: arrival == .settled ? state : .loading, style: .collection, retry: retry) { _ in }
            }
        }
        .animation(.easeOut(duration: 0.15), value: part)
        .background(ArrivalReader { arrival = .settled })
    }
}

/// Says when the page it is in has come to rest, or at once when nothing slides.
private struct ArrivalReader: UIViewControllerRepresentable {
    let onRest: () -> Void

    func makeUIViewController(context: Context) -> Reader {
        let reader = Reader()
        reader.onRest = onRest
        return reader
    }

    func updateUIViewController(_ reader: Reader, context: Context) {}

    final class Reader: UIViewController {
        var onRest: (() -> Void)?

        override func viewIsAppearing(_ animated: Bool) {
            super.viewIsAppearing(animated)
            restAfterSlide()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            restAfterSlide()
        }

        /// The navigation controller is asked: SwiftUI tells the controllers inside a page `animated: false` in a slide too.
        private func restAfterSlide() {
            guard let slide = navigationController?.transitionCoordinator else { return rest() }
            slide.animate(alongsideTransition: nil) { [weak self] _ in self?.rest() }
        }

        private func rest() {
            onRest?()
            onRest = nil
        }
    }
}

/// The page of an album or a playlist, its songs given by the screen as `CollectionSongRow`s.
struct CollectionList<Lines: View, Songs: View>: View {
    let artwork: Artwork
    let title: String
    var isExplicit = false
    let description: String?
    let shelves: [Shelf]
    /// How many songs there are, how long they last: after the last one, once it has come.
    let closing: String?
    let download: CollectionDownloadSource
    /// The screen's width: the cover takes its part of it.
    let width: CGFloat
    /// How much of the page shows (`ArrivingCollection`).
    let part: CollectionArrival.Part
    let play: (_ shuffled: Bool) -> Void
    @ViewBuilder let lines: () -> Lines
    @ViewBuilder let songs: () -> Songs

    @State private var tracker = ScrollTracker()
    @State private var isTitleShown = false

    private var cover: CGFloat { width > 0 ? (width * 0.62).rounded() : 240 }

    var body: some View {
        List {
            front.clearListRow()
            if part == .frontAndRows { LoadingView(.list).clearListRow() }
            if part == .whole { whole }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 1)
        .contentMargins(.bottom, 24, for: .scrollContent)
        .onScrollOffset { tracker.offset = $0 }
        .onScrolledPast(cover + 56) { isTitleShown = $0 }
        // Behind the list, not in a stack with it: taller than what the bars leave free, it would push the list up.
        .background(alignment: .top) {
            CollectionBackdrop(artwork: artwork, tracker: tracker, height: cover + 420)
        }
        .collapsingTitle(title, isShown: isTitleShown)
    }

    @ViewBuilder
    private var whole: some View {
        details.clearListRow()
        songs()
        if let closing {
            Text(closing)
                .font(.footnote)
                .foregroundStyle(BoomColor.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, BoomMetrics.margin)
                .padding(.top, 16)
                .clearListRow()
        }
        ForEach(shelves) { shelf in
            ShelfView(shelf).padding(.top, BoomMetrics.shelfSpacing).clearListRow()
        }
    }

    /// The cover and the title: a row of their own, so that they stay where they are when the rest comes.
    private var front: some View {
        VStack(spacing: 0) {
            ArtworkView(artwork, width: cover, cornerRadius: 12)
                .shadow(color: .black.opacity(0.35), radius: 24, y: 12)
                .padding(.bottom, 22)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .font(.system(.title2, weight: .bold))
                    .foregroundStyle(BoomColor.textPrimary)
                    .lineLimit(3)
                    .accessibilityAddTraits(.isHeader)
                if isExplicit { ExplicitBadge() }
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, BoomMetrics.margin)
        .padding(.top, 8)
    }

    private var details: some View {
        VStack(spacing: 0) {
            VStack(spacing: 4, content: lines)
                .font(.footnote)
                .foregroundStyle(BoomColor.textSecondary)
                .padding(.top, 2)
            PlayShuffleButtons(play: play)
                .padding(.top, 18)
            CollectionDownloadStatus(source: download)
            if let description, !description.isEmpty {
                ShortenedText(description, title: title)
                    .padding(.top, 16)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, BoomMetrics.margin)
        .padding(.bottom, 14)
    }
}

/// One song of an album (with its number) or a playlist (with its cover): swiped from the leading edge it joins the
/// queue, from the trailing edge it is saved, downloaded or, in a playlist of the listener's own, removed.
struct CollectionSongRow: View {
    let song: Song
    var number: Int?
    let context: PlayContext
    /// The listener's own playlist, which songs can be removed from.
    var editable: PlaylistModel?

    @Environment(AppServices.self) private var services
    @Environment(\.boomNavigator) private var navigator
    /// Goes up with each swipe that added something: the phone answers with a tap.
    @State private var added = 0

    var body: some View {
        SongRow(song, leading: number.map { .trackNumber($0) } ?? .cover, context: context, showsKind: false)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparatorTint(BoomColor.separator)
            .alignmentGuide(.listRowSeparatorLeading) { [textStart] _ in textStart }
            .alignmentGuide(.listRowSeparatorTrailing) { $0.width - BoomMetrics.margin }
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                if song.isAvailable {
                    Button("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") { enqueue(next: true) }
                        .tint(.indigo)
                    Button("Add to queue", systemImage: "text.line.last.and.arrowtriangle.forward") { enqueue(next: false) }
                        .tint(.orange)
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if let editable, song.setVideoId != nil {
                    Button("Remove from playlist", systemImage: "trash", role: .destructive) {
                        editable.remove(song, api: services.api)
                    }
                    // Said here: the pages' own white tint would win over the system's red.
                    .tint(BoomColor.destructive)
                }
                Button("Save to playlist", systemImage: "text.badge.plus") { navigator.addToPlaylist([song]) }
                    .tint(.gray)
                downloadButton
            }
            .sensoryFeedback(.success, trigger: added)
    }

    @ViewBuilder
    private var downloadButton: some View {
        switch services.downloads.state(of: song.videoId) {
        case nil, .failed:
            if song.isAvailable {
                Button("Download", systemImage: "arrow.down.circle") {
                    services.downloads.download(song)
                    added += 1
                }
                .tint(.blue)
            }
        case .waiting, .downloading, .downloaded:
            Button("Remove download", systemImage: "xmark.circle") {
                services.listening.removeDownloads([song.videoId])
            }
            .tint(.blue)
        }
    }

    private func enqueue(next: Bool) {
        ItemActions(services: services, navigator: navigator).enqueue(.song(song), next: next)
        added += 1
    }

    /// Where the row's words begin, and so the line under it.
    private var textStart: CGFloat {
        let front = number != nil ? 28 : BoomMetrics.rowCover * (song.kind == .video ? 16 / 9 : 1)
        return BoomMetrics.margin + front + BoomMetrics.rowSpacing
    }
}

extension View {
    /// A list row that lets the cover's colours through: a header, a shelf.
    func clearListRow() -> some View {
        listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

/// The first lines of a long text; "more" opens all of it in a sheet.
struct ShortenedText: View {
    let text: String
    /// The sheet's title.
    let title: String
    var lines = 2

    @State private var isOpen = false
    @State private var shownHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    init(_ text: String, title: String, lines: Int = 2) {
        self.text = text
        self.title = title
        self.lines = lines
    }

    private var isCut: Bool { fullHeight > shownHeight + 1 }

    var body: some View {
        Button { isOpen = true } label: {
            HStack(alignment: .lastTextBaseline, spacing: 6) {
                Text(text)
                    .lineLimit(lines)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shownHeight = $0 }
                    .background(alignment: .top) {
                        Text(text)
                            .fixedSize(horizontal: false, vertical: true)
                            .hidden()
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                    }
                    .foregroundStyle(BoomColor.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if isCut {
                    Text("more").fontWeight(.semibold).foregroundStyle(BoomColor.textPrimary)
                }
            }
            .font(BoomFont.itemSubtitle)
            .multilineTextAlignment(.leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressButtonStyle())
        .disabled(!isCut)
        .accessibilityHint(isCut ? "Opens the whole text" : "")
        .sheet(isPresented: $isOpen) {
            NavigationStack {
                ScrollView {
                    Text(text)
                        .font(.body)
                        .foregroundStyle(BoomColor.textPrimary)
                        .multilineTextAlignment(.leading)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(BoomMetrics.margin)
                }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Close", systemImage: "xmark") { isOpen = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }
}
#endif
