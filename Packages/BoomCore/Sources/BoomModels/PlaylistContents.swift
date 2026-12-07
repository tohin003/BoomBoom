import Foundation

extension MusicAPI {
    /// The video ids a playlist holds, following its continuations to the end. Throws if the playlist cannot be
    /// read in full (an error, a repeated continuation, an endless one), so callers never decide on a partial list.
    public func videoIds(inPlaylist id: String) async throws -> Set<String> {
        try await playlistContents(id: id).videoIds
    }

    /// Adds to a playlist only the songs it does not hold yet, each once, after reading it in full. Returns the ids it
    /// sent: none when the playlist held them all. Throws, having sent nothing, when the playlist cannot be read.
    public func addMissing(_ videoIds: [String], toPlaylist id: String) async throws -> [String] {
        var known = try await self.videoIds(inPlaylist: id)
        let missing = videoIds.filter { known.insert($0).inserted }
        if !missing.isEmpty { try await addToPlaylist(id: id, videoIds: missing) }
        return missing
    }

    /// The playlist's first page (title, `isEditable`) and every video id it holds, read the same way as
    /// `videoIds(inPlaylist:)`.
    public func playlistContents(id: String) async throws -> (page: PlaylistPage, videoIds: Set<String>) {
        let first = try await playlist(id: id)
        var ids = Set(first.tracks.map(\.videoId))
        var token = first.continuation
        var seen = Set<String>()
        while let current = token {
            guard seen.insert(current).inserted, seen.count <= Self.maxPlaylistPages else {
                throw MusicAPIError.unreadable("playlist continuation does not end")
            }
            let page = try await playlistContinuation(current)
            ids.formUnion(page.songs.map(\.videoId))
            token = page.continuation
        }
        return (first, ids)
    }

    private static var maxPlaylistPages: Int { 1000 }
}
