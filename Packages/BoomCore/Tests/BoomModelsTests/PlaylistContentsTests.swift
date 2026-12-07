import Testing
@testable import BoomModels

/// A `MusicAPI` that serves one playlist in pages; everything else is out of scope for these tests.
private struct PagedPlaylistAPI: MusicAPI {
    var first: PlaylistPage
    var pages: [String: SongsContinuation] = [:]
    var failOn: String?
    /// Every `addToPlaylist` call's video ids.
    let sent = Sent()

    final class Sent: @unchecked Sendable {
        var calls: [[String]] = []
    }

    func playlist(id: String) async throws -> PlaylistPage { first }
    func playlistContinuation(_ token: String) async throws -> SongsContinuation {
        if token == failOn { throw MusicAPIError.network("down") }
        guard let page = pages[token] else { throw MusicAPIError.unreadable("no page") }
        return page
    }

    func searchSuggestions(_ input: String) async throws -> [SearchSuggestion] { [] }
    func search(_ query: String, filter: SearchFilter?) async throws -> SearchResults { SearchResults(query: query) }
    func searchContinuation(_ token: String) async throws -> SongsOrItemsContinuation { fatalError() }
    func home(chip: Chip?) async throws -> BrowsePage { BrowsePage() }
    func explore() async throws -> BrowsePage { BrowsePage() }
    func charts(country: String?) async throws -> BrowsePage { BrowsePage() }
    func moodsAndGenres() async throws -> [ChipGroup] { [] }
    func browse(_ endpoint: BrowseEndpoint) async throws -> BrowsePage { BrowsePage() }
    func browseContinuation(_ token: String) async throws -> BrowsePage { BrowsePage() }
    func album(id: String) async throws -> AlbumPage { fatalError() }
    func artist(id: String) async throws -> ArtistPage { fatalError() }
    func watchQueue(_ endpoint: WatchEndpoint) async throws -> WatchQueue { fatalError() }
    func watchQueueContinuation(_ token: String) async throws -> SongsContinuation { fatalError() }
    func lyrics(browseId: String) async throws -> Lyrics { fatalError() }
    func related(browseId: String) async throws -> [Shelf] { [] }
    func account() async throws -> Account? { nil }
    func library(_ section: LibrarySection) async throws -> BrowsePage { BrowsePage() }
    func likedSongs() async throws -> PlaylistPage { fatalError() }
    func history() async throws -> BrowsePage { BrowsePage() }
    func rate(videoId: String, _ status: LikeStatus) async throws {}
    func ratePlaylist(id: String, _ status: LikeStatus) async throws {}
    func subscribe(channelId: String, _ subscribed: Bool) async throws {}
    func sendLibraryFeedback(token: String) async throws {}
    func createPlaylist(title: String, description: String, privacy: PlaylistPrivacy, videoIds: [String])
        async throws -> String { "" }
    func deletePlaylist(id: String) async throws {}
    func editPlaylist(id: String, title: String?, description: String?, privacy: PlaylistPrivacy?) async throws {}
    func addToPlaylist(id: String, videoIds: [String]) async throws { sent.calls.append(videoIds) }
    func removeFromPlaylist(id: String, songs: [Song]) async throws {}
}

private func songs(_ ids: String...) -> [Song] { ids.map { Song(videoId: $0, title: $0) } }
private func page(_ tracks: [Song], next: String? = nil) -> PlaylistPage {
    PlaylistPage(playlist: PlaylistItem(id: "PLx", title: "Mix"), tracks: tracks, continuation: next)
}

@Suite struct PlaylistContentsTests {
    @Test func onePage() async throws {
        let api = PagedPlaylistAPI(first: page(songs("a", "b")))
        #expect(try await api.videoIds(inPlaylist: "PLx") == ["a", "b"])
    }

    @Test func severalPages() async throws {
        let api = PagedPlaylistAPI(
            first: page(songs("a"), next: "t1"),
            pages: ["t1": SongsContinuation(songs: songs("b"), continuation: "t2"),
                    "t2": SongsContinuation(songs: songs("c", "a"), continuation: nil)])
        #expect(try await api.videoIds(inPlaylist: "PLx") == ["a", "b", "c"])
    }

    @Test func loopingContinuationThrows() async {
        let api = PagedPlaylistAPI(
            first: page(songs("a"), next: "t1"),
            pages: ["t1": SongsContinuation(songs: songs("b"), continuation: "t2"),
                    "t2": SongsContinuation(songs: songs("c"), continuation: "t1")])
        await #expect(throws: MusicAPIError.self) { try await api.videoIds(inPlaylist: "PLx") }
    }

    @Test func failedPageThrows() async {
        let api = PagedPlaylistAPI(first: page(songs("a"), next: "t1"), failOn: "t1")
        await #expect(throws: MusicAPIError.self) { try await api.videoIds(inPlaylist: "PLx") }
    }

    @Test func savingSongsAllInThePlaylistSendsNothing() async throws {
        let api = PagedPlaylistAPI(
            first: page(songs("a"), next: "t1"), pages: ["t1": SongsContinuation(songs: songs("b"), continuation: nil)])
        #expect(try await api.addMissing(["a", "b", "a"], toPlaylist: "PLx").isEmpty)
        #expect(api.sent.calls.isEmpty)
    }

    @Test func savingSendsOnlyTheMissingSongsEachOnce() async throws {
        let api = PagedPlaylistAPI(
            first: page(songs("a"), next: "t1"), pages: ["t1": SongsContinuation(songs: songs("c"), continuation: nil)])
        #expect(try await api.addMissing(["a", "b", "b", "c", "d"], toPlaylist: "PLx") == ["b", "d"])
        #expect(api.sent.calls == [["b", "d"]])
    }

    @Test func savingToAPlaylistThatCannotBeReadSendsNothing() async {
        let api = PagedPlaylistAPI(first: page(songs("a"), next: "t1"), failOn: "t1")
        await #expect(throws: MusicAPIError.self) { try await api.addMissing(["b"], toPlaylist: "PLx") }
        #expect(api.sent.calls.isEmpty)
    }
}
