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

    /// Whether the list is the same on all of the listener's devices. On unless the listener turns it off here; then
    /// only this device's plays count. Remembered.
    public var sharesTop: Bool {
        didSet {
            guard sharesTop != oldValue else { return }
            defaults.set(sharesTop, forKey: Keys.sharesTop)
            keepTopOnPhone()
        }
    }
    /// What is known of the list in the listener's account. Only `TopSharing` changes it, with `updateShared`.
    private(set) var shared = SharedTop()
    /// The playlists in the account that hold the shared list. The app's own lists leave them out.
    public var sharedPlaylists: Set<String> { shared.ours }
    /// Whether anything that counts for the list changed since `TopSharing` last read the counts.
    @ObservationIgnored var hasNewsForAccount = false

    /// The most played songs that may be in the list: most plays first, ties broken by most recently played, at most
    /// `topLimit`. With other devices' records, the list all of them show.
    public var top: [Listen] {
        let standalone = standaloneIDs
        let own = Self.ranked(listens, keptOut: keptOut, standalone: standalone)
        guard sharesTop, !shared.others.isEmpty else { return own }
        // This device's own part counts in full; only what is written for the others is cut.
        var mine = TopRecord(device: shared.device, version: 0, songs: [], out: [])
        mine.songs = Self.entries(own)
        mine.out = Array(keptOut.subtracting(standalone))
        let counted = Dictionary(listens.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return SharedTopMerge.list([mine] + shared.others, letIn: standalone).compactMap { entry in
            let listen = counted[entry.id]
            guard let song = [listen?.song, shared.songs[entry.id]].compactMap({ $0 }).first(where: \.isAvailable) else {
                return nil
            }
            return Listen(song: song, plays: entry.plays, lastPlayed: listen?.lastPlayed ?? .distantPast)
        }
    }

    private var standaloneIDs: Set<String> { Set(downloads.items.filter(\.isStandalone).map(\.id)) }

    /// This device's record as it is written beside `others`, from the live counts and by the same rules as its own list.
    func ownRecord(version: Int, others: [TopRecord]) -> TopRecord {
        let standalone = standaloneIDs
        let own = Self.ranked(listens, keptOut: keptOut, standalone: standalone)
        // Only a song another device has needs a mark. With more of them than a record holds, the ones that would stand
        // highest in the list go in.
        var plays: [String: Int] = [:]
        var out = keptOut.subtracting(standalone).intersection(others.flatMap(\.songs).map(\.id))
        if out.count > TopRecord.maxOut {
            for listen in listens { plays[listen.id, default: 0] += listen.plays }
            for song in others.flatMap(\.songs) { plays[song.id, default: 0] += song.plays }
            out = Set(out.sorted { (plays[$1] ?? 0, $0) < (plays[$0] ?? 0, $1) }.prefix(TopRecord.maxOut))
        }
        return TopRecord(device: shared.device, version: version, songs: Self.entries(own), out: out.sorted())
    }

    private static func entries(_ listens: [Listen]) -> [TopRecord.Entry] {
        listens.filter { TopRecord.isVideoID($0.id) }.map { .init(id: $0.id, plays: min($0.plays, TopRecord.maxPlays)) }
    }

    /// Changes what is known of the account's list, writes it down, and brings the downloads in line.
    func updateShared(_ change: (inout SharedTop) -> Void) {
        var new = shared
        change(&new)
        guard new != shared else { return }
        let isSameList = new.others == shared.others && new.songs == shared.songs
        shared = new
        save()
        if !isSameList { keepTopOnPhone() }
    }

    @ObservationIgnored private let downloads: DownloadStore
    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored private let defaults: UserDefaults
    /// The file stays bounded: past this many songs, the least played (oldest first) are forgotten.
    private static let mostListens = 2000

    private enum Keys {
        static let keepsTop = "listening.keepsTopDownloaded"
        static let sharesTop = "listening.sharesTop"
        static let didAllowMobileData = "listening.didAllowMobileData"
    }

    private struct Saved: Codable {
        var listens: [Listen]
        var keptOut: Set<String>
        var shared: SharedTop?

        init(listens: [Listen], keptOut: Set<String>, shared: SharedTop) {
            self.listens = listens
            self.keptOut = keptOut
            self.shared = shared
        }

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            listens = try values.decode([Listen].self, forKey: .listens)
            keptOut = try values.decode(Set<String>.self, forKey: .keptOut)
            // What cannot be read here is read from the account again; it must never cost the counts.
            shared = try? values.decodeIfPresent(SharedTop.self, forKey: .shared)
        }
    }

    /// - Parameters:
    ///   - downloads: Where the top songs are kept.
    ///   - fileURL: Where the counts are kept between launches. Nil keeps them in memory only.
    public init(downloads: DownloadStore, fileURL: URL? = nil, defaults: UserDefaults = .standard) {
        self.downloads = downloads
        self.fileURL = fileURL
        self.defaults = defaults
        keepsTopDownloaded = defaults.object(forKey: Keys.keepsTop) as? Bool ?? true
        sharesTop = defaults.object(forKey: Keys.sharesTop) as? Bool ?? true
        var isLoaded = false
        if let fileURL {
            try? FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            // A file that cannot be read starts an empty store.
            if let data = try? Data(contentsOf: fileURL), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
                listens = saved.listens
                keptOut = saved.keptOut
                shared = saved.shared ?? shared
                isLoaded = true
            }
        }
        // No counts while the top list is still kept means they were lost: count the kept songs in falling order, the
        // last with 2 plays, so that a first play of a new song cannot take a kept one off the phone because of the loss.
        // A file that was read has lost nothing: without counts, its kept songs are other devices'.
        // shortcut: counts made up after a loss reach the other devices as this device's plays, change it when a lost
        // file turns up in practice.
        if listens.isEmpty, !isLoaded {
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
        hasNewsForAccount = true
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
        guard let fileURL, let data = try? JSONEncoder().encode(Saved(listens: listens, keptOut: keptOut, shared: shared)) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
