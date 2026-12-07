import BoomModels
import Foundation
import Observation

/// Which of the listener's own playlists hold which songs, so that a song already saved can be marked.
@MainActor
@Observable
public final class PlaylistIndex {
    /// Song id to the ids of the listener's own playlists that hold it.
    private var holders: [String: Set<String>] = [:]

    @ObservationIgnored private let api: any MusicAPI
    @ObservationIgnored private let fileURL: URL?
    /// Goes up with every refresh and every `clear()`: a refresh applies its result only if nothing came after it.
    @ObservationIgnored private var generation = 0
    /// What `noteAdded` marked since the latest refresh began, which that refresh's reads may have missed.
    @ObservationIgnored private var notedSinceRefresh: [String: Set<String>] = [:]

    /// - Parameter fileURL: Where what is known is kept between launches. Nil keeps it in memory only.
    public init(api: any MusicAPI, fileURL: URL? = nil) {
        self.api = api
        self.fileURL = fileURL
        // A file that cannot be read starts empty.
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([String: Set<String>].self, from: data) {
            holders = saved
        }
    }

    /// True when at least one of the listener's own playlists holds the song.
    public func isSaved(_ videoId: String) -> Bool {
        holders[videoId]?.isEmpty == false
    }

    /// The ids of the listener's own playlists that hold the song.
    public func playlists(holding videoId: String) -> Set<String> {
        holders[videoId] ?? []
    }

    /// Reads the listener's own playlists again.
    public func refresh() async {
        generation += 1
        let mine = generation
        notedSinceRefresh = [:]
        let read: [String: Set<String>]
        do {
            read = try await readAll()
        } catch MusicAPIError.signedOut {
            guard mine == generation else { return }
            replace(with: [:])
            return
        } catch {
            // Something could not be read in full: what was known stays.
            return
        }
        guard mine == generation else { return }
        var fresh = read
        for (videoId, playlists) in notedSinceRefresh { fresh[videoId, default: []].formUnion(playlists) }
        replace(with: fresh)
    }

    /// The app itself just added these songs to a playlist: mark them at once, without waiting for a refresh.
    public func noteAdded(_ videoIds: [String], to playlistID: String) {
        let id = Self.plain(playlistID)
        for videoId in videoIds {
            holders[videoId, default: []].insert(id)
            notedSinceRefresh[videoId, default: []].insert(id)
        }
        save()
    }

    /// Forgets everything (the account changed).
    public func clear() {
        generation += 1
        notedSinceRefresh = [:]
        replace(with: [:])
    }

    /// Every song in every playlist the listener owns and can edit. Throws unless all of them were read in full.
    private func readAll() async throws -> [String: Set<String>] {
        let library = try await api.library(.playlists)
        var ids: [String] = []
        for item in library.shelves.flatMap(\.items) {
            // Only the listener's own playlists: not "Liked music" and the like.
            guard case .playlist(let playlist) = item else { continue }
            let id = Self.plain(playlist.id)
            if id.hasPrefix("PL"), !ids.contains(id) { ids.append(id) }
        }
        var read: [String: Set<String>] = [:]
        for id in ids {
            let contents = try await api.playlistContents(id: id)
            guard contents.page.isEditable else { continue }
            for videoId in contents.videoIds { read[videoId, default: []].insert(id) }
        }
        return read
    }

    private func replace(with fresh: [String: Set<String>]) {
        holders = fresh
        save()
    }

    private func save() {
        guard let fileURL, let data = try? JSONEncoder().encode(holders) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    /// A playlist id without the "VL" that browse ids put in front of it.
    static func plain(_ id: String) -> String {
        id.hasPrefix("VL") ? String(id.dropFirst(2)) : id
    }
}
