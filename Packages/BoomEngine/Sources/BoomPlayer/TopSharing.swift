import BoomModels
import Foundation
import Observation

/// What this device remembers of the list in the listener's account. Kept in the listening file.
struct SharedTop: Codable, Equatable, Sendable {
    /// The account's playlist the list is written to.
    struct Playlist: Codable, Equatable, Sendable {
        var id: String
        /// Whether our marker was ever read back from it.
        var wasSeen: Bool
        /// Looks in a row that did not find it, or not its marker.
        var missed = 0
    }

    var device = Self.newDevice()
    /// The version of this device's record it last tried to write.
    var tried = 0
    /// The browser profile the list was first read in. Nil before the first look, and in a file of an earlier version whose
    /// account was signed out: what is remembered then counts until an account has been read, and gives way to it.
    var account: String?
    var playlist: Playlist?
    /// Every playlist of ours in the account (two devices can each make one).
    var ours: Set<String> = []
    /// The other devices' newest good records.
    var others: [TopRecord] = []
    /// Songs of those records, for the ones this device never played.
    var songs: [String: Song] = [:]
    /// How often a song was sent to the playlist without being found in it afterwards. At `maxTries` it is left.
    var adds: [String: Int] = [:]
    /// How often a song's title was asked for in vain.
    var asked: [String: Int] = [:]
    /// The records (device to version) of the last text written, until a look finds them.
    var wrote: [String: Int] = [:]
    /// Texts in a row that did not come back.
    var unkept = 0
    var pausedUntil: Date?
    var lookedAt: Date?
    /// Why the last look failed: a `TopSharing.Problem`. A plain word, so that a new one never costs the rest.
    var problem: String?
    /// The kept-out songs this device's record named when it was last read. They stay named: the other devices cut such
    /// songs first, and one that nobody names any more would come back with them.
    var named: [String]?

    static let maxTries = 3

    static func newDevice() -> String {
        String((0..<8).map { _ in "abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789".randomElement() ?? "a" })
    }
}

/// Keeps "My Top 100" the same on all of the listener's devices, through one private playlist in their own account.
///
/// `ListeningStore` owns the counts and the list; this only reads the other devices' records from the account and
/// writes this device's own. A look that fails up to and including that writing leaves the list and the downloads as
/// they were. The playlist's songs are tidied afterwards, and nothing that happens with them undoes the exchange.
@MainActor
@Observable
public final class TopSharing {
    /// How the sharing stands, for the page's footer.
    public enum Status: Sendable, Equatable {
        case off
        case signedOut
        /// Not looked yet.
        case waiting
        case shared(devices: Int, checked: Date)
        case failed(Problem)
    }

    public enum Problem: String, Sendable {
        case unreachable
        /// The service does not give our text back: nothing is written for some hours.
        case notKept
        /// A later version of the app wrote the list.
        case newerApp
    }

    private enum Stop: Error {
        /// The account changed, or sharing was switched off.
        case changed
        case problem(Problem)
    }

    /// The account a look began with.
    private struct Visit {
        var account: String
        var revision: Int
        /// The part of the listening that belongs to it.
        var part: String
    }

    /// Our playlist as it stands in the account.
    private struct Kept {
        var id: String
        var records: [TopRecord]
        var tracks: [Song]
    }

    /// What a look read: our playlist (nil when the account has none and one is to be made), and what the other devices
    /// play, which reaches the list and the downloads only when the whole look went well.
    private struct Reading {
        var kept: Kept?
        var others: [TopRecord]
        var songs: [String: Song]
    }

    @ObservationIgnored private let api: any MusicAPI
    @ObservationIgnored private let session: SessionStore
    @ObservationIgnored private let listening: ListeningStore
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var isLooking = false
    @ObservationIgnored private var didStart = false
    /// When the last look began, good or not.
    @ObservationIgnored private var lastTry: Date?

    static let title = "My Top 100"
    private static let maxSongQuestions = 20
    private static let maxPages = 1000

    public init(api: any MusicAPI, session: SessionStore, listening: ListeningStore, now: @escaping () -> Date = Date.init) {
        self.api = api
        self.session = session
        self.listening = listening
        self.now = now
    }

    public var status: Status {
        guard listening.sharesTop else { return .off }
        guard session.isSignedIn else { return .signedOut }
        let shared = listening.shared
        if let problem = shared.problem { return .failed(Problem(rawValue: problem) ?? .unreachable) }
        guard let checked = shared.lookedAt else { return .waiting }
        return .shared(devices: shared.others.count + 1, checked: checked)
    }

