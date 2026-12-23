import BoomModels
import Foundation
@testable import BoomPlayer

/// Song ids are 11 characters: a short name filled up with dashes.
func vid(_ name: String) -> String { String((name + "-----------").prefix(11)) }

func sharedSong(_ name: String, title: String? = nil) -> Song {
    Song(videoId: vid(name), title: title ?? "Song \(name)", artists: [ArtistRef(name: "Someone")])
}

/// Made-up YouTube Music accounts, shared by the devices of a test. Used by one request at a time.
final class MadeUpService: @unchecked Sendable {
    struct Playlist {
        var title: String
        var description: String
        var privacy: PlaylistPrivacy = .private
        var tracks: [Song] = []
        var isListed = true
        var isEditable = true
    }

    /// Google account to playlist id to playlist.
    var accounts: [String: [String: Playlist]] = [:]
    var refusedSongs: Set<String> = []
    /// A song's id to the one the playlist lists it under, as the service does with an official video.
    var otherIDs: [String: String] = [:]
    /// Songs `watchQueue` cannot say anything about.
    var unknownSongs: Set<String> = []
    /// What the service makes of a description that is written to it.
    var keepsText: (String) -> String = { $0 }
    var listsNewPlaylists = true
    /// Accounts whose name cannot be fetched now, and accounts without a handle.
    var unknownAccounts: Set<String> = []
    var accountsWithoutHandle: Set<String> = []
    /// Every account's history of plays before the app.
    var history: [Song] = []
    /// Playlists that are listed but cannot be opened.
    var refusedPlaylists: Set<String> = []
    /// Every write that reached the service, "account create id" and so on.
    var writes: [String] = []
    var requests = 0
    /// The request with this number (counted from `requests` = 0) fails, before it does anything.
    var failing: (number: Int, error: MusicAPIError)?
    /// Runs while the request with this number is on its way: it was sent as the account before, and answered after.
    var onRequest: (@Sendable (Int) async -> Void)?
    /// Runs once before the next write of this kind is carried out.
    var beforeWrite: (kind: String, work: @Sendable () async -> Void)?
    private var nextTrack = 0
    private var nextPlaylist = 0
    static let pageSize = 40

    func playlists(_ account: String = "google-1") -> [String: Playlist] { accounts[account] ?? [:] }

    /// The one playlist of ours, by its marker.
    func ours(_ account: String = "google-1") -> (id: String, playlist: Playlist)? {
        playlists(account).filter { SharedTopText.isOurs($0.value.description) }.min { $0.key < $1.key }
            .map { (id: $0.key, playlist: $0.value) }
    }

    func count() throws {
        defer { requests += 1 }
        if let failing, failing.number == requests { throw failing.error }
    }

    func willWrite(_ kind: String) async {
        guard let hook = beforeWrite, hook.kind == kind else { return }
        beforeWrite = nil
        await hook.work()
    }

    func track(_ id: String) -> Song {
        nextTrack += 1
        var song = sharedSong(id.trimmingCharacters(in: ["-"]))
        song.videoId = id
        song.setVideoId = "set\(nextTrack)"
        return song
    }

    func newID() -> String {
        nextPlaylist += 1
        return "PLnew\(nextPlaylist)"
    }
}

/// The service as one device sees it: with the account that is active there.
final class DeviceAPI: MusicAPI, @unchecked Sendable {
    let service: MadeUpService
    let backend: ProfilesBackend

    init(service: MadeUpService, backend: ProfilesBackend) {
        self.service = service
        self.backend = backend
    }

    private func signedIn() async throws -> String {
        try service.count()
        guard let account = await backend.activeAccount else { throw MusicAPIError.signedOut }
        await service.onRequest?(service.requests - 1)
        return account
    }

