#if os(macOS)
import Foundation

/// Which of the sidebar's headed sections are folded away, kept over a relaunch.
struct SidebarFolds: RawRepresentable, Equatable {
    enum Heading: String {
        case library, playlists
    }

    private var folded: Set<Heading> = []

    init() {}

    init(rawValue: String) {
        folded = Set(rawValue.split(separator: ",").compactMap { Heading(rawValue: String($0)) })
    }

    var rawValue: String { folded.map(\.rawValue).sorted().joined(separator: ",") }

    func isExpanded(_ heading: Heading) -> Bool { !folded.contains(heading) }

    mutating func set(_ heading: Heading, expanded: Bool) {
        if expanded { folded.remove(heading) } else { folded.insert(heading) }
    }
}

/// What a right click on a sidebar playlist offers.
enum SidebarPlaylistAction {
    case play, shuffle, playNext, addToQueue, edit, delete

    /// Liked Music is not the listener's to rename or delete.
    static func offered(for playlistID: String) -> [SidebarPlaylistAction] {
        playlistID == "LM" ? [.play, .shuffle, .playNext, .addToQueue]
            : [.play, .shuffle, .playNext, .addToQueue, .edit, .delete]
    }
}

/// The Settings window asking the main window for its Downloads page: it waits here until that window takes it, so
/// it is not lost when the window has to be opened first.
@MainActor
@Observable
final class DownloadsRequest {
    static let shared = DownloadsRequest()
    var isWanted = false
}
#endif
