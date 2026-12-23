import BoomDesign
import BoomModels
import BoomPlayer
import Foundation

// What the listener's own listening puts on screen, kept free of SwiftUI so it reads plainly and can be checked alone.

/// The shelves built on the phone from `ListeningStore`: no connection needed.
enum ListeningShelves {
    static let recentLimit = 20
    static let mostListenedLimit = 10
    /// The name of the automatic playlist (the same words the listening store gives its kept collection).
    static let topTitle = "My Top 100"

    /// Where a tap on these songs says they came from. No endpoint: nothing on a server stands behind them.
    static let mostListenedSource = QueueSource(kind: .library, label: "Library", title: DeviceText.title("Most listened"))
    static let topSource = QueueSource(kind: .library, label: "Playlist", title: topTitle)

    /// The latest songs played, newest first. Nil when nothing has been counted.
    static func recentlyPlayed(_ listens: [Listen]) -> Shelf? {
        shelf("boom.recent", "Recently played", listens.lazy.filter { $0.song.isAvailable }.prefix(recentLimit))
    }

    /// The first of the top list. Nil when it is empty.
    static func mostListened(_ top: [Listen]) -> Shelf? {
        shelf("boom.mostlistened", DeviceText.title("Most listened"), top.prefix(mostListenedLimit))
    }

    private static func shelf(_ id: String, _ title: String, _ listens: some Sequence<Listen>) -> Shelf? {
        let items = listens.map { MusicItem.song($0.song) }
        return items.isEmpty ? nil : Shelf(id: id, title: title, layout: .carousel, items: items)
    }
}

/// How far the top list has come onto the phone.
struct TopProgress: Equatable {
    var downloaded: Int
    var total: Int
    var bytes: Int64

    @MainActor
    static func of(_ top: [Listen], store: DownloadStore) -> TopProgress {
        let items = Dictionary(store.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result = TopProgress(downloaded: 0, total: top.count, bytes: 0)
        for listen in top {
            guard let item = items[listen.id], item.isDownloaded else { continue }
            result.downloaded += 1
            result.bytes += item.bytes
        }
        return result
    }

    /// The Library row's second line.
    func rowLine(keeps: Bool) -> String {
        if total == 0 { return "Fills up as you listen" }
        return keeps
            ? "\(downloaded) of \(total) on this \(DeviceText.device)"
            : "\(total) songs · not kept on this \(DeviceText.device)"
    }

    /// The Top 100 screen's progress line, or nil when there is nothing to report.
    func progressLine(keeps: Bool) -> String? {
        guard total > 0 else { return nil }
        guard keeps || downloaded > 0 else { return "Not kept on this \(DeviceText.device)" }
        return "\(downloaded) of \(total) downloaded · \(DownloadSize.text(bytes))"
    }
}

enum TopSongsText {
    /// "1 play", "12 plays".
    static func plays(_ count: Int) -> String {
        count == 1 ? "1 play" : "\(count) plays"
    }

    /// The words under the list: what is in it, whose plays count, and how the sharing stands.
    /// - Parameters:
    ///   - keeps: Whether the songs are kept on this device.
    ///   - leavesOutBengali: Whether songs that look Bengali stay out.
    ///   - sharing: Nil where nothing is ever shared (previews).
    static func footer(
        keeps: Bool, leavesOutBengali: Bool, sharing: TopSharing.Status?, now: Date = Date()
    ) -> String {
        let own = "Your most played songs" + (keeps ? ", kept on this \(DeviceText.device). " : ". ")
            + (leavesOutBengali ? "Bengali songs and songs" : "Songs")
            + " you remove stay out of this list. Download one yourself to let it back in."
        guard let sharing, let stand = stand(sharing, now: now) else { return own }
        if sharing == .signedOut { return own + " " + stand }
        return own + "\n\nThe plays of all your devices count. BoomBoom keeps the list as a private playlist in your "
            + "YouTube Music account. " + stand
    }

    private static func stand(_ sharing: TopSharing.Status, now: Date) -> String? {
        switch sharing {
        case .off: nil
        case .signedOut: "Sign in to share it with your other devices."
        case .waiting: "Not checked yet."
        case .shared(let devices, let checked):
            (devices == 1 ? "No other device has joined yet" : "Shared by \(devices) devices")
                + ", last checked \(ago(checked, now: now))."
        case .failed(.unreachable): "The playlist could not be reached. BoomBoom will try again."
        case .failed(.notKept): "YouTube Music did not keep the list as it was written. BoomBoom will try again later."
        case .failed(.newerApp): "Another device has a newer BoomBoom. Update this one to share the list again."
        }
    }

    private static func ago(_ date: Date, now: Date) -> String {
        guard now.timeIntervalSince(date) >= 60 else { return "just now" }
        let format = RelativeDateTimeFormatter()
        format.locale = Locale(identifier: "en")
        return format.localizedString(for: date, relativeTo: now)
    }
}

extension AppServices {
    /// Removes a downloaded album or playlist. The active account's top list is kept by the listening store, which would
    /// fetch it again at the next play, so it is switched off there instead.
    func removeDownloadedCollection(_ id: String) {
        if id == listening.collectionID {
            listening.keepsTopDownloaded = false
        } else {
            downloads.removeCollection(id)
        }
    }

    /// Removes every download. The top list would come back with the next play, so it is switched off first.
    func removeAllDownloads() {
        listening.keepsTopDownloaded = false
        downloads.removeAll()
    }
}
