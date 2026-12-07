import BoomModels
import Foundation
import Testing
@testable import BoomPlayer

/// A library of playlists, each served in pages; everything else is out of scope for these tests.
private final class LibraryAPI: MusicAPI, @unchecked Sendable {
    /// Playlist id to its pages of song ids. A playlist not listed here fails to load.
    var playlists: [String: [[String]]] = [:]
    /// What the library lists, in order (defaults to every playlist).
    var listed: [String]?
    var readOnly: Set<String> = []
    var libraryError: MusicAPIError?
    var failingPlaylist: String?
    /// How `failingPlaylist` fails.
    var playlistError = MusicAPIError.network("down")
    /// What the library's second page lists, when it has one.
    var secondPage: [String]?
    /// When true, the second page points on to itself, as a library whose pages never end.
    var loopingLibrary = false
    /// How long the library read takes, so two refreshes can overlap.
    var libraryDelay: Duration = .zero

    func library(_ section: LibrarySection) async throws -> BrowsePage {
        let error = libraryError
        let ids = listed ?? playlists.keys.sorted()
        let delay = libraryDelay
        try? await Task.sleep(for: delay)
        if let error { throw error }
        return BrowsePage(shelves: [shelf(ids)], continuation: secondPage == nil ? nil : "library#2")
    }

    func browseContinuation(_ token: String) async throws -> BrowsePage {
        guard token == "library#2", let secondPage else { throw MusicAPIError.unreadable("no page") }
        return BrowsePage(shelves: [shelf(secondPage)], continuation: loopingLibrary ? token : nil)
    }

    private func shelf(_ ids: [String]) -> Shelf {
        Shelf(id: "playlists", title: "Playlists", layout: .list, items: ids.map { .playlist(PlaylistItem(id: $0, title: $0)) })
    }

    func playlist(id: String) async throws -> PlaylistPage {
        if id == failingPlaylist { throw playlistError }
        guard let pages = playlists[id] else { throw MusicAPIError.network("down") }
        return PlaylistPage(
            playlist: PlaylistItem(id: id, title: id), tracks: songs(pages[0]),
            continuation: pages.count > 1 ? "\(id)#1" : nil, isEditable: !readOnly.contains(id))
    }

    func playlistContinuation(_ token: String) async throws -> SongsContinuation {
        let parts = token.split(separator: "#")
        guard let pages = playlists[String(parts[0])], let index = Int(parts[1]) else { throw MusicAPIError.unreadable("") }
        return SongsContinuation(songs: songs(pages[index]), continuation: index + 1 < pages.count ? "\(parts[0])#\(index + 1)" : nil)
    }

    private func songs(_ ids: [String]) -> [Song] { ids.map { Song(videoId: $0, title: $0) } }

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
    func watchQueue(_ endpoint: WatchEndpoint) async throws -> WatchQueue { WatchQueue(songs: [], currentIndex: 0) }
    func watchQueueContinuation(_ token: String) async throws -> SongsContinuation { .init(songs: [], continuation: nil) }
    func lyrics(browseId: String) async throws -> Lyrics { Lyrics(lines: []) }
    func related(browseId: String) async throws -> [Shelf] { [] }
    func account() async throws -> Account? { nil }
    func likedSongs() async throws -> PlaylistPage { PlaylistPage(playlist: PlaylistItem(id: "LM", title: "Liked")) }
    func history() async throws -> BrowsePage { BrowsePage() }
    func rate(videoId: String, _ status: LikeStatus) async throws {}
    func ratePlaylist(id: String, _ status: LikeStatus) async throws {}
    func subscribe(channelId: String, _ subscribed: Bool) async throws {}
    func sendLibraryFeedback(token: String) async throws {}
    func createPlaylist(title: String, description: String, privacy: PlaylistPrivacy, videoIds: [String]) async throws -> String { "PLnew" }
    func deletePlaylist(id: String) async throws {}
    func editPlaylist(id: String, title: String?, description: String?, privacy: PlaylistPrivacy?) async throws {}
    func addToPlaylist(id: String, videoIds: [String]) async throws {}
    func removeFromPlaylist(id: String, songs: [Song]) async throws {}
}

@MainActor
@Suite struct PlaylistIndexTests {
    private let api = LibraryAPI()

    @Test func onlyTheListenersOwnPlaylistsAreIndexed() async {
        api.playlists = ["PLmine": [["a"]], "PLtheirs": [["b"]], "LM": [["c"]], "RDmix": [["d"]]]
        api.readOnly = ["PLtheirs"]
        let index = PlaylistIndex(api: api)
        await index.refresh()
        #expect(index.isSaved("a") && index.playlists(holding: "a") == ["PLmine"])
        #expect(!index.isSaved("b") && !index.isSaved("c") && !index.isSaved("d"))
    }

    @Test func aPlaylistOverSeveralPagesIsReadToTheEnd() async {
        api.playlists = ["PLlong": [["a"], ["b"], ["c"]], "PLshort": [["c"]]]
        let index = PlaylistIndex(api: api)
        await index.refresh()
        #expect(index.isSaved("a") && index.isSaved("b"))
        #expect(index.playlists(holding: "c") == ["PLlong", "PLshort"])
    }

    @Test func aLibraryThatCannotBeListedKeepsWhatWasKnown() async {
        api.playlists = ["PL1": [["a"]]]
        let index = PlaylistIndex(api: api)
        await index.refresh()
        api.playlists = ["PL1": [["x"]]]
        api.libraryError = .network("down")
        await index.refresh()
        #expect(index.isSaved("a") && !index.isSaved("x"))
    }

