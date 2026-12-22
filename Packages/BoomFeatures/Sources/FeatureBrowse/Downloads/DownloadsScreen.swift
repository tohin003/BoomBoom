import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

/// The listener's downloads: the space they take, what is still coming, the songs or the albums and playlists, and
/// the ways to remove them (swipe, select, remove all). Reached from Library and Settings; works signed out and with
/// no connection, since everything on it is on the phone.
struct DownloadsScreen: View {
    @Environment(AppServices.self) private var services
    @AppStorage("downloads.sort") private var sort = DownloadSort.recent
    @State private var view = DownloadsView.songs
    @State private var mode = DownloadsMode.browsing
    @State private var question: DownloadsQuestion?
    @State private var openedCollection: String?

    private var store: DownloadStore { services.downloads }

    /// - Parameters: the view and mode to open in (galleries stage states with them).
    init(view: DownloadsView = .songs, mode: DownloadsMode = .browsing) {
        _view = State(initialValue: view)
        _mode = State(initialValue: mode)
    }

    var body: some View {
        page
        .background(BoomColor.background.ignoresSafeArea())
        #if os(iOS)
        .navigationTitle("Downloads")
        .navigationBarTitleDisplayMode(.large)
        #endif
        .navigationBarBackButtonHidden(mode.isSelecting)
        .toolbar { toolbar }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if mode.isSelecting { selectionBar }
        }
        .navigationDestination(item: $openedCollection) { id in
            DownloadedCollectionScreen(id: id)
                #if os(macOS)
                .reservesShellBars()
                #endif
        }
        .onChange(of: store.items.isEmpty) { _, isEmpty in
            if isEmpty { mode = .browsing }
        }
        .alert("Remove every download?", isPresented: isAsking(.removeAllAgain)) {
            Button(DeviceText.title("Remove all"), role: .destructive) { services.removeAllDownloads() }
            Button(DeviceText.title("Keep them"), role: .cancel) {}
        } message: {
            Text("All \(DownloadsMath.songs(store.items.count)) leave this \(DeviceText.device), freeing "
                + "\(DownloadSize.text(store.totalBytes)). Getting them back means downloading them again.")
        }
    }

    /// Whether the listener is being asked `kind`. Each question is attached to the control that raises it, so it
    /// opens from there (see `SettingsScreen.isAsking(_:)`).
    private func isAsking(_ kind: DownloadsQuestion) -> Binding<Bool> {
        Binding(get: { question == kind }, set: { if !$0, question == kind { question = nil } })
    }

    // MARK: The page

    #if os(macOS)
    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                content
            }
            .pageTitle("Downloads")
            .padding(.bottom, 24)
        }
    }
    #else
    private var page: some View {
        List { content }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 1)
    }
    #endif

    @ViewBuilder
    private var content: some View {
        if store.items.isEmpty {
            MessageView(
                "No downloads yet",
                message: "Choose Download in a song's menu, or on an album or playlist. Downloads stay on this "
                    + "\(DeviceText.device) until you remove them, and play without a connection.",
                systemImage: "arrow.down.circle"
            )
            .plainListRow()
        } else {
            header.plainListRow()
            ChipBar(DownloadsView.allCases, selection: view, title: \.title) { chosen in
                guard chosen != view else { return }
                // A selection belongs to one view: song ids and collection ids do not mix.
                mode = .browsing
                view = chosen
            }
            .padding(.vertical, 8)
            .plainListRow()
            switch view {
            case .songs: songs
            case .collections: collections
            }
            if !mode.isSelecting {
                removeAllButton
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                    .plainListRow()
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 0) {
                Text(DownloadsMath.songs(store.downloaded.count))
                    .accessibilityIdentifier("downloads.count")
                Text(" · ").accessibilityHidden(true)
                Text("\(DownloadSize.text(store.totalBytes)) on this \(DeviceText.device)")
                    .accessibilityIdentifier("downloads.space")
            }
            .font(BoomFont.itemSubtitle.monospacedDigit())
            .foregroundStyle(BoomColor.textSecondary)
            if !store.downloaded.isEmpty && !mode.isSelecting {
                ListPlayButtons(name: "downloads", play: playAll)
            }
            if store.isWaitingForWiFi {
                WiFiWaitingBanner()
            } else if store.pendingCount > 0 {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.mini)
                        Text("\(store.pendingCount) still to download")
                            .font(BoomFont.itemSubtitle.monospacedDigit())
                            .foregroundStyle(BoomColor.textPrimary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("downloads.pending")
                    Text("They carry on while BoomBoom is open or playing music.")
                        .font(BoomFont.caption)
                        .foregroundStyle(BoomColor.textSecondary)
                }
            }
            if store.failedCount > 0 {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(BoomColor.destructive)
                    Text("\(store.failedCount) couldn't be downloaded")
                        .font(BoomFont.itemSubtitle)
                        .foregroundStyle(BoomColor.textPrimary)
                    Button("Retry") { store.retryFailed() }
                        .buttonStyle(.glass)
                        .tint(nil)
                        .controlSize(.small)
                        .accessibilityIdentifier("downloads.retry")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, BoomMetrics.margin)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }

    // MARK: Songs

    private var shownSongs: [DownloadItem] { sort.sorted(store.items) }

    @ViewBuilder
    private var songs: some View {
        let shown = shownSongs
        #if os(macOS)
        TrackTable(
            shown.map(\.song), detail: DownloadsMath.sizes(of: shown), source: Self.source,
            play: { services.playDownloaded(shown[$0], in: shown, source: Self.source) })
        #else
        ForEach(shown) { item in
            KeptSongRow(
                song: item.song, fact: DownloadsMath.detail(of: item, waitingForWiFi: store.isWaitingForWiFi),
                state: item.state,
                mode: rowMode(item.id) { services.playDownloaded(item, in: shown, source: Self.source) },
                name: "downloads")
                .songListRow()
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button("Remove", systemImage: "trash", role: .destructive) {
                        services.listening.removeDownloads([item.id])
                    }
                    // The app tints its controls white, as white as the label.
                    .tint(BoomColor.destructive)
                }
        }
        #endif
    }

    private func playAll(shuffled: Bool) {
        let playable = shownSongs.filter(\.isDownloaded).map(\.song)
        guard !playable.isEmpty else { return }
        services.player.play(
            songs: playable, startAt: shuffled ? playable.indices.randomElement() ?? 0 : 0, source: Self.source,
            shuffled: shuffled)
    }

    static let source = QueueSource(kind: .library, label: "Downloads", title: "Downloads")

    // MARK: Albums and playlists

    @ViewBuilder
    private var collections: some View {
        if store.collections.isEmpty {
            MessageView(
                "No albums or playlists",
                message: "Download a whole album or playlist on its page, and it shows up here.",
                systemImage: "square.stack"
            )
            .plainListRow()
        }
        ForEach(store.collections) { collection in
            DownloadCollectionRow(collection: collection, mode: rowMode(collection.id) {
                openedCollection = collection.id
            })
            #if os(macOS)
            .padding(.horizontal, BoomMetrics.margin)
            #else
            .songListRow()
            #endif
            // Not on a full swipe: a whole album or playlist goes only on a deliberate tap.
            .rowActions(edge: .trailing, allowsFullSwipe: false) {
                Button(role: .destructive) {
                    services.removeDownloadedCollection(collection.id)
                } label: {
                    Label("Remove", systemImage: "trash")
                }
                .tint(BoomColor.destructive)
            }
        }
    }

    // MARK: Selecting

    private func rowMode(_ id: String, onTap: @escaping () -> Void) -> DownloadRowMode {
        switch mode {
        case .browsing: .normal(onTap: onTap)
        case .selecting(let ids): .selecting(isSelected: ids.contains(id), onToggle: { mode = mode.toggling(id) })
        }
    }

    /// The ids that can be picked in the current view.
    private var selectableIDs: Set<String> {
        switch view {
        case .songs: Set(store.items.map(\.id))
        case .collections: Set(store.collections.map(\.id))
        }
    }

    /// The picked ids that still exist (a download may finish or be removed meanwhile).
    private var picked: Set<String> { mode.selection.intersection(selectableIDs) }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if mode.isSelecting {
            ToolbarItem(placement: .barLeading) {
                let all = selectableIDs
                let isAll = !all.isEmpty && picked == all
                Button(isAll ? "Deselect all" : "Select all") { mode = .selecting(isAll ? [] : all) }
                    .accessibilityIdentifier("downloads.selectAll")
            }
            ToolbarItem(placement: .barTrailing) {
                Button("Done") { mode = .browsing }
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("downloads.done")
            }
        } else if !store.items.isEmpty {
            if view == .songs {
                ToolbarItem(placement: .barTrailing) { sortMenu }
            }
            if canSelect {
                ToolbarItem(placement: .barTrailing) {
                    Button("Select") { mode = .selecting([]) }
                        .accessibilityIdentifier("downloads.select")
                }
            }
        }
    }

    private var sortMenu: some View {
        Menu("Sort by", systemImage: "arrow.up.arrow.down") {
            Picker("Sort by", selection: $sort) {
                ForEach(DownloadSort.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
        }
        .toolbarMenu()
        .help("Sort by")
        .accessibilityValue(sort.title)
        .accessibilityIdentifier("downloads.sort")
    }

    /// The Mac's table of songs has a selection of its own, and its menu removes them.
    private var canSelect: Bool {
        #if os(macOS)
        view == .collections
        #else
        true
        #endif
    }

    private var freedBySelection: Int64 {
        switch view {
        case .songs: DownloadsMath.freedBytes(songs: picked, in: store)
        case .collections: DownloadsMath.freedBytes(collections: picked, in: store)
        }
    }

    private var selectionBar: some View {
        let count = picked.count
        let noun = view == .songs ? (count == 1 ? "song" : "songs") : (count == 1 ? "album or playlist" : "albums and playlists")
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(count == 0 ? "Pick what to remove" : "\(count) \(noun) selected")
                    .font(BoomFont.itemTitle)
                    .foregroundStyle(BoomColor.textPrimary)
                Text(count == 0
                    ? "\(DeviceText.tap.capitalized) rows to select them" : "Frees \(DownloadSize.text(freedBySelection))")
                    .font(BoomFont.itemSubtitle.monospacedDigit())
                    .foregroundStyle(BoomColor.textSecondary)
                    .accessibilityIdentifier("downloads.frees")
            }
            Spacer(minLength: 0)
            Button(role: .destructive) {
                question = .deleteSelection
            } label: {
                Text("Delete (\(count))")
                    .font(BoomFont.button)
                    .foregroundStyle(count == 0 ? BoomColor.textTertiary : Color.white)
                    .padding(.horizontal, 18)
                    .frame(minHeight: 40)
                    .background(count == 0 ? BoomColor.surfaceRaised : BoomColor.destructive, in: Capsule())
                    .frame(minHeight: BoomMetrics.minimumTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressButtonStyle())
            .disabled(count == 0)
            .accessibilityIdentifier("downloads.delete")
            .confirmationDialog(
                "Remove \(count) \(noun)?", isPresented: isAsking(.deleteSelection), titleVisibility: .visible
            ) {
                Button("Remove \(count)", role: .destructive) { deleteSelection() }
            } message: {
                Text("This frees \(DownloadSize.text(freedBySelection)). They can be downloaded again later.")
            }
        }
        .padding(.horizontal, BoomMetrics.margin)
        .padding(.vertical, 10)
        .background(BoomColor.surface)
        .overlay(alignment: .top) { BoomColor.separator.frame(height: 0.5) }
    }

    private func deleteSelection() {
        let ids = picked
        switch view {
        case .songs:
            services.listening.removeDownloads(ids)
        case .collections:
            for id in ids { services.removeDownloadedCollection(id) }
        }
        mode = .browsing
    }

    // MARK: Remove all

    private var removeAllButton: some View {
        Button(role: .destructive) {
            question = .removeAll
        } label: {
            Text(DeviceText.title("Remove all downloads"))
                .foregroundStyle(BoomColor.destructive)
                .frame(minHeight: BoomMetrics.minimumTarget)
                .contentShape(Rectangle())
        }
            .buttonStyle(.plain)
            .accessibilityIdentifier("downloads.removeAll")
            .confirmationDialog(
                "Remove all downloads?", isPresented: isAsking(.removeAll), titleVisibility: .visible
            ) {
                Button(DeviceText.title("Remove all"), role: .destructive) {
                    // Asked once more, in its own alert, once this one has gone.
                    Task {
                        try? await Task.sleep(for: .milliseconds(400))
                        question = .removeAllAgain
                    }
                }
            } message: {
                Text("Every downloaded song, album and playlist leaves this \(DeviceText.device).")
            }
    }
}

extension View {
    /// A list row with no insets, separator or background of its own: the page draws its own rows.
    func plainListRow() -> some View {
        listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(BoomColor.background)
    }
}
