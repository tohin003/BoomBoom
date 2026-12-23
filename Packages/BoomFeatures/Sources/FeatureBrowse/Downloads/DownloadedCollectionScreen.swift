import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

/// One downloaded album or playlist, from the phone alone: its songs in its own order, Play and Shuffle, swipe to
/// remove a song, and removing the whole of it. Opens with no connection.
struct DownloadedCollectionScreen: View {
    let id: String

    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss
    @State private var isAskingRemove = false
    @State private var isTitleShown = false

    private var store: DownloadStore { services.downloads }
    private var collection: DownloadCollection? { store.collections.first { $0.id == id } }

    var body: some View {
        // The top list is not a real playlist: it has its own screen, and nothing here may ask a server for it. The one of
        // another account is shown here, from what is on the device.
        if id == services.listening.collectionID {
            TopSongsScreen()
        } else {
            page
        }
    }

    private var page: some View {
        Group {
            if let collection {
                list(collection)
                    .toolbar {
                        ToolbarItem(placement: .barTrailing) { removeButton(collection) }
                    }
            } else {
                MessageView("Removed", message: "This album or playlist is no longer downloaded.",
                            systemImage: "arrow.down.circle")
                    .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .background(BoomColor.background.ignoresSafeArea())
        .collapsingTitle(collection?.title ?? "", isShown: isTitleShown)
    }

    private func list(_ collection: DownloadCollection) -> some View {
        let songs = store.songs(of: id)
        let source = Self.source(for: collection)
        #if os(macOS)
        return ScrollView {
            VStack(spacing: 0) {
                header(collection, songs: songs, source: source)
                TrackTable(
                    songs.map(\.song), lead: collection.kind == .album ? .number : .cover,
                    detail: DownloadsMath.sizes(of: songs), source: source, play: { play(songs[$0], in: songs, source) })
            }
            .padding(.bottom, 24)
        }
        .onScrolledPast(230) { isTitleShown = $0 }
        #else
        return List {
            header(collection, songs: songs, source: source)
                .plainListRow()
            ForEach(songs) { item in
                KeptSongRow(
                    song: item.song, fact: DownloadsMath.detail(of: item, waitingForWiFi: store.isWaitingForWiFi),
                    state: item.state, mode: .normal(onTap: { play(item, in: songs, source) }), name: "downloads")
                    .songListRow()
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button("Remove", systemImage: "trash", role: .destructive) {
                            services.listening.removeDownloads([item.id])
                        }
                        // The app tints its controls white, as white as the label.
                        .tint(BoomColor.destructive)
                    }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 1)
        .onScrolledPast(300) { isTitleShown = $0 }
        #endif
    }

    private func play(_ item: DownloadItem, in songs: [DownloadItem], _ source: QueueSource) {
        services.playDownloaded(item, in: songs, source: source)
    }

    private func header(_ collection: DownloadCollection, songs: [DownloadItem], source: QueueSource) -> some View {
        let playable = songs.filter(\.isDownloaded).map(\.song)
        #if os(macOS)
        return CollectionHeader(artwork: collection.artwork, title: collection.title) {
            Text([collection.kind == .album ? "Album" : "Playlist", collection.subtitle ?? ""]
                .filter { !$0.isEmpty }.joined(separator: " · "))
            Text(summary(songs)).monospacedDigit()
        } actions: {
            ListPlayButtons(name: "collection") { shuffled in
                services.player.play(
                    songs: playable, startAt: shuffled ? playable.indices.randomElement() ?? 0 : 0, source: source,
                    shuffled: shuffled)
            }
            .disabled(playable.isEmpty)
        }
        #else
        return VStack(spacing: 8) {
            ArtworkView(collection.artwork, width: 180, cornerRadius: BoomMetrics.cardRadius)
                .padding(.bottom, 8)
            Text(collection.title)
                .font(.system(.title2, weight: .bold))
                .foregroundStyle(BoomColor.textPrimary)
                .lineLimit(3)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 4) {
                Text([collection.kind == .album ? "Album" : "Playlist", collection.subtitle ?? ""]
                    .filter { !$0.isEmpty }.joined(separator: " · "))
                Text(summary(songs)).monospacedDigit()
            }
            .font(BoomFont.itemSubtitle)
            .foregroundStyle(BoomColor.textSecondary)
            ListPlayButtons(name: "collection") { shuffled in
                services.player.play(
                    songs: playable, startAt: shuffled ? playable.indices.randomElement() ?? 0 : 0, source: source,
                    shuffled: shuffled)
            }
            .disabled(playable.isEmpty)
                .padding(.top, 6)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, BoomMetrics.margin)
        .padding(.top, 8)
        .padding(.bottom, 12)
        #endif
    }

    private func summary(_ songs: [DownloadItem]) -> String {
        let done = songs.filter(\.isDownloaded).count
        let size = DownloadSize.text(store.bytes(of: id))
        guard done < songs.count else { return "\(DownloadsMath.songs(songs.count)) · \(size)" }
        return "\(done) of \(songs.count) downloaded · \(size)"
    }

    private func removeButton(_ collection: DownloadCollection) -> some View {
        Button(DeviceText.title("Remove download"), systemImage: "trash") { isAskingRemove = true }
            .help(DeviceText.title("Remove download"))
            .accessibilityIdentifier("downloads.removeCollection")
            .confirmationDialog(
                "Remove “\(collection.title)” from downloads?", isPresented: $isAskingRemove, titleVisibility: .visible
            ) {
                Button(DeviceText.title("Remove download"), role: .destructive) {
                    services.removeDownloadedCollection(collection.id)
                    dismiss()
                }
            } message: {
                Text("Songs you also downloaded on their own, or that another download holds, stay.")
            }
    }

    static func source(for collection: DownloadCollection) -> QueueSource {
        switch collection.kind {
        case .album:
            QueueSource(
                kind: .album, label: "Album", title: collection.title,
                endpoint: BrowseEndpoint(browseId: collection.id, pageType: .album))
        case .playlist:
            QueueSource(
                kind: .playlist, label: "Playlist", title: collection.title,
                endpoint: ListeningStore.isTop(collection.id)
                    ? nil : BrowseEndpoint(browseId: collection.id, pageType: .playlist))
        }
    }
}

extension AppServices {
    /// Plays a kept list from one of its songs: the songs that are here, so it plays without a connection. A song still
    /// on its way plays like any other, over the network.
    func playDownloaded(_ item: DownloadItem, in items: [DownloadItem], source: QueueSource) {
        let playable = items.filter(\.isDownloaded).map(\.song)
        if let index = playable.firstIndex(where: { $0.videoId == item.id }) {
            player.play(songs: playable, startAt: index, source: source)
        } else {
            player.play(item.song)
        }
    }
}
