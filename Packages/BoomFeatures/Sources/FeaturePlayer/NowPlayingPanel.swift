/// What the player shows beside the song, or on the iPhone in the cover's place.
public enum NowPlayingPanel: String, CaseIterable, Hashable, Sendable {
    case lyrics, upNext, related

    var name: String {
        switch self {
        case .upNext: "Up Next"
        case .lyrics: "Lyrics"
        case .related: "Related"
        }
    }
}
