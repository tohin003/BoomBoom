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
/// Every Google account has a part of its own; the active account's is shown and counted in, and the last one's while
/// nobody is signed in. One store owns the listening; `DownloadStore` stays the only owner of what is on the phone.
/// Whenever the top list may have changed, this store makes one kept playlist per account ("My Top 100") hold exactly it.
@MainActor
@Observable
public final class ListeningStore {
    public static let topLimit = 100
    /// The kept top list of the first account. The other accounts' ids begin with it.
    public nonisolated static let topCollectionID = "boom.top100"
    /// Whether a kept collection is the top list of one of the accounts.
    public nonisolated static func isTop(_ collectionID: String) -> Bool {
        collectionID == topCollectionID || collectionID.hasPrefix(topCollectionID + ".")
    }

    private var book: ListeningBook
    /// The id of the active account's part, and of the collection its top songs are kept in.
    public var collectionID: String { book.part.id }
    /// Every song counted, most recently played first. (This is also the "recently played" list.)
    public var listens: [Listen] { book.part.listens }
    /// Songs the listener took out of the top list themselves.
    public var keptOut: Set<String> { book.part.keptOut }
    /// Whether the top songs are kept on the phone. Off until the listener turns it on, except with the owner's defaults.
    /// Remembered.
    public var keepsTopDownloaded: Bool {
        didSet {
            guard keepsTopDownloaded != oldValue else { return }
            defaults.set(keepsTopDownloaded, forKey: Keys.keepsTop)
            keepTopOnPhone()
            // One setting for all accounts, so the other accounts' songs go too, now and not at a change of accounts.
            if !keepsTopDownloaded {
                downloads.collections.map(\.id).filter(Self.isTop).forEach { downloads.removeCollection($0) }
            }
        }
    }

    /// Whether the list is the same on all of the listener's devices, through a private playlist in their account. On
    /// unless the listener turns it off here; then only this device's plays count. Remembered.
    public var sharesTop: Bool {
        didSet {
            guard sharesTop != oldValue else { return }
            defaults.set(sharesTop, forKey: Keys.sharesTop)
            keepTopOnPhone()
        }
    }
    /// What is known of the list in the listener's account. Only `TopSharing` changes it, with `updateShared`.
    var shared: SharedTop { book.part.shared }
    /// The playlists in the account that hold the shared list. The app's own lists leave them out.
    public var sharedPlaylists: Set<String> { shared.ours }
    /// Whether anything that counts for the list changed since `TopSharing` last read the counts.
    @ObservationIgnored var hasNewsForAccount = false

