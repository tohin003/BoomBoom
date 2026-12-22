import BoomModels
import BoomPlayer

extension MusicItem {
    /// The word that starts the second line and names the kind: "Song", "Video", "Album", "Single", "Artist",
    /// "Playlist".
    private var kindWord: String {
        switch self {
        case .song(let song): song.kind == .video ? "Video" : song.kind == .episode ? "Episode" : "Song"
        case .album(let album): album.typeText ?? "Album"
        case .artist: "Artist"
        case .playlist: "Playlist"
        }
    }

    /// The second line of a row or a card. Among items of one kind the kind is left out; an album or playlist of which
    /// nothing else is known keeps it.
    func secondLine(showsKind: Bool) -> String {
        if case .artist(let artist) = self, !showsKind { return artist.detailText ?? "" }
        let line = subtitle, word = kindWord + " • "
        return showsKind || !line.hasPrefix(word) ? line : String(line.dropFirst(word.count))
    }

    /// Whether the items are all of one kind, so that none need say which. Albums, singles and EPs are one.
    static func areOneKind(_ items: [MusicItem]) -> Bool {
        Set(items.map { item in
            if case .album = item { "Album" } else { item.kindWord }
        }).count <= 1
    }
}

extension PlayerStore {
    /// Whether this is what plays: the song itself, or the album or playlist it plays from.
    public func isPlayingFrom(_ item: MusicItem) -> Bool {
        switch item {
        case .song(let song):
            return current?.videoId == song.videoId
        case .album(let album):
            return current != nil && source?.endpoint.map { DownloadCollector.key($0.browseId) } == album.id
        case .playlist(let playlist):
            return current != nil
                && source?.endpoint.map { DownloadCollector.key($0.browseId) } == DownloadCollector.key(playlist.id)
        case .artist:
            return false
        }
    }
}

/// A shelf's strapline in sentence case: the service sends most in capitals ("START RADIO FROM A SONG").
func sentenceCased(_ text: String) -> String {
    guard text == text.uppercased() else { return text }
    return text.prefix(1) + text.dropFirst().lowercased()
}