    private func change(_ account: String, _ id: String, _ kind: String, _ work: (inout MadeUpService.Playlist) -> Void) throws {
        guard var playlist = service.accounts[account]?[id], playlist.isEditable else {
            throw MusicAPIError.network("browse/edit_playlist: HTTP 404")
        }
        work(&playlist)
        service.accounts[account]?[id] = playlist
        service.writes.append("\(account) \(kind) \(id)")
    }

    /// Two pages: the second one holds all but the first playlist.
    func library(_ section: LibrarySection) async throws -> BrowsePage {
        let account = try await signedIn()
        return page(Array(listed(account).prefix(1)), continuation: "library#2")
    }

    func browseContinuation(_ token: String) async throws -> BrowsePage {
        let account = try await signedIn()
        return page(Array(listed(account).dropFirst()), continuation: nil)
    }

    private func listed(_ account: String) -> [PlaylistItem] {
        service.playlists(account).filter(\.value.isListed).sorted { $0.key < $1.key }
            .map { PlaylistItem(id: $0.key, title: $0.value.title) }
    }

    private func page(_ items: [PlaylistItem], continuation: String?) -> BrowsePage {
        BrowsePage(shelves: [Shelf(id: "p", title: "Playlists", layout: .list, items: items.map(MusicItem.playlist))],
                   continuation: continuation)
    }

    func playlist(id: String) async throws -> PlaylistPage {
        let account = try await signedIn()
        if service.refusedPlaylists.contains(id) { throw MusicAPIError.network("browse: HTTP 404") }
        guard let playlist = service.playlists(account)[id] else { throw MusicAPIError.unreadable("no header") }
        return PlaylistPage(
            playlist: PlaylistItem(id: id, title: playlist.title), description: playlist.description,
            tracks: Array(playlist.tracks.prefix(MadeUpService.pageSize)),
            continuation: playlist.tracks.count > MadeUpService.pageSize ? "\(id)#\(MadeUpService.pageSize)" : nil,
            isEditable: playlist.isEditable)
    }

    func playlistContinuation(_ token: String) async throws -> SongsContinuation {
        let account = try await signedIn()
        let parts = token.split(separator: "#")
        let tracks = service.playlists(account)[String(parts[0])]?.tracks ?? []
        let from = Int(parts[1]) ?? 0, to = from + MadeUpService.pageSize
        return SongsContinuation(
            songs: Array(tracks.dropFirst(from).prefix(MadeUpService.pageSize)),
            continuation: tracks.count > to ? "\(parts[0])#\(to)" : nil)
    }

    func createPlaylist(title: String, description: String, privacy: PlaylistPrivacy, videoIds: [String]) async throws -> String {
        let account = try await signedIn()
        await service.willWrite("create")
        let id = service.newID()
        service.accounts[account, default: [:]][id] = .init(
            title: title, description: service.keepsText(description), privacy: privacy,
            tracks: videoIds.map(service.track), isListed: service.listsNewPlaylists)
        service.writes.append("\(account) create \(id)")
        return id
    }

    func editPlaylist(id: String, title: String?, description: String?, privacy: PlaylistPrivacy?) async throws {
        let account = try await signedIn()
        await service.willWrite("text")
        try change(account, id, "text") { playlist in
            if let description { playlist.description = service.keepsText(description) }
            if let title { playlist.title = title }
            if let privacy { playlist.privacy = privacy }
        }
    }

    func addToPlaylist(id: String, videoIds: [String]) async throws {
        let account = try await signedIn()
        await service.willWrite("add")
        guard service.refusedSongs.isDisjoint(with: videoIds) else { throw MusicAPIError.unreadable("edit playlist: STATUS_FAILED") }
        // A song that is there already, under either of its ids, or twice in the batch: nothing of it is added.
        var there = Set(service.playlists(account)[id]?.tracks.map(\.videoId) ?? [])
        let listed = videoIds.map { service.otherIDs[$0] ?? $0 }
        for (sent, other) in zip(videoIds, listed) {
            guard !there.contains(sent), !there.contains(other) else { throw MusicAPIError.unreadable("edit playlist: STATUS_FAILED") }
            there.formUnion([sent, other])
        }
        try change(account, id, "add") { $0.tracks += listed.map(service.track) }
    }