    // MARK: When

    /// Looks at every sign-in and change of account, when sharing is switched on, and from time to time while the app
    /// runs. Once.
    public func start() {
        guard !didStart else { return }
        didStart = true
        let session = session, listening = listening
        Task { [weak self] in
            var seen: (Int, Bool, Bool, String)?
            for await state in Observations({
                (session.revision, session.isSignedIn, listening.sharesTop, listening.collectionID)
            }) {
                guard let self else { return }
                // Also told when all four stayed the same: every look writes into the file the last one comes from.
                if let seen, seen == state { continue }
                seen = state
                // Not awaited: a look that runs notices the change itself and starts over.
                Task { await self.look() }
            }
        }
        Task { [weak self] in
            while true {
                try? await Task.sleep(for: .seconds(600), tolerance: .seconds(60))
                guard let self else { return }
                if self.isDue { await self.look() }
            }
        }
    }

    /// At a turn of the ten-minute clock: something was played or went wrong since, or half an hour has gone by.
    var isDue: Bool {
        guard !listening.hasNewsForAccount, let lastTry else { return true }
        return now().timeIntervalSince(lastTry) >= 29 * 60
    }

    /// The app came to the front, or the page opened: looks unless that was done in the last two minutes. The look goes
    /// on when the page closes.
    public func lookSoon() {
        if let lastTry, now().timeIntervalSince(lastTry) < 120 { return }
        Task { await look() }
    }

    /// On an account's first day its list starts from its history. Only once it is known that no other device has a list for
    /// it: the made-up plays would count on all of them.
    public func startFromHistory() async {
        guard session.account != nil, listening.listens.isEmpty, listening.top.isEmpty else { return }
        switch status {
        case .signedOut, .waiting, .failed(.unreachable): return
        case .off, .shared, .failed(.notKept), .failed(.newerApp): break
        }
        let part = listening.collectionID
        guard let history = try? await api.history(), listening.collectionID == part else { return }
        listening.seed(history.shelves.flatMap(\.items).compactMap { item in
            if case .song(let song) = item { song } else { nil }
        })
        // A look changes the status, which starts this again: without a song from the history that would never end.
        guard !listening.listens.isEmpty else { return }
        await look()
    }

    // MARK: One look

    /// Reads the other devices' records from the account and writes what differs.
    public func look() async {
        guard !isLooking else { return }
        isLooking = true
        defer { isLooking = false }
        var began: (revision: Int, part: String)
        repeat {
            began = (session.revision, listening.collectionID)
            await lookOnce()
        } while began != (session.revision, listening.collectionID)
    }

    private func lookOnce() async {
        guard listening.sharesTop, session.isSignedIn else { return }
        lastTry = now()
        let revision = session.revision
        // Only a known account may be written to: what is counted here may belong to a part that this device has already.
        if session.account == nil { await session.refreshAccount() }
        guard session.revision == revision, let account = session.accounts.first(where: \.isActive)?.id else { return }
        let visit = Visit(account: account, revision: revision, part: listening.collectionID)
        do {
            guard session.account != nil else { throw Stop.problem(.unreachable) }
            let reading = try await read(visit)
            listening.hasNewsForAccount = false
            let written = try await write(reading, visit)
            update(visit) {
                $0.others = reading.others
                $0.songs = reading.songs
                $0.lookedAt = now()
                $0.problem = nil
            }
            guard let written else { return }
            do {
                try await tidy(written.playlist, reading.kept, written.records, visit)
            } catch {
                // The lists are exchanged: the songs wait for the next look.
                listening.hasNewsForAccount = true
            }
        } catch {
            listening.hasNewsForAccount = true
            switch error {
            case Stop.changed, is CancellationError: break
            case Stop.problem(let problem): update(visit) { $0.problem = problem.rawValue }
            default: update(visit) { $0.problem = Problem.unreachable.rawValue }
            }
        }
    }

    /// Before every request and after every answer: still the same account, and still wanted.
    private func check(_ visit: Visit) throws {
        try Task.checkCancellation()
        guard listening.sharesTop, session.isSignedIn, session.revision == visit.revision, listening.collectionID == visit.part
        else { throw Stop.changed }
    }

    private func update(_ visit: Visit, _ change: (inout SharedTop) -> Void) {
        listening.updateShared(of: visit.part, change)
    }

    private func ask<Answer: Sendable>(_ visit: Visit, _ request: () async throws -> Answer) async throws -> Answer {
        try check(visit)
        let answer = try await request()
        try check(visit)
        return answer
    }