    /// The most played songs that may be in the list: most plays first, ties broken by most recently played, at most
    /// `topLimit`. With other devices' records, the list all of them show: made from the records as they are written.
    public var top: [Listen] {
        let standalone = standaloneIDs
        let own = Self.ranked(listens, keptOut: keptOut, standalone: standalone, leavesOutBengali: leavesOutBengali)
        guard sharesTop, !shared.others.isEmpty else { return own }
        // Every song this device keeps out stays out here, also the ones its record has no room for.
        var mine = ownRecord(version: 0, others: shared.others, own: own, standalone: standalone)
        mine.out = Array(keptOut.subtracting(standalone))
        let records = [mine] + shared.others
        let entries = SharedTopMerge.list(records, letIn: standalone)
        let counted = Dictionary(listens.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let list = entries.compactMap { entry -> Listen? in
            let listen = counted[entry.id]
            guard let song = [listen?.song, shared.songs[entry.id]].compactMap({ $0 }).first(where: \.isAvailable) else {
                return nil
            }
            return Listen(song: song, plays: entry.plays, lastPlayed: listen?.lastPlayed ?? .distantPast)
        }
        // A short list is filled up with this device's songs that its record has no room for.
        let excluded = Set(records.flatMap(\.out)).subtracting(standalone).union(entries.map(\.id))
        return list + own.filter { !excluded.contains($0.id) }.prefix(Self.topLimit - entries.count)
    }

    private var standaloneIDs: Set<String> { Set(downloads.items.filter(\.isStandalone).map(\.id)) }

    /// Whether this device has anything to write beside `others`.
    func hasRecord(beside others: [TopRecord]) -> Bool { !ownRecord(version: 0, others: others, limit: .max).isEmpty }

    /// This device's record as it is written beside `others`, from the live counts, cut to the room it has there.
    func ownRecord(version: Int, others: [TopRecord], limit: Int? = nil) -> TopRecord {
        let standalone = standaloneIDs
        let own = Self.ranked(listens, keptOut: keptOut, standalone: standalone, leavesOutBengali: leavesOutBengali)
        return ownRecord(version: version, others: others, own: own, standalone: standalone, limit: limit)
    }

    private func ownRecord(
        version: Int, others: [TopRecord], own: [Listen], standalone: Set<String>, limit: Int? = nil
    ) -> TopRecord {
        // Only a song another device has, or had when it was marked, needs a mark. With more of them than a record holds, the
        // ones marked already stay, and those that would stand highest in the list go in.
        var plays: [String: Int] = [:]
        let marked = Set(shared.named ?? [])
        var out = keptOut.subtracting(standalone).intersection(marked.union(others.flatMap(\.songs).map(\.id)))
        if out.count > TopRecord.maxOut {
            for listen in listens { plays[listen.id, default: 0] += listen.plays }
            for song in others.flatMap(\.songs) { plays[song.id, default: 0] += song.plays }
            for id in marked { plays[id] = .max }
            out = Set(out.sorted { (plays[$1] ?? 0, $0) < (plays[$0] ?? 0, $1) }.prefix(TopRecord.maxOut))
        }
        let full = TopRecord(
            device: shared.device, version: version, songs: Self.entries(own), out: out.sorted(), limit: .max)
        return TopRecord(
            device: full.device, version: version, songs: full.songs, out: full.out,
            limit: limit ?? SharedTopText.room(beside: others), list: SharedTopMerge.list([full] + others))
    }

    private static func entries(_ listens: [Listen]) -> [TopRecord.Entry] {
        listens.filter { TopRecord.isVideoID($0.id) }.map { .init(id: $0.id, plays: min($0.plays, TopRecord.maxPlays)) }
    }

    /// Changes what is known of the list in one account, writes it down, and brings the downloads in line.
    /// - Parameter id: The part of the account it was read from, which may not be the active one any more.
    func updateShared(of id: String, _ change: (inout SharedTop) -> Void) {
        let before = book.part
        var new = book
        new.change(id) { change(&$0.shared) }
        guard new != book else { return }
        book = new
        save()
        if book.part.shared.others != before.shared.others || book.part.shared.songs != before.shared.songs { keepTopOnPhone() }
    }

    /// Follows the listener's accounts from now on.
    func follow(_ session: SessionStore) {
        session.onAccountsChange = { [weak self] in self?.follow($0) }
        follow(session.accounts)
    }

    private func follow(_ accounts: [SessionAccount]) {
        let signedIn = Set(accounts.map(\.id))
        var new = book
        let added = new.follow(accounts, left: self.signedIn.subtracting(signedIn))
        self.signedIn = signedIn
        guard new != book else { return }
        let isOther = new.part.id != book.part.id || !added.isEmpty
        book = new
        guard isOther else { return save() }
        didChange()
        added.forEach { downloads.removeCollection($0) }
    }

    /// Whether songs that look Bengali stay out of the top list: one of the owner's defaults.
    public let leavesOutBengali: Bool

    @ObservationIgnored private let downloads: DownloadStore
    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored private let defaults: UserDefaults
    /// The browser profiles that were signed in when the accounts last changed. Empty at launch: only a sign-out that was
    /// seen counts as one.
    @ObservationIgnored private var signedIn: Set<String> = []
    /// True while the file is one of a version before 1.1, which is copied before it is written over.
    @ObservationIgnored private var isOldFile = false
    private static let oldCopy = "Listening-before-1.1.json"

    private enum Keys {
        static let keepsTop = "listening.keepsTopDownloaded"
        static let sharesTop = "listening.sharesTop"
        static let didAllowMobileData = "listening.didAllowMobileData"
    }

    /// The file of the versions before 1.1, which had one list for all accounts.
    private struct Old: Decodable {
        var listens: [Listen]
        var keptOut: Set<String>
        var shared: SharedTop?

        enum CodingKeys: String, CodingKey { case listens, keptOut, shared }

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            listens = try values.decode([Listen].self, forKey: .listens)
            keptOut = try values.decode(Set<String>.self, forKey: .keptOut)
            shared = try? values.decodeIfPresent(SharedTop.self, forKey: .shared)
        }

        /// It goes to the account it was shared with, else to the first one that is active.
        var part: ListeningPart {
            ListeningPart(
                id: ListeningStore.topCollectionID, owner: shared?.account.map { .profile($0) } ?? .nobody,
                listens: listens, keptOut: keptOut, shared: shared ?? SharedTop())
        }
    }