    @Test func everyPageOfTheLibraryIsRead() async {
        api.playlists = ["PL1": [["a"]], "PL2": [["b"]]]
        api.listed = ["PL1"]
        api.secondPage = ["PL2"]
        let index = PlaylistIndex(api: api)
        await index.refresh()
        #expect(index.playlists(holding: "a") == ["PL1"] && index.playlists(holding: "b") == ["PL2"])

        // Pages that never end are not a library read in full: what was known stays.
        api.playlists = ["PL1": [["x"]], "PL2": [["y"]]]
        api.loopingLibrary = true
        await index.refresh()
        #expect(index.isSaved("a") && index.isSaved("b") && !index.isSaved("x"))
    }

    @Test func anUnreadablePlaylistKeepsWhatWasKnownOfItAlone() async {
        api.playlists = ["PL1": [["a"]], "PL2": [["b", "shared"]], "PL3": [["c", "shared"]]]
        let index = PlaylistIndex(api: api)
        await index.refresh()

        api.playlists = ["PL1": [["x"]], "PL2": [["y"]], "PL3": [["z"]]]
        api.failingPlaylist = "PL2"
        await index.refresh()
        #expect(index.playlists(holding: "x") == ["PL1"] && index.playlists(holding: "z") == ["PL3"])
        #expect(!index.isSaved("a") && !index.isSaved("c"))
        // PL2 keeps its earlier songs, and only its own mark on them.
        #expect(index.playlists(holding: "b") == ["PL2"] && index.playlists(holding: "shared") == ["PL2"])
        #expect(!index.isSaved("y"))

        // A playlist never read before that cannot be read now adds nothing, and the rest is read as usual.
        api.failingPlaylist = "PL4"
        api.listed = ["PL1", "PL2", "PL3", "PL4"]
        await index.refresh()
        #expect(index.playlists(holding: "y") == ["PL2"] && !index.isSaved("b") && !index.isSaved("shared"))
        #expect(index.playlists(holding: "x") == ["PL1"] && index.playlists(holding: "z") == ["PL3"])
    }

    @Test func signedOutEmptiesIt() async {
        api.playlists = ["PL1": [["a"]]]
        let index = PlaylistIndex(api: api)
        await index.refresh()
        api.libraryError = .signedOut
        await index.refresh()
        #expect(!index.isSaved("a"))

        // Signed out while reading one playlist is the whole account, not that playlist.
        api.libraryError = nil
        await index.refresh()
        #expect(index.isSaved("a"))
        api.failingPlaylist = "PL1"
        api.playlistError = .signedOut
        await index.refresh()
        #expect(!index.isSaved("a"))
    }

    @Test func noteAddedMarksAtOnceAndSurvivesARefreshThatMissedIt() async {
        api.playlists = ["PL1": [["a"]]]
        let index = PlaylistIndex(api: api)
        index.noteAdded(["b", "c"], to: "VLPL1")
        #expect(index.playlists(holding: "b") == ["PL1"] && index.isSaved("c"))

        // An add made while a refresh is reading may be missing from what it read.
        api.libraryDelay = .milliseconds(100)
        let refreshing = Task { await index.refresh() }
        try? await Task.sleep(for: .milliseconds(20))
        index.noteAdded(["d"], to: "PL1")
        await refreshing.value
        #expect(index.isSaved("a") && index.isSaved("d"))
        #expect(!index.isSaved("b"))
    }

    @Test func clearForgetsEverythingAndARefreshFromBeforeItIsDropped() async {
        api.playlists = ["PL1": [["a"]]]
        let index = PlaylistIndex(api: api)
        await index.refresh()
        index.clear()
        #expect(!index.isSaved("a"))

        api.libraryDelay = .milliseconds(100)
        let old = Task { await index.refresh() }
        try? await Task.sleep(for: .milliseconds(20))
        index.clear()
        await old.value
        #expect(!index.isSaved("a"))
    }

    @Test func twoRefreshesAtOnceKeepTheLaterOne() async {
        api.playlists = ["PL1": [["old"]]]
        api.libraryDelay = .milliseconds(150)
        let index = PlaylistIndex(api: api)
        let first = Task { await index.refresh() }
        try? await Task.sleep(for: .milliseconds(20))
        api.listed = ["PL2"]
        api.playlists["PL2"] = [["new"]]
        api.libraryDelay = .zero
        await index.refresh()
        await first.value
        #expect(index.isSaved("new") && !index.isSaved("old"))
    }

    @Test func theIndexReadsBackWhatItWrote() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "boom-playlists-\(UUID().uuidString)/p.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        api.playlists = ["PL1": [["a"]]]
        let first = PlaylistIndex(api: api, fileURL: file)
        await first.refresh()
        first.noteAdded(["b"], to: "PL2")

        let second = PlaylistIndex(api: api, fileURL: file)
        #expect(second.playlists(holding: "a") == ["PL1"] && second.playlists(holding: "b") == ["PL2"])

        try Data("not json".utf8).write(to: file)
        #expect(!PlaylistIndex(api: api, fileURL: file).isSaved("a"))
    }

    @Test func theVLFormOfAPlaylistMatches() async {
        // The library hands out the "VL" form; the playlist is read and kept by its plain id.
        api.listed = ["VLPL1"]
        api.playlists = ["PL1": [["a"]]]
        let index = PlaylistIndex(api: api)
        await index.refresh()
        #expect(index.playlists(holding: "a") == ["PL1"])
        index.noteAdded(["b"], to: "VLPL1")
        index.noteAdded(["b"], to: "PL1")
        #expect(index.playlists(holding: "b") == ["PL1"])
    }
}