    /// The service understood the request and said no, or has nothing there: asking again gives the same answer.
    private static func isRefusal(_ error: any Error) -> Bool {
        switch error {
        case MusicAPIError.unreadable: true
        case MusicAPIError.network(let text): text.contains("HTTP 400") || text.contains("HTTP 404")
        default: false
        }
    }

    // MARK: Reading

    /// Reads everything the look needs, and remembers what the next look needs of it.
    private func read(_ visit: Visit) async throws -> Reading {
        var next = listening.shared
        let isNewAccount = next.account == nil
        if isNewAccount {
            // The first look: records of an account that is gone give way to this one's, all at once below.
            next = SharedTop(device: next.device, tried: next.tried, account: visit.account)
        }
        let listed = try await api.ownPlaylists { try self.check(visit) }
        var pages: [(id: String, page: PlaylistPage)] = []
        var isReadable = false
        let titled = listed.filter { $0.title.trimmingCharacters(in: .whitespacesAndNewlines) == Self.title }
        var candidates = Set(titled.map { PlaylistIndex.plain($0.id) }).sorted()
        // The remembered one comes last when it was renamed, so that the devices do not stay apart.
        if let id = next.playlist?.id, !candidates.contains(id) { candidates.append(id) }
        for id in candidates {
            let page: PlaylistPage
            do {
                page = try await ask(visit) { try await self.api.playlist(id: id) }
            } catch where Self.isRefusal(error)
                && !(id == next.playlist?.id && listed.contains(where: { PlaylistIndex.plain($0.id) == id })) {
                continue
            }
            if id == next.playlist?.id { isReadable = true }
            guard page.isEditable, SharedTopText.isOurs(page.description) else { continue }
            if SharedTopText.isNewer(page.description) { throw Stop.problem(.newerApp) }
            pages.append((id, page))
        }

        var kept: Kept?
        if let first = pages.first {
            var tracks = first.page.tracks
            var token = first.page.continuation
            var seen = Set<String>()
            while let current = token {
                guard seen.insert(current).inserted, seen.count <= Self.maxPages else {
                    throw MusicAPIError.unreadable("playlist continuation does not end")
                }
                let more = try await ask(visit) { try await self.api.playlistContinuation(current) }
                tracks += more.songs
                token = more.continuation
            }
            kept = Kept(id: first.id, records: SharedTopText.read(first.page.description), tracks: tracks)
        }

        let found = SharedTopText.newest(pages.flatMap { SharedTopText.read($0.page.description) })
        next.take(found, inPlaylist: kept?.records, holdsOwn: listening.hasRecord(beside: found.filter { $0.device != next.device }), now: now())
        if let copy = kept?.records.first(where: { $0.device == next.device }) { next.named = copy.out }
        let stop = next.settle(on: kept?.id, isReadable: isReadable)
        next.ours = Set(pages.map(\.id) + [next.playlist?.id].compactMap { $0 })

        // Titles and covers of the songs only the other devices know.
        var own = listening.ownRecord(version: 0, others: next.others)
        own.device = next.device
        let known = Set(listening.listens.filter(\.song.isAvailable).map(\.id))
        let mentioned = Set(next.others.flatMap(\.songs).map(\.id)).subtracting(known)
        for track in pages.flatMap(\.page.tracks) + (kept?.tracks ?? []) where mentioned.contains(track.videoId) {
            next.songs[track.videoId] = Self.plain(track)
        }
        next.songs = next.songs.filter { mentioned.contains($0.key) }
        next.asked = next.asked.filter { mentioned.contains($0.key) && next.songs[$0.key] == nil }
        let unknown = SharedTopMerge.list([own] + next.others).map(\.id).filter {
            mentioned.contains($0) && next.songs[$0] == nil && (next.asked[$0] ?? 0) < SharedTop.maxTries
        }
        for id in unknown.prefix(Self.maxSongQuestions) {
            do {
                let queue = try await ask(visit) { try await self.api.watchQueue(WatchEndpoint(videoId: id)) }
                next.songs[id] = queue.songs.first { $0.videoId == id }.map(Self.plain)
            } catch where Self.isRefusal(error) {}
            if next.songs[id] == nil { next.asked[id, default: 0] += 1 }
        }

        try check(visit)
        let reading = Reading(kept: kept, others: next.others, songs: next.songs)
        let isPaused = next.pausedUntil.map { $0 > now() } ?? false
        update(visit) { shared in
            // Records of the account before must not be left beside the new account's name. With nothing to write, the
            // look ends here, and what it read counts.
            if !isNewAccount, stop == nil, !isPaused {
                next.others = shared.others
                next.songs = shared.songs
            }
            shared = next
        }
        if let stop { throw Stop.problem(stop) }
        if isPaused { throw Stop.problem(.notKept) }
        return reading
    }