    /// - Parameters:
    ///   - downloads: Where the top songs are kept.
    ///   - fileURL: Where the counts are kept between launches. Nil keeps them in memory only.
    ///   - ownerDefaults: The defaults the app's owner chose for themselves (`BOOM_OWNER_DEFAULTS`): the top songs kept from
    ///     the start, over mobile data too, and no Bengali songs among them.
    public init(
        downloads: DownloadStore, fileURL: URL? = nil, defaults: UserDefaults = .standard, ownerDefaults: Bool = false
    ) {
        self.downloads = downloads
        self.fileURL = fileURL
        self.defaults = defaults
        // Every install from before version 1.1 began with these defaults and has this mark. It keeps them: with others its
        // kept songs would come off the phone.
        let ownerDefaults = ownerDefaults || defaults.bool(forKey: Keys.didAllowMobileData)
        leavesOutBengali = ownerDefaults
        // A list already kept stays kept, also when the settings that said so are gone.
        keepsTopDownloaded = defaults.object(forKey: Keys.keepsTop) as? Bool
            ?? (ownerDefaults || downloads.collections.contains { Self.isTop($0.id) })
        sharesTop = defaults.object(forKey: Keys.sharesTop) as? Bool ?? true
        book = ListeningBook(ListeningPart(id: Self.topCollectionID, owner: .nobody))
        var isLoaded = false
        if let fileURL {
            try? FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            // A file that cannot be read starts an empty store.
            if let data = try? Data(contentsOf: fileURL) {
                if let saved = try? JSONDecoder().decode(ListeningBook.self, from: data) {
                    book = saved
                    isLoaded = true
                } else if let old = try? JSONDecoder().decode(Old.self, from: data) {
                    book = ListeningBook(old.part)
                    isLoaded = true
                    isOldFile = true
                }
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
            book.change(collectionID) { part in
                part.listens = kept.enumerated().map {
                    Listen(song: $1.song, plays: kept.count - $0 + 1, lastPlayed: now.addingTimeInterval(-Double($0)))
                }
            }
        }
        // The owner asked for these downloads on mobile data too. Turned on once, so turning it off stays off.
        if ownerDefaults, keepsTopDownloaded, !defaults.bool(forKey: Keys.didAllowMobileData) {
            downloads.isMobileDataAllowed = true
            defaults.set(true, forKey: Keys.didAllowMobileData)
        }
        // At start an empty list must never remove what is kept (the rebuild above covers lost counts; this covers anything it cannot).
        if !(keepsTopDownloaded && top.isEmpty) { keepTopOnPhone() }
    }

    /// Counts one play.
    public func record(_ song: Song, at date: Date = Date()) {
        guard song.kind != .episode else { return }
        book.change(collectionID) { part in
            var listen = part.listens.firstIndex { $0.id == song.videoId }.map { part.listens.remove(at: $0) }
                ?? Listen(song: song, plays: 0, lastPlayed: date)
            listen.song = song
            listen.plays += 1
            listen.lastPlayed = date
            part.listens.insert(listen, at: 0)
            part.forgetSurplus()
        }
        didChange()
    }

    /// Fills an empty store from a list of songs the listener played before (most recent first): one play each, order
    /// kept. Does nothing once anything has been counted.
    public func seed(_ songs: [Song], now: Date = Date()) {
        guard listens.isEmpty else { return }
        var seen = Set<String>()
        let fresh = songs.filter { $0.kind != .episode && seen.insert($0.videoId).inserted }.prefix(ListeningPart.mostListens)
        guard !fresh.isEmpty else { return }
        // A second apart, so that the order of the list is the order of the ties.
        book.change(collectionID) { part in
            part.listens = fresh.enumerated().map { Listen(song: $1, plays: 1, lastPlayed: now.addingTimeInterval(-Double($0))) }
        }
        didChange()
    }

    public func keepOut(_ videoId: String) {
        guard !keptOut.contains(videoId) else { return }
        book.change(collectionID) { $0.keptOut.insert(videoId) }
        didChange()
    }

    /// Takes songs the listener chose off the phone. The ones in the top list are kept out of it too, or the next play
    /// would download them again: they stay off until the listener downloads them themselves.
    public func removeDownloads(_ videoIds: Set<String>) {
        // With keeping off nothing downloads by itself, so the song stays in the list.
        let inTop = keepsTopDownloaded ? videoIds.intersection(top.map(\.id)) : []
        downloads.remove(videoIds)
        guard !inTop.isEmpty else { return }
        book.change(collectionID) { $0.keptOut.formUnion(inTop) }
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
    static func ranked(
        _ listens: [Listen], keptOut: Set<String>, standalone: Set<String>, leavesOutBengali: Bool = false
    ) -> [Listen] {
        let allowed = listens.filter { listen in
            listen.song.isAvailable
                && (standalone.contains(listen.id) || !(keptOut.contains(listen.id) || leavesOutBengali && isBengali(listen.song)))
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
        // On the Downloads page a second account's list has to be told from the first one's.
        var title = "My Top 100"
        if collectionID != Self.topCollectionID, case .handle(let handle, _) = book.part.owner { title += " · \(handle)" }
        let collection = DownloadCollection(id: collectionID, kind: .playlist, title: title)
        let songs = keepsTopDownloaded ? top.map(\.song) : []
        downloads.sync(songs, as: collection)
    }

    private func save() {
        guard let fileURL, let data = try? JSONEncoder().encode(book) else { return }
        if isOldFile {
            let copy = fileURL.deletingLastPathComponent().appending(path: Self.oldCopy)
            try? FileManager.default.copyItem(at: fileURL, to: copy)
            // Without its copy the old file stays as it is; the next change tries again.
            func isThere(_ file: URL) -> Bool { FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) }
            if isThere(fileURL), !isThere(copy) { return }
            isOldFile = false
        }
        try? data.write(to: fileURL, options: .atomic)
    }
}