    func removeFromPlaylist(id: String, songs: [Song]) async throws {
        let account = try await signedIn()
        await service.willWrite("remove")
        try change(account, id, "remove") { playlist in
            playlist.tracks.removeAll { track in songs.contains { $0.setVideoId == track.setVideoId } }
        }
    }

    func watchQueue(_ endpoint: WatchEndpoint) async throws -> WatchQueue {
        try service.count()
        guard let id = endpoint.videoId, !service.unknownSongs.contains(id) else { throw MusicAPIError.unreadable("no queue") }
        return WatchQueue(songs: [service.track(id)], currentIndex: 0)
    }

    func deletePlaylist(id: String) async throws { throw MusicAPIError.unreadable("nothing may delete a playlist") }

    func searchSuggestions(_ input: String) async throws -> [SearchSuggestion] { [] }
    func search(_ query: String, filter: SearchFilter?) async throws -> SearchResults { SearchResults(query: query) }
    func searchContinuation(_ token: String) async throws -> SongsOrItemsContinuation { .init(items: [], continuation: nil) }
    func home(chip: Chip?) async throws -> BrowsePage { BrowsePage() }
    func explore() async throws -> BrowsePage { BrowsePage() }
    func charts(country: String?) async throws -> BrowsePage { BrowsePage() }
    func moodsAndGenres() async throws -> [ChipGroup] { [] }
    func browse(_ endpoint: BrowseEndpoint) async throws -> BrowsePage { BrowsePage() }
    func album(id: String) async throws -> AlbumPage { AlbumPage(album: AlbumItem(id: id, title: id)) }
    func artist(id: String) async throws -> ArtistPage { ArtistPage(artist: ArtistItem(id: id, name: id)) }
    func watchQueueContinuation(_ token: String) async throws -> SongsContinuation { .init(songs: [], continuation: nil) }
    func lyrics(browseId: String) async throws -> Lyrics { Lyrics(lines: []) }
    func related(browseId: String) async throws -> [Shelf] { [] }
    /// Not counted among the requests: the session asks for it on its own.
    func account() async throws -> Account? {
        guard let account = await backend.activeAccount else { return nil }
        guard !service.unknownAccounts.contains(account) else { throw MusicAPIError.network("down") }
        return Account(name: account, handle: service.accountsWithoutHandle.contains(account) ? nil : "@" + account)
    }
    func likedSongs() async throws -> PlaylistPage { PlaylistPage(playlist: PlaylistItem(id: "LM", title: "Liked")) }
    func history() async throws -> BrowsePage {
        BrowsePage(shelves: [Shelf(id: "h", title: "Today", layout: .list, items: service.history.map(MusicItem.song))])
    }
    func rate(videoId: String, _ status: LikeStatus) async throws {}
    func ratePlaylist(id: String, _ status: LikeStatus) async throws {}
    func subscribe(channelId: String, _ subscribed: Bool) async throws {}
    func sendLibraryFeedback(token: String) async throws {}
}

/// Browser profiles, each signed in to a Google account or to none.
@MainActor
final class ProfilesBackend: SessionBackend {
    var state: BackendState = .ready
    var onChange: (@MainActor () -> Void)?
    let profileLimit = 3
    /// Profile to Google account, in this order.
    var signedIn: [(profile: String, account: String)]
    var active: String

    init(account: String?) {
        signedIn = account.map { [("default", $0)] } ?? []
        active = "default"
    }

    var activeAccount: String? { signedIn.first { $0.profile == active }?.account }
    var isSignedIn: Bool { activeAccount != nil }
    var profiles: [SessionProfile] {
        let ids = signedIn.map(\.profile)
        return (ids.contains(active) ? ids : ids + [active]).map { id in
            SessionProfile(id: id, isSignedIn: ids.contains(id), isActive: id == active)
        }
    }