    /// A track without what belongs to its place in the playlist.
    private static func plain(_ track: Song) -> Song {
        var song = track
        song.setVideoId = nil
        song.playsText = nil
        return song
    }

    // MARK: Writing

    /// Writes the text when it differs, or makes the playlist with it. The songs come after, in `tidy`.
    /// - Returns: The playlist and the records it now holds; nil when there is no record at all.
    private func write(_ reading: Reading, _ visit: Visit) async throws -> (playlist: String, records: [TopRecord])? {
        let shared = listening.shared
        let kept = reading.kept
        let holdsOwn = listening.hasRecord(beside: reading.others)
        var own = listening.ownRecord(version: 0, others: reading.others)
        let copy = kept?.records.first { $0.device == shared.device }
        if let copy, copy.hasSameContent(as: own) {
            own = copy
        } else {
            own.version = max(Int(now().timeIntervalSince1970), shared.tried + 1, (copy?.version ?? 0) + 1)
        }
        let records = (!holdsOwn && copy == nil ? [] : [own]) + reading.others
        guard !records.isEmpty else { return nil }
        let text = SharedTopText.write(records)
        let written = Dictionary(records.map { ($0.device, $0.version) }, uniquingKeysWith: { first, _ in first })

        guard let kept else {
            update(visit) { $0.tried = max($0.tried, own.version) }
            let id = PlaylistIndex.plain(try await ask(visit) {
                try await self.api.createPlaylist(title: Self.title, description: text, privacy: .private, videoIds: [])
            })
            update(visit) {
                $0.playlist = .init(id: id, wasSeen: false)
                $0.ours.insert(id)
                $0.wrote = written
            }
            return (id, records)
        }

        if Set(kept.records.map(\.text)) != Set(records.map(\.text)) {
            update(visit) { $0.tried = max($0.tried, own.version) }
            try await ask(visit) {
                try await self.api.editPlaylist(id: kept.id, title: nil, description: text, privacy: nil)
            }
            update(visit) { $0.wrote = written }
        }
        return (kept.id, records)
    }

    /// Sends the missing songs, then takes away what left the list. Which songs belong comes from the records alone, or
    /// two devices would undo each other's work for ever.
    private func tidy(_ playlist: String, _ kept: Kept?, _ records: [TopRecord], _ visit: Visit) async throws {
        let wanted = SharedTopMerge.list(records).map(\.id)
        let tracks = kept?.tracks ?? []
        // Suggested songs under a short playlist have no place in it. (Without any place given, all count as in it.)
        let placed = tracks.filter { $0.setVideoId != nil }
        let present = Set((placed.isEmpty ? tracks : placed).map(\.videoId))
        update(visit) { shared in
            shared.adds = shared.adds.filter { wanted.contains($0.key) && !present.contains($0.key) }
        }
        try await add(wanted.filter { !present.contains($0) }, to: playlist, visit)

        // Only songs of a list go: any other track may be an official video under its other id, or put in by hand.
        // shortcut: such a video that leaves the list stays in the playlist, until we learn its other id.
        let mentioned = (records + (kept?.records ?? [])).flatMap { $0.songs.map(\.id) + $0.out }
        let known = listening.keptOut.union(listening.listens.map(\.id)).union(mentioned)
        var staying = Set(wanted)
        let surplus = placed.filter { known.contains($0.videoId) && staying.remove($0.videoId) == nil }
        if !surplus.isEmpty {
            try await ask(visit) { try await self.api.removeFromPlaylist(id: playlist, songs: surplus) }
        }
    }

    /// Sends songs to the playlist. A batch the service refuses is halved until the refused song is alone; that one is
    /// remembered and left.
    private func add(_ ids: [String], to playlist: String, _ visit: Visit) async throws {
        let tries = listening.shared.adds
        var batches = [ids.filter { (tries[$0] ?? 0) < SharedTop.maxTries }].filter { !$0.isEmpty }
        let isSingle = batches.first?.count == 1
        var sent: [String] = []
        var refused: [String] = []
        // Runs when a request fails too: what was sent stays known.
        defer {
            // When it refuses everything, the fault may not be the songs': they get another chance.
            let strikes = sent.isEmpty && !isSingle ? 1 : SharedTop.maxTries
            if !(sent.isEmpty && refused.isEmpty) {
                update(visit) { shared in
                    for id in sent { shared.adds[id, default: 0] += 1 }
                    for id in refused { shared.adds[id, default: 0] += strikes }
                }
            }
        }
        while let batch = batches.popLast() {
            do {
                try await ask(visit) { try await self.api.addToPlaylist(id: playlist, videoIds: batch) }
                sent += batch
            } catch where Self.isRefusal(error) {
                if batch.count == 1 {
                    refused += batch
                    if sent.isEmpty, refused.count >= 5 { throw error }
                } else {
                    let half = batch.count / 2
                    batches.append(Array(batch[half...]))
                    batches.append(Array(batch[..<half]))
                }
            }
        }
    }
}

