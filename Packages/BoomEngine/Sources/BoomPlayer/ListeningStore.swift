import BoomModels
import Foundation
import Observation

/// One song the listener has played, and how much.
public struct Listen: Identifiable, Codable, Sendable, Equatable {
    public var song: Song
    public var plays: Int
    public var lastPlayed: Date
    public var id: String { song.videoId }
}

/// What the listener plays, counted on the phone, and their most played songs kept on it by themselves.
///
/// One store owns the listening; `DownloadStore` stays the only owner of what is on the phone. Whenever the top list
/// may have changed, this store makes one kept playlist ("My Top 100") hold exactly that list.
@MainActor
@Observable
public final class ListeningStore {
    public static let topLimit = 100
    public static let topCollectionID = "boom.top100"

    /// Every song counted, most recently played first. (This is also the "recently played" list.)
    public private(set) var listens: [Listen] = []
    /// Songs the listener took out of the top list themselves.
    public private(set) var keptOut: Set<String> = []
    /// Whether the top songs are kept on the phone. On unless the listener turns it off. Remembered.
    public var keepsTopDownloaded: Bool {
        didSet {
            guard keepsTopDownloaded != oldValue else { return }
            defaults.set(keepsTopDownloaded, forKey: Keys.keepsTop)
            keepTopOnPhone()
        }
    }

    /// The most played songs that may be in the list: most plays first, ties broken by most recently played, at most
    /// `topLimit`.
    public var top: [Listen] {
        let standalone = Set(downloads.items.filter(\.isStandalone).map(\.id))
        return Self.ranked(listens, keptOut: keptOut, standalone: standalone)
    }

    @ObservationIgnored private let downloads: DownloadStore
    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored private let defaults: UserDefaults
    /// The file stays bounded: past this many songs, the least played (oldest first) are forgotten.
    private static let mostListens = 2000

    private enum Keys {
        static let keepsTop = "listening.keepsTopDownloaded"
        static let didAllowMobileData = "listening.didAllowMobileData"
    }

    private struct Saved: Codable {
        var listens: [Listen]
        var keptOut: Set<String>
    }

    /// - Parameters:
    ///   - downloads: Where the top songs are kept.
    ///   - fileURL: Where the counts are kept between launches. Nil keeps them in memory only.
    public init(downloads: DownloadStore, fileURL: URL? = nil, defaults: UserDefaults = .standard) {
        self.downloads = downloads
        self.fileURL = fileURL
        self.defaults = defaults
        keepsTopDownloaded = defaults.object(forKey: Keys.keepsTop) as? Bool ?? true
        if let fileURL {
            try? FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            // A file that cannot be read starts an empty store.
            if let data = try? Data(contentsOf: fileURL), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
                listens = saved.listens
                keptOut = saved.keptOut
            }
        }
        // No counts while the top list is still kept means they were lost: count the kept songs in falling order, the
        // last with 2 plays, so that a first play of a new song cannot take a kept one off the phone because of the loss.
        if listens.isEmpty {
            let now = Date()
            let kept = downloads.songs(of: Self.topCollectionID)
            listens = kept.enumerated().map {
                Listen(song: $1.song, plays: kept.count - $0 + 1, lastPlayed: now.addingTimeInterval(-Double($0)))
            }
        }
        // The listener asked for these downloads on mobile data too. Turned on once, so turning it off stays off.
        if keepsTopDownloaded, !defaults.bool(forKey: Keys.didAllowMobileData) {
            downloads.isMobileDataAllowed = true
            defaults.set(true, forKey: Keys.didAllowMobileData)
        }
        // At start an empty list must never remove what is kept (the rebuild above covers lost counts; this covers anything it cannot).
        if !(keepsTopDownloaded && top.isEmpty) { keepTopOnPhone() }
    }

    /// Counts one play.
    public func record(_ song: Song, at date: Date = Date()) {
        guard song.kind != .episode else { return }
        var list = listens
        var listen = list.firstIndex { $0.id == song.videoId }.map { list.remove(at: $0) }
            ?? Listen(song: song, plays: 0, lastPlayed: date)
        listen.song = song
        listen.plays += 1
        listen.lastPlayed = date
        list.insert(listen, at: 0)
        if list.count > Self.mostListens {
            let forgotten = Set(
                list.sorted { ($0.plays, $0.lastPlayed) < ($1.plays, $1.lastPlayed) }
                    .prefix(list.count - Self.mostListens).map(\.id))
            list.removeAll { forgotten.contains($0.id) }
        }
        listens = list
        didChange()
    }

    /// Fills an empty store from a list of songs the listener played before (most recent first): one play each, order
    /// kept. Does nothing once anything has been counted.
    public func seed(_ songs: [Song], now: Date = Date()) {
        guard listens.isEmpty else { return }
        var seen = Set<String>()
        let fresh = songs.filter { $0.kind != .episode && seen.insert($0.videoId).inserted }.prefix(Self.mostListens)
        guard !fresh.isEmpty else { return }
        // A second apart, so that the order of the list is the order of the ties.
        listens = fresh.enumerated().map { Listen(song: $1, plays: 1, lastPlayed: now.addingTimeInterval(-Double($0))) }
        didChange()
    }

    public func keepOut(_ videoId: String) {
        guard keptOut.insert(videoId).inserted else { return }
        didChange()
    }

    /// Takes songs the listener chose off the phone. The ones in the top list are kept out of it too, or the next play
    /// would download them again: they stay off until the listener downloads them themselves.
    public func removeDownloads(_ videoIds: Set<String>) {
        // With keeping off nothing downloads by itself, so the song stays in the list.
        let inTop = keepsTopDownloaded ? videoIds.intersection(top.map(\.id)) : []
        downloads.remove(videoIds)
        guard !inTop.isEmpty else { return }
        keptOut.formUnion(inTop)
        didChange()
    }

    /// Whether a song looks Bengali: Bengali script, or the word "bangla" or "bengali", in its title, an artist's name
    /// or its album's title.
    public static func isBengali(_ song: Song) -> Bool {
        // shortcut: misses Bengali songs written only in Latin letters (keptOut covers those), upgrade when the data
        // client can tell a song's language.
        let texts = [song.title, song.album?.name] + song.artists.map(\.name)
        return texts.compactMap { $0 }.contains { text in
            text.unicodeScalars.contains { (0x0980...0x09FF).contains($0.value) }
                || text.lowercased().split { !$0.isLetter }.contains { $0 == "bangla" || $0 == "bengali" }
        }
    }

    /// The top list from the counts: what may be in it, most plays first, then most recently played.
    static func ranked(_ listens: [Listen], keptOut: Set<String>, standalone: Set<String>) -> [Listen] {
        let allowed = listens.filter { listen in
            listen.song.isAvailable
                && (standalone.contains(listen.id) || !(keptOut.contains(listen.id) || isBengali(listen.song)))
        }
        return Array(allowed.sorted { a, b in
            a.plays != b.plays ? a.plays > b.plays : a.lastPlayed > b.lastPlayed
        }.prefix(topLimit))
    }

    private func didChange() {
        save()
        keepTopOnPhone()
    }

    /// Makes the downloads hold exactly the top list, or not hold it when keeping is off.
    private func keepTopOnPhone() {
        let collection = DownloadCollection(id: Self.topCollectionID, kind: .playlist, title: "My Top 100")
        let songs = keepsTopDownloaded ? top.map(\.song) : []
        downloads.sync(songs, as: collection)
    }

    private func save() {
        guard let fileURL, let data = try? JSONEncoder().encode(Saved(listens: listens, keptOut: keptOut)) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
