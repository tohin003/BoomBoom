import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

/// "Save to playlist": the listener's playlists, and a way to make a new one.
struct SaveToPlaylistSheet: View {
    let songs: [Song]

    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss
    @State private var playlists: [PlaylistItem] = []
    @State private var isLoading = true
    @State private var message: String?
    @State private var newTitle = ""
    @State private var isNaming = false
    @State private var isBusy = false

    var body: some View {
        #if os(macOS)
        MacSheetLayout("Save to Playlist") {
            List { rows }
                .scrollContentBackground(.hidden)
                .alert("New Playlist", isPresented: $isNaming) { naming }
                .task { await load() }
        } leading: {
            Button("New Playlist…") { isNaming = true }
                .disabled(isBusy)
        } buttons: {
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        // A Mac sheet takes its content's size, and a list has none of its own.
        .frame(width: 440, height: 480)
        #else
        NavigationStack {
            List {
                Button {
                    isNaming = true
                } label: {
                    Label("New playlist", systemImage: "plus")
                        .foregroundStyle(BoomColor.accent)
                }
                .disabled(isBusy)
                .listRowBackground(BoomColor.surface)
                rows
            }
            .scrollContentBackground(.hidden)
            .background(BoomColor.background)
            .navigationTitle("Save to playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .alert("New playlist", isPresented: $isNaming) { naming }
            .task { await load() }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
        #endif
    }

    /// Loading, a message, then the listener's playlists, each a button that saves to it.
    @ViewBuilder private var rows: some View {
        if isLoading {
            ProgressView().frame(maxWidth: .infinity).listRowBackground(Self.rowBackground)
        }
        if let message {
            Text(message).font(BoomFont.itemSubtitle).foregroundStyle(BoomColor.textSecondary)
                .listRowBackground(Self.rowBackground)
        }
        ForEach(playlists) { playlist in
            Button {
                save(to: playlist)
            } label: {
                HStack(spacing: BoomMetrics.rowSpacing) {
                    ArtworkView(playlist.artwork, width: BoomMetrics.rowCover)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(playlist.title).font(BoomFont.itemTitle).foregroundStyle(BoomColor.textPrimary)
                        if let detail = playlist.detailText {
                            Text(detail).font(BoomFont.itemSubtitle).foregroundStyle(BoomColor.textSecondary)
                        }
                    }
                    if holdsAll(playlist) {
                        Spacer()
                        Image(systemName: "checkmark")
                            .foregroundStyle(BoomColor.accent)
                            .accessibilityLabel("Already saved here")
                    }
                }
                #if os(macOS)
                .contentShape(Rectangle())
                #endif
            }
            #if os(macOS)
            .buttonStyle(.plain)
            #endif
            .disabled(isBusy)
            .listRowBackground(Self.rowBackground)
        }
    }

    /// The new playlist's name, asked for in an alert.
    @ViewBuilder private var naming: some View {
        TextField("Name", text: $newTitle)
        Button("Create") { createAndSave() }
        Button("Cancel", role: .cancel) {}
    }

    private func load() async {
        defer { isLoading = false }
        do {
            let page = try await services.api.library(.playlists)
            playlists = page.shelves.flatMap(\.items).compactMap { item in
                // Only playlists the listener can add to: not the built-in "Liked music" and the like, nor the one the
                // app keeps "My Top 100" in.
                if case .playlist(let playlist) = item, playlist.id.hasPrefix("PL"),
                   !services.listening.sharedPlaylists.contains(playlist.id) { return playlist }
                return nil
            }
            if playlists.isEmpty { message = Self.noPlaylists }
        } catch {
            message = "Couldn't load your playlists."
        }
    }

    #if os(macOS)
    /// The sheet's own background shows through the Mac's list.
    private static let rowBackground = Color.clear
    private static let noPlaylists = "No playlists yet. Make one with New Playlist."
    #else
    private static let rowBackground = BoomColor.surface
    private static let noPlaylists = "No playlists yet. Make one above."
    #endif

    /// The chosen songs' ids, each once, in order.
    private var uniqueIds: [String] {
        var seen = Set<String>()
        return songs.map(\.videoId).filter { seen.insert($0).inserted }
    }

    /// Whether the playlist already holds every chosen song, as far as the index knows.
    private func holdsAll(_ playlist: PlaylistItem) -> Bool {
        uniqueIds.allSatisfy { services.playlists.playlists(holding: $0).contains(playlist.id) }
    }

    /// Looks at what the playlist holds first and adds only what is missing. Never adds without that look.
    private func save(to playlist: PlaylistItem) {
        guard !isBusy else { return }
        isBusy = true
        let ids = uniqueIds
        Task {
            defer { isBusy = false }
            do {
                let added = try await services.api.addMissing(ids, toPlaylist: playlist.id)
                if added.isEmpty {
                    message = ids.count == 1
                        ? "Already in \(playlist.title)." : "All of these are already in \(playlist.title)."
                    return
                }
                services.playlists.noteAdded(added, to: playlist.id)
                dismiss()
            } catch {
                message = "Couldn't save to \(playlist.title)."
            }
        }
    }

    private func createAndSave() {
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !isBusy else { return }
        isBusy = true
        let ids = uniqueIds
        Task {
            defer { isBusy = false }
            do {
                let id = try await services.api.createPlaylist(title: title, description: "", privacy: .private, videoIds: ids)
                services.playlists.noteAdded(ids, to: id)
                dismiss()
            } catch {
                message = "Couldn't create the playlist."
            }
        }
    }
}