// The moves of what is remembered, without the network.
extension SharedTop {
    /// Takes in the records a look found. One that is missing, damaged or older never removes what is remembered.
    /// - Parameters:
    ///   - inPlaylist: The records of the playlist this device writes to, nil when it was not found.
    ///   - holdsOwn: Whether this device has a record of its own to write.
    mutating func take(_ found: [TopRecord], inPlaylist: [TopRecord]?, holdsOwn: Bool, now: Date) {
        if let inPlaylist, !wrote.isEmpty {
            let there = Dictionary(inPlaylist.map { ($0.device, $0.version) }, uniquingKeysWith: { first, _ in first })
            let isKept = wrote.allSatisfy { there[$0.key] ?? -1 >= $0.value }
            // Another device that wrote over ours is not the service's doing.
            let isAnothers = there.contains { wrote[$0.key] ?? -1 < $0.value }
            unkept = isKept || isAnothers ? 0 : unkept + 1
            wrote = [:]
            if unkept >= 2 {
                unkept = 0
                pausedUntil = now.addingTimeInterval(6 * 3600)
            }
        }
        // A record of mine that I never wrote: this library is a copy of another device's.
        if let mine = found.first(where: { $0.device == device }), mine.version > tried { device = Self.newDevice() }
        let limit = holdsOwn ? SharedTopText.maxOthers : SharedTopText.maxOthers + 1
        others = Array(SharedTopText.newest(found.filter { $0.device != device } + others).prefix(limit))
        // Texts of versions before 1.1 can be so full that there is no room for this device: the oldest record gives way.
        while !others.isEmpty,
              SharedTopText.write(others).utf8.count + (holdsOwn ? SharedTopText.newcomer : 0) > SharedTopText.maxLength {
            others.removeLast()
        }
    }

    /// Settles which playlist is written to. Without one of ours a new one may be made when this returns nil and
    /// `playlist` is nil; a playlist this device made or saw may only be hidden for a while, so it is waited for.
    /// - Parameters:
    ///   - found: The smallest id of the account's playlists that are ours.
    ///   - isReadable: Whether the remembered playlist is there, ours or not.
    /// - Returns: Why nothing may be written now.
    mutating func settle(on found: String?, isReadable: Bool) -> TopSharing.Problem? {
        if let found {
            playlist = Playlist(id: found, wasSeen: true)
            return nil
        }
        guard var waited = playlist else { return nil }
        waited.missed += 1
        // Ours never came back with its marker: the service does not keep it, and another one would fare no better.
        let isUseless = isReadable && !waited.wasSeen
        if waited.missed >= 2, !isUseless {
            playlist = nil
            wrote = [:]
            return nil
        }
        playlist = waited
        return isUseless ? .notKept : .unreachable
    }
}

extension MusicAPI {
    /// The listener's own playlists (not "Liked music" and the like), each once. Throws unless every page of the list
    /// was read, so that nobody decides on a part of it.
    /// - Parameter check: Called around every request; what it throws ends the reading.
    @MainActor
    func ownPlaylists(check: () throws -> Void = {}) async throws -> [PlaylistItem] {
        try check()
        var page = try await library(.playlists)
        try check()
        var items = page.shelves.flatMap(\.items)
        var tokens = Set<String>()
        while let token = page.continuation {
            guard tokens.insert(token).inserted, tokens.count <= 1000 else {
                throw MusicAPIError.unreadable("library continuation does not end")
            }
            page = try await browseContinuation(token)
            try check()
            items += page.shelves.flatMap(\.items)
        }
        var seen = Set<String>()
        return items.compactMap { item in
            guard case .playlist(let playlist) = item else { return nil }
            let id = PlaylistIndex.plain(playlist.id)
            return id.hasPrefix("PL") && seen.insert(id).inserted ? playlist : nil
        }
    }
}