    func signIn(_ account: String, profile: String) {
        signedIn.removeAll { $0.profile == profile }
        signedIn.append((profile, account))
        active = profile
        onChange?()
    }

    func switchProfile(to id: String) {
        active = id
        onChange?()
    }

    func addProfile() -> String? { nil }

    func removeProfile(_ id: String) async {
        signedIn.removeAll { $0.profile == id }
        if id == active { active = signedIn.first?.profile ?? "default" }
        onChange?()
    }

    func didFinishSignIn(profile id: String) async {}
    func signOut() async { await removeProfile(active) }
    func reload() {}
}

/// The time all devices of a test share.
@MainActor
final class TestClock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    func pass(_ seconds: TimeInterval) { now += seconds }
}

/// One phone or Mac: its counts, its downloads (songs "arrive" at once), its sign-in and its sharing.
@MainActor
final class Device {
    let service: MadeUpService
    let clock: TestClock
    let backend: ProfilesBackend
    let session: SessionStore
    let downloads: DownloadStore
    let file: URL
    let defaults = MemoryDefaults()
    private(set) var store: ListeningStore
    private(set) var sharing: TopSharing

    init(_ service: MadeUpService, _ clock: TestClock, account: String? = "google-1", copyOf other: Device? = nil) {
        self.service = service
        self.clock = clock
        backend = ProfilesBackend(account: account)
        let api = DeviceAPI(service: service, backend: backend)
        session = SessionStore(api: api, backend: backend, defaults: defaults)
        downloads = DownloadStore(backend: nil, defaults: defaults)
        file = FileManager.default.temporaryDirectory.appending(path: "boom-shared-\(UUID().uuidString)/Listening.json")
        if let other {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.copyItem(at: other.file, to: file)
        }
        store = ListeningStore(downloads: downloads, fileURL: file, defaults: defaults, ownerDefaults: true)
        store.follow(session)
        sharing = TopSharing(api: api, session: session, listening: store, now: { clock.now })
    }

    deinit { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

    /// The app is closed and opened again.
    func restart() {
        store = ListeningStore(downloads: downloads, fileURL: file, defaults: defaults, ownerDefaults: true)
        store.follow(session)
        let clock = clock
        sharing = TopSharing(api: DeviceAPI(service: service, backend: backend), session: session, listening: store, now: { clock.now })
    }

    /// Opened again with these counts, as the app wrote them before the list was shared.
    func restart(with saved: some Encodable) throws {
        try JSONEncoder().encode(saved).write(to: file)
        restart()
    }

    func play(_ name: String, _ times: Int = 1, title: String? = nil) {
        for _ in 0..<times {
            clock.pass(1)
            store.record(sharedSong(name, title: title), at: clock.now)
        }
    }

    func look(_ times: Int = 1) async {
        for _ in 0..<times {
            clock.pass(1)
            await sharing.look()
        }
    }

    /// Signs in, and waits until the account's handle is known.
    func signIn(_ account: String, profile: String = "default") async {
        backend.signIn(account, profile: profile)
        await session.refreshAccount()
    }

    func use(_ profile: String) async {
        backend.switchProfile(to: profile)
        await session.refreshAccount()
    }

    /// "b 7" and so on, in the list's order.
    var list: [String] { store.top.map { "\($0.id.trimmingCharacters(in: ["-"])) \($0.plays)" } }
    var kept: [String] { downloads.songs(of: store.collectionID).map { $0.id.trimmingCharacters(in: ["-"]) } }
    var state: State { State(list: list, kept: kept, items: Set(downloads.items.map(\.id)), listens: store.listens, keptOut: store.keptOut) }

    struct State: Equatable {
        var list: [String]
        var kept: [String]
        var items: Set<String>
        var listens: [Listen]
        var keptOut: Set<String>
    }
}
