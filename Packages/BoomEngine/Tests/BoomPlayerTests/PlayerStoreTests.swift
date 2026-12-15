import BoomAudio
import BoomModels
import Foundation
import Synchronization
import Testing
@testable import BoomPlayer

/// A data source with just enough behaviour for the queue: every song's radio is five numbered followers.
final class StubAPI: MusicAPI, @unchecked Sendable {
    /// How many songs follow in a radio, and come with each request for more.
    var radioLength = 5
    var moreLength = 3
    /// The video versions the radio's own copy of a song carries (rows elsewhere do not).
    var videoVersions: [String: VideoVersion] = [:]

    func watchQueue(_ endpoint: WatchEndpoint) async throws -> WatchQueue {
        let seed = endpoint.videoId ?? endpoint.playlistId ?? "x"
        var first = Song(videoId: seed, title: "Song \(seed)", duration: 200)
        first.videoVersion = videoVersions[seed]
        let rest = (1...radioLength).map { Song(videoId: "\(seed)-r\($0)", title: "Radio \($0)", duration: 180) }
        return WatchQueue(songs: [first] + rest, currentIndex: 0, continuation: "more-\(seed)",
                          lyricsBrowseId: "lyrics-\(seed)", relatedBrowseId: "related-\(seed)")
    }
    /// How many of the next requests for more of a radio fail, as on a lost connection.
    var continuationFailures = 0
    /// How long each request for more of a radio takes, as on a connection that hangs.
    var continuationDelay: Duration = .zero

    func watchQueueContinuation(_ token: String) async throws -> SongsContinuation {
        if continuationDelay > .zero { try? await Task.sleep(for: continuationDelay) }
        if continuationFailures > 0 {
            continuationFailures -= 1
            throw MusicAPIError.network("no connection")
        }
        return SongsContinuation(songs: (1...moreLength).map { Song(videoId: "\(token)-\($0)", title: "More \($0)", duration: 150) }, continuation: nil)
    }
    func lyrics(browseId: String) async throws -> Lyrics { Lyrics(lines: [.init(text: browseId)]) }
    func related(browseId: String) async throws -> [Shelf] { [] }
    func rate(videoId: String, _ status: LikeStatus) async throws {}

    func searchSuggestions(_ input: String) async throws -> [SearchSuggestion] { [] }
    func search(_ query: String, filter: SearchFilter?) async throws -> SearchResults { SearchResults(query: query) }
    func searchContinuation(_ token: String) async throws -> SongsOrItemsContinuation { .init(items: [], continuation: nil) }
    func home(chip: Chip?) async throws -> BrowsePage { BrowsePage() }
    func explore() async throws -> BrowsePage { BrowsePage() }
    func charts(country: String?) async throws -> BrowsePage { BrowsePage() }
    func moodsAndGenres() async throws -> [ChipGroup] { [] }
    func browse(_ endpoint: BrowseEndpoint) async throws -> BrowsePage { BrowsePage() }
    func browseContinuation(_ token: String) async throws -> BrowsePage { BrowsePage() }
    func album(id: String) async throws -> AlbumPage { AlbumPage(album: AlbumItem(id: id, title: id)) }
    func artist(id: String) async throws -> ArtistPage { ArtistPage(artist: ArtistItem(id: id, name: id)) }
    func playlist(id: String) async throws -> PlaylistPage { PlaylistPage(playlist: PlaylistItem(id: id, title: id)) }
    func playlistContinuation(_ token: String) async throws -> SongsContinuation { .init(songs: [], continuation: nil) }
    func account() async throws -> Account? { nil }
    func library(_ section: LibrarySection) async throws -> BrowsePage { BrowsePage() }
    func likedSongs() async throws -> PlaylistPage { PlaylistPage(playlist: PlaylistItem(id: "LM", title: "Liked")) }
    func history() async throws -> BrowsePage { BrowsePage() }
    func ratePlaylist(id: String, _ status: LikeStatus) async throws {}
    func subscribe(channelId: String, _ subscribed: Bool) async throws {}
    func sendLibraryFeedback(token: String) async throws {}
    func createPlaylist(title: String, description: String, privacy: PlaylistPrivacy, videoIds: [String]) async throws -> String { "PL" }
    func deletePlaylist(id: String) async throws {}
    func editPlaylist(id: String, title: String?, description: String?, privacy: PlaylistPrivacy?) async throws {}
    func addToPlaylist(id: String, videoIds: [String]) async throws {}
    func removeFromPlaylist(id: String, songs: [Song]) async throws {}
}

@MainActor
private func makeStore() -> (PlayerStore, SimulatedEngine) {
    let engine = SimulatedEngine()
    engine.loadDelay = .milliseconds(5)
    let defaults = UserDefaults(suiteName: "boom.tests.\(UUID().uuidString)")!
    return (PlayerStore(api: StubAPI(), engine: engine, defaults: defaults), engine)
}

@MainActor
private func fastEngine() -> SimulatedEngine {
    let engine = SimulatedEngine()
    engine.loadDelay = .milliseconds(5)
    return engine
}

@MainActor
private func makeStoreKeepingDefaults() -> (PlayerStore, UserDefaults) {
    let defaults = UserDefaults(suiteName: "boom.tests.\(UUID().uuidString)")!
    return (PlayerStore(api: StubAPI(), engine: fastEngine(), defaults: defaults), defaults)
}

/// Waits until `condition` holds, for at most `seconds`: the tests must not depend on how busy the machine is.
@MainActor
private func eventually(_ seconds: Double = 3, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

private func songs(_ count: Int) -> [Song] {
    (0..<count).map { Song(videoId: "v\($0)", title: "Track \($0)", duration: 100) }
}

@MainActor
@Suite struct PlayerStoreTests {
    @Test func playingASongFillsTheQueueWithItsRadio() async throws {
        let (store, _) = makeStore()
        store.play(Song(videoId: "abc", title: "Abc", duration: 200))
        #expect(store.current?.videoId == "abc")
        #expect(store.status == .loading)
        #expect(await eventually { store.status == .playing && store.queue.count == 6 })
        #expect(store.queue.map(\.song.videoId) == ["abc", "abc-r1", "abc-r2", "abc-r3", "abc-r4", "abc-r5"])
        #expect(store.source?.kind == .radio)
        #expect(try await store.lyrics()?.lines.first?.text == "lyrics-abc")
    }

    @Test func aTappedSongGainsItsVideoVersionWhenItsRadioArrives() async throws {
        let api = StubAPI()
        let version = VideoVersion(videoId: "abc-video", segments: [])
        api.videoVersions["abc"] = version
        let store = PlayerStore(
            api: api, engine: fastEngine(), defaults: UserDefaults(suiteName: "boom.tests.\(UUID().uuidString)")!)
        // A row in search or on Home carries no video version.
        store.play(Song(videoId: "abc", title: "Abc", duration: 200))
        let entry = store.currentEntryID
        #expect(await eventually { store.queue.count == 6 })
        #expect(store.current?.videoVersion == version)
        // The same entry, still first and still playing: only what is known about the song grew.
        #expect(store.currentEntryID == entry)
        #expect(store.queue.first?.id == entry)
        #expect(store.queue.map(\.song.videoId) == ["abc", "abc-r1", "abc-r2", "abc-r3", "abc-r4", "abc-r5"])
    }

    @Test func playingAListStartsAtTheChosenSong() async throws {
        let (store, _) = makeStore()
        store.play(songs: songs(5), startAt: 2, source: QueueSource(kind: .album, label: "Album", title: "A"))
        #expect(store.current?.videoId == "v2")
        #expect(store.hasPrevious && store.hasNext)
        store.next()
        #expect(store.current?.videoId == "v3")
        store.previous()
        #expect(store.current?.videoId == "v2")
        #expect(store.upNext.map(\.song.videoId) == ["v3", "v4"])
    }

    @Test func previousRestartsTheSongWhenWellIntoIt() async throws {
        let (store, _) = makeStore()
        store.play(songs: songs(3), startAt: 1)
        #expect(await eventually { store.status == .playing })
        store.seek(to: 50)
        store.previous()
        #expect(store.current?.videoId == "v1")
        #expect(store.clock.position == 0)
    }

    @Test func queueEdits() async throws {
        let (store, _) = makeStore()
        store.play(songs: songs(4), startAt: 0)
        store.playNext([Song(videoId: "n", title: "Next")])
        store.addToQueue([Song(videoId: "z", title: "Last")])
        #expect(store.queue.map(\.song.videoId) == ["v0", "n", "v1", "v2", "v3", "z"])
        store.moveQueue(fromOffsets: IndexSet(integer: 5), toOffset: 1)
        #expect(store.queue.map(\.song.videoId) == ["v0", "z", "n", "v1", "v2", "v3"])
        let removed = store.queue[2].id
        store.removeFromQueue([removed])
        #expect(store.queue.map(\.song.videoId) == ["v0", "z", "v1", "v2", "v3"])
        // Removing the current song moves on to the next.
        store.removeFromQueue([store.queue[0].id])
        #expect(store.current?.videoId == "z")
        store.clearUpNext()
        #expect(store.queue.map(\.song.videoId) == ["z"])
    }

    @Test func shuffleKeepsTheCurrentSongAndCanBeUndone() async throws {
        let (store, _) = makeStore()
        store.play(songs: songs(30), startAt: 3)
        let before = store.queue.map(\.song.videoId)
        store.toggleShuffle()
        #expect(store.isShuffled)
        #expect(store.current?.videoId == "v3")
        #expect(Array(store.queue.map(\.song.videoId).prefix(4)) == Array(before.prefix(4)))
        #expect(Set(store.queue.map(\.song.videoId)) == Set(before))
        #expect(store.queue.map(\.song.videoId) != before)
        store.toggleShuffle()
        #expect(!store.isShuffled)
        #expect(store.queue.map(\.song.videoId) == before)
    }

    @Test func songsFollowOnByThemselves() async throws {
        let (store, _) = makeStore()
        let short = (0..<2).map { Song(videoId: "s\($0)", title: "S\($0)", duration: 0.25) }
        store.play(songs: short, startAt: 0)
        #expect(await eventually { store.current?.videoId == "s1" })
    }

    @Test func aRadioCarriesOnPastTheEndOfAList() async throws {
        let (store, _) = makeStore()
        let short = [Song(videoId: "only", title: "Only", duration: 0.2)]
        store.play(songs: short, startAt: 0, source: QueueSource(kind: .album, label: "Album", title: "A"))
        #expect(await eventually { store.current?.videoId == "only-r1" })
        #expect(store.queue.count > 1)
    }

    @Test func aFailedRequestForMoreDoesNotEndTheRadio() async throws {
        let api = StubAPI()
        api.continuationFailures = 1
        let engine = SimulatedEngine()
        engine.loadDelay = .milliseconds(5)
        let store = PlayerStore(api: api, engine: engine, defaults: UserDefaults(suiteName: "boom.tests.\(UUID().uuidString)")!)
        store.isAutoplayEnabled = false
        store.play(Song(videoId: "x", title: "X", duration: 200))
        #expect(await eventually { store.queue.count == 6 })
        // Towards the end of the queue more of the radio is asked for; the first request fails.
        for _ in 0..<5 {
            store.next()
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(await eventually { store.current?.videoId == "x-r5" })
        // The radio's place was kept: there is still a next song to come, and asking again brings it.
        #expect(store.hasNext)
        store.next()
        #expect(await eventually { store.queue.contains { $0.song.videoId == "more-x-1" } })
    }

    /// One tap on repeat from off: the plain loop icon, this song again and again. It starts over every time it
    /// ends and the next song never comes.
    @Test func oneTapOnRepeatPlaysTheSongForever() async throws {
        let (store, defaults) = makeStoreKeepingDefaults()
        var heard: [String] = []
        store.onListen = { heard.append($0.videoId) }
        store.play(songs: [Song(videoId: "loop", title: "Loop", duration: 0.6), Song(videoId: "after", title: "After", duration: 0.6)])
        #expect(store.repeatMode == .off)
        store.cycleRepeatMode()
        // Saved as the plain loop icon always was.
        #expect(defaults.string(forKey: "player.repeatMode") == "all")
        #expect(await eventually(8) { heard.count >= 4 })
        #expect(Set(heard) == ["loop"])
        #expect(store.current?.videoId == "loop")
        #expect(store.repeatMode == .forever)
    }

    /// Two taps: the loop with a 1, this song one more time. When it ends it starts again once, repeat turns itself
    /// off for that extra play, and then the next song follows. Nothing wraps round after the last song.
    @Test func twoTapsOnRepeatPlayTheSongOnceMore() async throws {
        let (store, defaults) = makeStoreKeepingDefaults()
        store.isAutoplayEnabled = false
        var heard: [String] = []
        store.onListen = { heard.append("\($0.videoId) repeat=\(store.repeatMode)") }
        store.play(songs: [Song(videoId: "once", title: "Once", duration: 0.6), Song(videoId: "after", title: "After", duration: 0.6)])
        store.cycleRepeatMode()
        store.cycleRepeatMode()
        #expect(defaults.string(forKey: "player.repeatMode") == "one")
        #expect(await eventually(8) { heard.count >= 3 })
        try await Task.sleep(for: .milliseconds(1500))
        #expect(heard == ["once repeat=once", "once repeat=off", "after repeat=off"])
        #expect(store.current?.videoId == "after")
        #expect(store.repeatMode == .off)
        #expect(defaults.string(forKey: "player.repeatMode") == "off")
    }

    /// Three taps: off again, and songs follow on as usual.
    @Test func threeTapsTurnRepeatOff() async throws {
        let (store, defaults) = makeStoreKeepingDefaults()
        store.isAutoplayEnabled = false
        var heard: [String] = []
        store.onListen = { heard.append($0.videoId) }
        for _ in 0..<3 { store.cycleRepeatMode() }
        #expect(store.repeatMode == .off)
        #expect(defaults.string(forKey: "player.repeatMode") == "off")
        store.play(songs: [Song(videoId: "a", title: "A", duration: 0.5), Song(videoId: "b", title: "B", duration: 0.5)])
        #expect(await eventually(6) { heard == ["a", "b"] })
    }

    /// No mode repeats the whole list: at its last song there is no next one, and Next does not go back to the first.
    @Test func nothingWrapsToTheFirstSong() async throws {
        for mode in RepeatMode.allCases {
            let (store, _) = makeStoreKeepingDefaults()
            store.isAutoplayEnabled = false
            store.setRepeatMode(mode)
            store.play(songs: songs(3), startAt: 2)
            #expect(!store.hasNext, "repeat \(mode)")
            store.next()
            #expect(store.current?.videoId == "v2", "repeat \(mode)")
        }
    }

    /// The player's own volume starts at 1 and stays inside 0...1, whatever it is given.
    @Test func volumeStaysBetweenSilentAndFull() {
        let (store, defaults) = makeStoreKeepingDefaults()
        #expect(store.volume == 1)
        store.volume = 1.5
        #expect(store.volume == 1)
        store.volume = -0.2
        #expect(store.volume == 0)
        #expect(defaults.float(forKey: "player.volume") == 0)
        store.volume = .nan
        #expect(store.volume == 1)
    }

    /// Unmuting returns to the last level above zero, whichever control muted and whichever unmutes, and also after
    /// the level was stepped down to nothing.
    @Test func unmutingReturnsToTheLastAudibleLevel() {
        let (store, _) = makeStoreKeepingDefaults()
        store.volume = 0.8
        store.toggleMute()
        #expect(store.volume == 0)
        store.toggleMute()
        #expect(store.volume == 0.8)
        store.volume = 0.1
        store.volume = 0
        store.toggleMute()
        #expect(store.volume == 0.1)
    }

    @Test func volumeSurvivesARestart() {
        let (store, defaults) = makeStoreKeepingDefaults()
        store.volume = 0.4
        let restarted = PlayerStore(api: StubAPI(), engine: fastEngine(), defaults: defaults)
        #expect(restarted.volume == 0.4)
    }

    /// The engine hears the volume once at launch (the kept one) and again on every change, already in range.
    @Test func volumeReachesTheEngine() {
        let (first, defaults) = makeStoreKeepingDefaults()
        first.volume = 0.4
        let engine = ManualEngine()
        let store = PlayerStore(api: StubAPI(), engine: engine, defaults: defaults)
        #expect(engine.volumes == [0.4])
        store.volume = 0.25
        store.volume = 2
        #expect(engine.volumes == [0.4, 0.25, 1])
    }

    /// A phone that saved the plain loop icon ("all") keeps it, now meaning this song forever; one that saved the
    /// loop with a 1 ("one") keeps that, now meaning once more.
    @Test func theSavedSettingKeepsItsIcon() async throws {
        let defaults = UserDefaults(suiteName: "boom.tests.\(UUID().uuidString)")!
        defaults.set("all", forKey: "player.repeatMode")
        let forever = PlayerStore(api: StubAPI(), engine: fastEngine(), defaults: defaults)
        var heard: [String] = []
        forever.onListen = { heard.append($0.videoId) }
        forever.play(songs: [Song(videoId: "loop", title: "Loop", duration: 0.5), Song(videoId: "after", title: "After", duration: 0.5)])
        #expect(await eventually(8) { heard.count >= 3 })
        #expect(Set(heard) == ["loop"])
        forever.stop()

        defaults.set("one", forKey: "player.repeatMode")
        let once = PlayerStore(api: StubAPI(), engine: fastEngine(), defaults: defaults)
        once.isAutoplayEnabled = false
        var heardOnce: [String] = []
        once.onListen = { heardOnce.append($0.videoId) }
        once.play(songs: [Song(videoId: "once", title: "Once", duration: 0.5), Song(videoId: "after", title: "After", duration: 0.5)])
        #expect(await eventually(8) { heardOnce.count >= 3 })
        #expect(heardOnce == ["once", "once", "after"])
    }

    @Test func likingTheCurrentSongStaysWithThatSong() async throws {
        let (store, _) = makeStore()
        store.play(songs: songs(3), startAt: 0)
        #expect(store.likeStatus == .indifferent)
        store.setLike(.like)
        #expect(store.likeStatus == .like)
        store.next()
        #expect(store.likeStatus == .indifferent)
        store.previous()
        #expect(store.current?.videoId == "v0")
        #expect(store.likeStatus == .like)
    }

    @Test func reorderingWhileShuffledKeepsTheListenersOrder() async throws {
        let (store, _) = makeStore()
        store.play(songs: songs(8), startAt: 0)
        store.toggleShuffle()
        store.moveQueue(fromOffsets: IndexSet(integer: 7), toOffset: 1)
        let chosen = store.queue.map(\.song.videoId)
        store.toggleShuffle()
        #expect(!store.isShuffled)
        #expect(store.queue.map(\.song.videoId) == chosen)
    }

    /// Shuffle is the listener's setting: starting another list (a tap on one of its songs) keeps it on. The chosen
    /// song plays first, every other song of the list follows in random order, and shuffle off puts the list's order
    /// back.
    @Test func shuffleStaysOnWhenAnotherListStarts() async throws {
        let (store, _) = makeStore()
        store.play(songs: songs(5), startAt: 0)
        store.toggleShuffle()
        let list = (0..<30).map { Song(videoId: "w\($0)", title: "W\($0)", duration: 100) }
        store.play(songs: list, startAt: 4, source: QueueSource(kind: .playlist, label: "Playlist", title: "W"))
        let inOrder = list.map(\.videoId).filter { $0 != "w4" }
        #expect(store.isShuffled)
        #expect(store.current?.videoId == "w4")
        #expect(Set(store.upNext.map(\.song.videoId)) == Set(inOrder))
        #expect(store.upNext.map(\.song.videoId) != inOrder)
        store.toggleShuffle()
        #expect(!store.isShuffled)
        #expect(store.current?.videoId == "w4")
        #expect(store.upNext.map(\.song.videoId) == inOrder)
    }

    /// Shuffle switched on just after tapping a song, before its radio has arrived: the radio still comes in the order
    /// the service gave, and stays so when shuffle goes off.
    @Test func aRadioArrivingAfterShuffleIsOnKeepsTheServicesOrder() async throws {
        let api = StubAPI()
        api.radioLength = 30
        let engine = SimulatedEngine()
        let store = PlayerStore(api: api, engine: engine, defaults: UserDefaults(suiteName: "boom.tests.\(UUID().uuidString)")!)
        store.play(Song(videoId: "abc", title: "Abc", duration: 200))
        store.toggleShuffle()
        #expect(await eventually { store.queue.count == 31 })
        let radio = (1...30).map { "abc-r\($0)" }
        #expect(store.isShuffled)
        #expect(store.current?.videoId == "abc")
        #expect(store.upNext.map(\.song.videoId) == radio)
        store.toggleShuffle()
        #expect(store.upNext.map(\.song.videoId) == radio)
    }

    /// More of a radio, fetched while shuffled, joins in the order the service gave, and stays so when shuffle goes off.
    @Test func moreOfARadioWhileShuffledKeepsTheServicesOrder() async throws {
        let api = StubAPI()
        api.moreLength = 30
        let engine = SimulatedEngine()
        let store = PlayerStore(api: api, engine: engine, defaults: UserDefaults(suiteName: "boom.tests.\(UUID().uuidString)")!)
        store.play(Song(videoId: "abc", title: "Abc", duration: 200))
        #expect(await eventually { store.queue.count == 6 })
        store.toggleShuffle()
        // Near the end of the queue, more of the radio is asked for.
        store.jump(to: store.queue[4].id)
        #expect(await eventually { store.queue.count == 36 })
        let more = (1...30).map { "more-abc-\($0)" }
        #expect(Array(store.queue.suffix(30).map(\.song.videoId)) == more)
        store.toggleShuffle()
        #expect(Array(store.queue.suffix(30).map(\.song.videoId)) == more)
    }

    /// The autoplay radio after a list ends, with shuffle on, joins in the order the service gave.
    @Test func theAutoplayRadioAfterAListKeepsTheServicesOrderWhileShuffled() async throws {
        let api = StubAPI()
        api.radioLength = 30
        let store = PlayerStore(api: api, engine: SimulatedEngine(), defaults: UserDefaults(suiteName: "boom.tests.\(UUID().uuidString)")!)
        let list = [Song(videoId: "only", title: "Only", duration: 0.2)]
        store.play(songs: list, startAt: 0, source: QueueSource(kind: .album, label: "Album", title: "A"), shuffled: true)
        #expect(store.isShuffled)
        #expect(await eventually { store.queue.count == 31 })
        #expect(store.queue.map(\.song.videoId) == ["only"] + (1...30).map { "only-r\($0)" })
    }

    /// A radio's request for more that hangs does not hold up the next queue: when an album played after it ends,
    /// autoplay still carries on.
    @Test func aHangingRequestForMoreDoesNotStopTheNextQueuesAutoplay() async throws {
        let api = StubAPI()
        api.continuationDelay = .seconds(10)
        let store = PlayerStore(api: api, engine: fastEngine(), defaults: UserDefaults(suiteName: "boom.tests.\(UUID().uuidString)")!)
        store.play(Song(videoId: "abc", title: "Abc", duration: 200))
        #expect(await eventually { store.queue.count == 6 })
        // Three from the end: the radio asks for more, and that request hangs.
        store.jump(to: store.queue[3].id)
        store.play(songs: [Song(videoId: "only", title: "Only", duration: 0.2)], startAt: 0,
                   source: QueueSource(kind: .album, label: "Album", title: "A"))
        #expect(await eventually { store.current?.videoId == "only-r1" })
    }

    /// A song added by hand keeps its place when shuffle goes off, ahead of songs that arrived later.
    @Test func songsAddedByHandKeepTheirPlaceWhenShuffleGoesOff() async throws {
        let (store, _) = makeStore()
        store.play(Song(videoId: "abc", title: "Abc", duration: 200))
        #expect(await eventually { store.queue.count == 6 })
        store.toggleShuffle()
        store.playNext([Song(videoId: "X", title: "X", duration: 100)])
        store.toggleShuffle()
        #expect(store.upNext.first?.song.videoId == "X")
    }

    @Test func aSongAddedToTheQueueStaysBeforeLaterArrivals() async throws {
        let api = StubAPI()
        let store = PlayerStore(api: api, engine: SimulatedEngine(), defaults: UserDefaults(suiteName: "boom.tests.\(UUID().uuidString)")!)
        store.play(Song(videoId: "abc", title: "Abc", duration: 200))
        #expect(await eventually { store.queue.count == 6 })
        store.toggleShuffle()
        store.addToQueue([Song(videoId: "Y", title: "Y", duration: 100)])
        store.jump(to: store.queue[4].id)
        #expect(await eventually { store.queue.count == 10 })
        store.toggleShuffle()
        let ids = store.queue.map(\.song.videoId)
        #expect(Array(ids.suffix(4)) == ["Y", "more-abc-1", "more-abc-2", "more-abc-3"])
    }

    /// The artist's Shuffle button plays an endpoint with shuffle on.
    @Test func playingAnEndpointShuffledTurnsShuffleOn() async throws {
        let (store, _) = makeStore()
        store.play(WatchEndpoint(videoId: "abc"), shuffled: true)
        #expect(await eventually { store.queue.count == 6 })
        #expect(store.isShuffled)
    }

    /// A queue the service returns for an endpoint (Start radio, an artist's Radio) plays in the service's order with
    /// shuffle on, shuffle stays on, and shuffle off afterwards changes nothing.
    @Test func anEndpointQueueKeepsTheServicesOrderWhileShuffleIsOn() async throws {
        let api = StubAPI()
        api.radioLength = 30
        let store = PlayerStore(api: api, engine: SimulatedEngine(), defaults: UserDefaults(suiteName: "boom.tests.\(UUID().uuidString)")!)
        store.toggleShuffle()
        #expect(store.isShuffled)
        store.play(WatchEndpoint(videoId: "abc"))
        #expect(await eventually { store.queue.count == 31 })
        let order = ["abc"] + (1...30).map { "abc-r\($0)" }
        #expect(store.isShuffled)
        #expect(store.queue.map(\.song.videoId) == order)
        store.toggleShuffle()
        #expect(!store.isShuffled)
        #expect(store.queue.map(\.song.videoId) == order)
    }

    /// The artist's Shuffle button asks the service for its own shuffled mix: shuffle lights, the order is kept.
    @Test func anEndpointPlayedShuffledKeepsTheServicesOrder() async throws {
        let api = StubAPI()
        api.radioLength = 30
        let store = PlayerStore(api: api, engine: SimulatedEngine(), defaults: UserDefaults(suiteName: "boom.tests.\(UUID().uuidString)")!)
        store.play(WatchEndpoint(videoId: "abc"), shuffled: true)
        #expect(await eventually { store.queue.count == 31 })
        let order = ["abc"] + (1...30).map { "abc-r\($0)" }
        #expect(store.isShuffled)
        #expect(store.queue.map(\.song.videoId) == order)
        store.toggleShuffle()
        #expect(store.queue.map(\.song.videoId) == order)
    }

    /// A list's own Shuffle button: the player shows shuffle on, and shuffle off puts the list's order back. Its
    /// Play button plays the list in order, with shuffle off.
    @Test func aListsShuffleButtonTurnsShuffleOn() async throws {
        let (store, _) = makeStore()
        let list = (0..<30).map { Song(videoId: "w\($0)", title: "W\($0)", duration: 100) }
        let source = QueueSource(kind: .album, label: "Album", title: "W")
        // What the album, playlist, "My Top 100" and downloads screens do for their Shuffle button.
        store.play(songs: list, startAt: list.indices.randomElement() ?? 0, source: source, shuffled: true)
        #expect(store.isShuffled)
        let first = try #require(store.current?.videoId)
        #expect(Set(store.upNext.map(\.song.videoId)) == Set(list.map(\.videoId).filter { $0 != first }))
        store.toggleShuffle()
        #expect(store.current?.videoId == first)
        #expect(store.upNext.map(\.song.videoId) == list.map(\.videoId).filter { $0 != first })

        store.toggleShuffle()
        store.play(songs: list, startAt: 0, source: source, shuffled: false)
        #expect(!store.isShuffled)
        #expect(store.upNext.map(\.song.videoId) == list.dropFirst().map(\.videoId))
    }

    /// Like repeat, shuffle is still on after the app is opened again.
    @Test func shuffleIsRememberedLikeRepeat() async throws {
        let defaults = UserDefaults(suiteName: "boom.tests.\(UUID().uuidString)")!
        let store = PlayerStore(api: StubAPI(), engine: SimulatedEngine(), defaults: defaults)
        store.play(songs: songs(5), startAt: 0)
        store.toggleShuffle()
        store.setRepeatMode(.forever)
        let reopened = PlayerStore(api: StubAPI(), engine: SimulatedEngine(), defaults: defaults)
        #expect(reopened.repeatMode == .forever)
        #expect(reopened.isShuffled)
    }

    @Test func anUnplayableSongInTheQueueIsPassedOver() async throws {
        let (store, engine) = makeStore()
        engine.unplayable = ["v1"]
        let short = (0..<3).map { Song(videoId: "v\($0)", title: "T\($0)", duration: 0.2) }
        store.play(songs: short, startAt: 0)
        // v0 plays to its end, v1 fails and is passed over, v2 plays.
        #expect(await eventually(5) { store.current?.videoId == "v2" && store.status == .playing })
    }

    @Test func anUnplayableSongTheListenerPickedShowsItsFailure() async throws {
        let (store, engine) = makeStore()
        engine.unplayable = ["v1"]
        store.play(songs: songs(3), startAt: 1)
        #expect(await eventually { store.status.isFailure })
        try await Task.sleep(for: .milliseconds(1500))
        #expect(store.current?.videoId == "v1")
        #expect(store.status.isFailure)
        // Trying again once it can be played works.
        engine.unplayable = []
        store.retry()
        #expect(await eventually { store.status == .playing })
    }

    @Test func aRunOfUnplayableSongsStopsThePassingOver() async throws {
        let (store, engine) = makeStore()
        engine.unplayable = ["v1", "v2", "v3", "v4", "v5"]
        store.play(songs: songs(8), startAt: 0)
        store.next()
        // Passed over v1 and v2; on the third failure in a row it stays put (most likely the network is down).
        #expect(await eventually(6) { store.current?.videoId == "v3" && store.status.isFailure })
        try await Task.sleep(for: .milliseconds(1600))
        #expect(store.current?.videoId == "v3")
    }

    @Test func sleepTimerAtEndOfSongPauses() async throws {
        let (store, _) = makeStore()
        let short = (0..<2).map { Song(videoId: "s\($0)", title: "S\($0)", duration: 0.25) }
        store.play(songs: short, startAt: 0)
        store.setSleepTimer(.endOfSong)
        #expect(await eventually { store.status == .paused && store.sleepTimer == nil })
        #expect(store.sleepTimer == nil)
    }
}

@MainActor
@Suite struct EqualizerStoreTests {
    private func makeStore() -> EqualizerStore {
        EqualizerStore(defaults: UserDefaults(suiteName: "boom.tests.\(UUID().uuidString)")!)
    }

    @Test func aBandBoostShowsInTheCurveAtItsFrequency() {
        let store = makeStore()
        store.setGain(6, band: 5)
        #expect(store.settings.isEnabled)
        let curve = store.response(at: [1000, 100, 10_000])
        #expect(abs(curve[0] - 6) < 0.05)
        #expect(abs(curve[1]) < 0.3)
        #expect(abs(curve[2]) < 0.3)
    }

    @Test func offMeansFlat() {
        let store = makeStore()
        store.select(EqualizerStore.builtInPresets[1])
        store.setEnabled(false)
        #expect(store.response(at: [50, 1000]).allSatisfy { $0 == 0 })
        #expect(store.settings.isTransparent)
    }

    @Test func shelvesReachTheirGainAtTheExtremes() {
        let store = makeStore()
        store.setEnabled(true)
        store.setBass(9)
        store.setTreble(4)
        let curve = store.response(at: [20, 20_000, 1000])
        #expect(abs(curve[0] - 9) < 0.5)
        #expect(abs(curve[1] - 4) < 0.5)
        #expect(abs(curve[2]) < 0.6)
        // Auto headroom, when asked for, follows the highest point of the whole curve.
        #expect(store.settings.headroom == 0)
        store.setAutoHeadroomEnabled(true)
        #expect(abs(store.settings.headroom - 9) < 0.15)
        #expect(store.settings.profile.headroom == store.settings.headroom)
    }

    @Test func tenBandsSetAlikeGiveALevelCurve() {
        let store = makeStore()
        for band in 0..<10 { store.setGain(6, band: band) }
        let centres = EqualizerStore.bands.map(\.frequency)
        #expect(store.response(at: centres).allSatisfy { abs($0 - 6) < 0.01 })
        let between = store.response(at: [45, 90, 177, 354, 707, 1414, 2828, 5657, 11_314])
        #expect(between.allSatisfy { abs($0 - 6) < 0.4 })
        store.setAutoHeadroomEnabled(true)
        #expect(store.settings.headroom >= 6 && store.settings.headroom < 6.3)
    }

    @Test func comparingPlaysTheSongAsMadeAndLeavesTheSettingsAlone() {
        let sink = RecordingSink()
        let store = EqualizerStore(sink: sink, defaults: UserDefaults(suiteName: "boom.tests.\(UUID().uuidString)")!)
        store.setGain(6, band: 2)
        store.setBoost(4)
        #expect(sink.last?.isEnabled == true)
        store.setComparing(true)
        #expect(store.isComparing)
        #expect(sink.last?.isEnabled == false)
        #expect(store.settings.isEnabled && store.settings.boost == 4)
        store.setComparing(false)
        #expect(sink.last == store.settings)
        // Touching a control ends the comparison and is heard at once.
        store.setComparing(true)
        store.setBoost(5)
        #expect(!store.isComparing)
        #expect(sink.last?.isEnabled == true && sink.last?.boost == 5)
    }

    @Test func choosingThePresetAlreadyInEffectEndsAComparison() {
        let sink = RecordingSink()
        let store = EqualizerStore(sink: sink, defaults: UserDefaults(suiteName: "boom.tests.\(UUID().uuidString)")!)
        let rock = EqualizerStore.builtInPresets.first { $0.id == "rock" }!
        store.select(rock)
        store.setComparing(true)
        #expect(sink.last?.isEnabled == false)
        store.select(rock)
        #expect(!store.isComparing)
        #expect(sink.last == store.settings)
    }

    @Test func settingsSavedByAnOlderVersionStillLoad() throws {
        let old = #"{"preamp":2,"isLoudnessNormalizationEnabled":true,"gains":[1,0,0,0,0,0,0,0,0,3],"isAutoHeadroomEnabled":false,"boost":5,"bass":4,"treble":0,"isEnabled":true,"isLimiterEnabled":true}"#
        let settings = try JSONDecoder().decode(SoundSettings.self, from: Data(old.utf8))
        #expect(settings.boost == 5 && settings.gains[9] == 3 && settings.isLoudnessNormalizationEnabled)
        #expect(settings.balance == 0 && settings.width == 1)
    }

    @Test func resetCentresAndFlattensButKeepsTheSwitch() {
        let store = makeStore()
        store.setGain(5, band: 1)
        store.setBalance(-0.4)
        store.setWidth(1.6)
        store.setBoost(8)
        store.reset()
        #expect(store.settings.isEnabled)
        #expect(store.settings.gains.allSatisfy { $0 == 0 })
        #expect(store.settings.balance == 0 && store.settings.width == 1 && store.settings.boost == 0)
        #expect(store.settings.isTransparent)
    }

    @Test func metersFollowTheEngine() async {
        let sink = RecordingSink()
        sink.levels.peakLeft = 0.5
        sink.levels.peakRight = 0.25
        sink.levels.rmsLeft = 0.25
        sink.levels.gainReduction = 3
        let store = EqualizerStore(sink: sink, defaults: UserDefaults(suiteName: "boom.tests.\(UUID().uuidString)")!)
        store.startMetering()
        #expect(await eventually { store.meter.left > -7 })
        #expect(abs(store.meter.left + 6.02) < 0.1)
        #expect(abs(store.meter.right + 12.04) < 0.1)
        #expect(abs(store.meter.rmsLeft + 12.04) < 0.1)
        #expect(store.meter.gainReduction > 2.5)
        #expect(store.meter.spectrum.count == LevelMeter.spectrumBands)
        #expect(store.meter.spectrum[10] == -30)
        store.stopMetering()
        #expect(store.meter.left == LevelMeter.floor && store.meter.gainReduction == 0)
    }

    @Test func presetsAreRememberedAndCustomOnesCanGo() {
        let suite = "boom.tests.\(UUID().uuidString)"
        let first = EqualizerStore(defaults: UserDefaults(suiteName: suite)!)
        first.setGain(3, band: 0)
        let saved = first.saveCurrentAsPreset(named: "  Mine ")
        #expect(saved.name == "Mine")
        let second = EqualizerStore(defaults: UserDefaults(suiteName: suite)!)
        #expect(second.settings.gains[0] == 3)
        #expect(second.presets.contains { $0.id == saved.id })
        #expect(second.selectedPresetID == saved.id)
        second.deletePreset(id: saved.id)
        second.deletePreset(id: "flat")
        #expect(!second.presets.contains { $0.id == saved.id })
        #expect(second.presets.contains { $0.id == "flat" })
    }

    @Test func aSavedPresetKeepsTheWholeSoundAndABuiltInOneOnlyTheBands() {
        let suite = "boom.tests.\(UUID().uuidString)"
        let store = EqualizerStore(defaults: UserDefaults(suiteName: suite)!)
        store.setGain(4, band: 1)
        store.setBoost(7)
        store.setBass(3)
        store.setDeepBass(0.5)
        store.setWidth(1.4)
        store.setLimiterEnabled(true)
        let mine = store.saveCurrentAsPreset(named: "Car")
        #expect(mine.sound?.boost == 7 && mine.sound?.deepBass == 0.5)
        #expect(store.selectedPresetID == mine.id)

        // A built-in preset changes the bands and leaves the amplifier where it is.
        let rock = EqualizerStore.builtInPresets.first { $0.id == "rock" }!
        store.select(rock)
        #expect(store.settings.gains == rock.gains && store.settings.boost == 7 && store.settings.width == 1.4)
        #expect(store.selectedPresetID == "rock")
        // Moving the boost does not unselect a preset that says nothing about the boost...
        store.setBoost(2)
        #expect(store.selectedPresetID == "rock")
        // ...but moving a band does.
        store.setGain(-3, band: 4)
        #expect(store.selectedPresetID == nil)

        // The listener's own preset brings everything back, also after a restart.
        let later = EqualizerStore(defaults: UserDefaults(suiteName: suite)!)
        let saved = later.presets.first { $0.id == mine.id }!
        later.select(saved)
        #expect(later.settings.gains[1] == 4 && later.settings.boost == 7 && later.settings.bass == 3)
        #expect(later.settings.deepBass == 0.5 && later.settings.width == 1.4)
        #expect(later.selectedPresetID == mine.id)
        // Here the boost is part of the preset, so changing it unselects.
        later.setBoost(9)
        #expect(later.selectedPresetID == nil)
        // Saving over it keeps the new sound under the same name.
        later.overwritePreset(id: mine.id)
        #expect(later.presets.first { $0.id == mine.id }?.sound?.boost == 9)
        #expect(later.selectedPresetID == mine.id)
    }

    @Test func favouritesAreRememberedAndGoWithADeletedPreset() {
        let suite = "boom.tests.\(UUID().uuidString)"
        let store = EqualizerStore(defaults: UserDefaults(suiteName: suite)!)
        let mine = store.saveCurrentAsPreset(named: "Mine")
        store.setFavorite(true, presetID: "jazz")
        store.setFavorite(true, presetID: mine.id)
        store.setFavorite(true, presetID: "no-such-preset")
        #expect(store.favoritePresetIDs == ["jazz", mine.id])
        #expect(store.isFavorite("jazz") && !store.isFavorite("rock"))
        let later = EqualizerStore(defaults: UserDefaults(suiteName: suite)!)
        #expect(later.favoritePresets.map(\.id) == ["jazz", mine.id])
        later.deletePreset(id: mine.id)
        later.setFavorite(false, presetID: "jazz")
        #expect(later.favoritePresetIDs.isEmpty)
        #expect(EqualizerStore(defaults: UserDefaults(suiteName: suite)!).favoritePresetIDs.isEmpty)
    }

    @Test func aPresetSavedBeforeTheAmplifierWasKeptStillLoads() throws {
        let old = #"[{"id":"custom-1","name":"Old","gains":[1,2,3,4,5,6,7,8,9,10],"isBuiltIn":false}]"#
        let presets = try JSONDecoder().decode([EqualizerPreset].self, from: Data(old.utf8))
        #expect(presets[0].sound == nil && presets[0].gains[9] == 10)
    }

    @Test func settingsFromBeforeAutoHeadroomWasOptionalAreBroughtInLineOnce() {
        let suite = "boom.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let old = #"{"preamp":0,"gains":[0,0,3,0,0,0,0,0,0,0],"isAutoHeadroomEnabled":true,"boost":0,"bass":0,"treble":0,"isEnabled":true,"isLimiterEnabled":true}"#
        defaults.set(Data(old.utf8), forKey: "sound.settings")
        let first = EqualizerStore(defaults: defaults)
        #expect(!first.settings.isAutoHeadroomEnabled && first.settings.gains[2] == 3)
        // After that it is the listener's to decide, and the choice sticks.
        first.setAutoHeadroomEnabled(true)
        #expect(EqualizerStore(defaults: defaults).settings.isAutoHeadroomEnabled)
    }

    @Test func spatialIsPartOfTheSoundAndOfASavedPreset() {
        let sink = RecordingSink()
        let store = EqualizerStore(sink: sink, defaults: UserDefaults(suiteName: "boom.tests.\(UUID().uuidString)")!)
        #expect(!store.settings.wantsHeadTracking)
        store.setEnabled(true)
        store.setSpatialEnabled(true)
        #expect(sink.last?.profile.isSpatial == true)
        #expect(store.settings.wantsHeadTracking && !store.settings.isTransparent)
        let preset = store.saveCurrentAsPreset(named: "Headphones")
        store.setSpatialEnabled(false)
        #expect(store.selectedPresetID == nil)
        store.select(preset)
        #expect(store.settings.isSpatialEnabled)
        store.setHeadTrackingEnabled(false)
        #expect(!store.settings.wantsHeadTracking)
        // The headphones' ability is asked of the engine when a screen starts looking.
        sink.isHeadTrackingAvailable = true
        store.refreshHeadTrackingAvailability()
        #expect(store.isHeadTrackingAvailable)
    }

    @Test func theHeadTrackerKeepsLoudspeakersInPlaceAndLetsThemFollowSlowly() {
        let turns = Mutex<[Float]>([])
        let tracker = HeadTracker { turn in turns.withLock { $0.append(turn) } }
        tracker.take(yaw: 1.0, at: 100)                 // where the head points when it starts: straight ahead
        tracker.take(yaw: 1.5, at: 100.02)              // half a radian to the left, at once
        #expect(turns.withLock { $0 } [0] == 0)
        #expect(abs(turns.withLock { $0 } [1] + 0.5) < 0.01)   // so the loudspeakers are half a radian to the right of the nose
        // Kept there, the loudspeakers come round: after half a minute they are in front again.
        var time = 100.02
        for _ in 0..<1500 {
            time += 0.02
            tracker.take(yaw: 1.5, at: time)
        }
        #expect(abs(turns.withLock { $0 }.last ?? 1) < 0.02)
        // Across the join of the circle the short way is taken.
        let wrapped = Mutex<[Float]>([])
        let other = HeadTracker { turn in wrapped.withLock { $0.append(turn) } }
        other.take(yaw: 3.1, at: 5)
        other.take(yaw: -3.1, at: 5.02)                 // 0.083 radians further left, through pi
        #expect(abs((wrapped.withLock { $0 }.last ?? 9) + 0.083) < 0.01)
    }

    @Test func valuesAreKeptInRange() {
        let store = makeStore()
        store.setGain(40, band: 2)
        store.setBoost(-5)
        store.setPreamp(-99)
        store.setBass(-40)
        store.setBalance(3)
        store.setWidth(-1)
        #expect(store.settings.gains[2] == 12)
        #expect(store.settings.boost == 0)
        #expect(store.settings.preamp == -12)
        #expect(store.settings.bass == -12)
        #expect(store.settings.balance == 1)
        #expect(store.settings.width == 0)
    }
}

/// Stands in for the audio engine: remembers what it was told and reports the levels it is given.
@MainActor
private final class RecordingSink: SoundProcessing {
    var last: SoundSettings?
    var levels = SoundLevels()

    func apply(_ settings: SoundSettings) { last = settings }
    func takeLevels() -> SoundLevels { levels }
    func spectrum(bands: Int) -> [Float] { Array(repeating: -30, count: bands) }
    var isHeadTrackingAvailable = false
}

/// An engine whose time moves only when a test moves it, in steps a ticking player would report.
@MainActor
private final class ManualEngine: PlaybackEngine {
    weak var delegate: (any PlaybackEngineDelegate)?
    var position: TimeInterval = 0
    var duration: TimeInterval = 0
    var bufferedFraction: Double { 1 }
    private var isPlaying = false
    /// What the player asked of the engine, in order: "load a", "prepare b", "prepare nil".
    var calls: [String] = []
    /// Every volume the player set, in order.
    var volumes: [Float] = []

    func load(_ song: Song, autoplay: Bool, startAt: TimeInterval) {
        calls.append("load \(song.videoId)")
        position = startAt
        duration = song.duration ?? 0
        isPlaying = true
        delegate?.engine(self, didChange: .playing)
    }
    func prepareNext(_ song: Song?) { calls.append("prepare \(song?.videoId ?? "nil")") }
    func play() {
        isPlaying = true
        delegate?.engine(self, didChange: .playing)
    }
    func pause() {
        isPlaying = false
        delegate?.engine(self, didChange: .paused)
    }
    func seek(to seconds: TimeInterval) { position = seconds }
    func stop() {}
    func setVolume(_ volume: Float) { volumes.append(volume) }

    /// Plays on for `seconds`, half a second at a time.
    func advance(_ seconds: TimeInterval) {
        var left = seconds
        while left > 0 {
            let step = min(0.5, left)
            position += step
            left -= step
            delegate?.engine(self, didChange: isPlaying ? .playing : .paused)
        }
    }
}

@MainActor
@Suite struct ListenCountingTests {
    private func makeManual() -> (PlayerStore, ManualEngine, () -> [String]) {
        let engine = ManualEngine()
        let store = PlayerStore(api: StubAPI(), engine: engine, defaults: UserDefaults(suiteName: "boom.tests.\(UUID().uuidString)")!)
        var heard: [String] = []
        store.onListen = { heard.append($0.videoId) }
        return (store, engine, { heard })
    }

    @Test func aSongCountsAfterThirtySecondsOfPlaying() {
        let (store, engine, heard) = makeManual()
        store.play(songs: [Song(videoId: "long", title: "Long", duration: 200)])
        engine.advance(29)
        #expect(heard().isEmpty)
        engine.advance(1.5)
        #expect(heard() == ["long"])
        engine.advance(100)
        #expect(heard() == ["long"])
    }

    @Test func seekingForwardIsNotHearing() {
        let (store, engine, heard) = makeManual()
        store.play(songs: [Song(videoId: "long", title: "Long", duration: 200)])
        engine.advance(10)
        store.seek(to: 120)
        engine.advance(10)
        // A jump the player did not make through the store is not hearing either.
        engine.position += 40
        engine.advance(5)
        #expect(heard().isEmpty)
        engine.advance(6)
        #expect(heard() == ["long"])
    }

    @Test func halfOfAShortSongCounts() async {
        let (store, engine) = makeStore()
        engine.loadDelay = .milliseconds(1)
        var heard: [String] = []
        store.onListen = { heard.append($0.videoId) }
        store.play(songs: [Song(videoId: "short", title: "Short", duration: 1.2)])
        try? await Task.sleep(for: .milliseconds(300))
        #expect(heard.isEmpty)
        #expect(await eventually { heard == ["short"] })
    }

    /// A pause longer than the song needs: nothing counts during it or on resuming, only once enough more has played.
    @Test func timePausedDoesNotCount() async {
        let (store, engine, heard) = makeManual()
        store.play(songs: [Song(videoId: "short", title: "Short", duration: 2)])
        engine.advance(0.5)
        store.pause()
        try? await Task.sleep(for: .milliseconds(1500))
        #expect(heard().isEmpty)
        store.resume()
        #expect(heard().isEmpty)
        engine.advance(0.5)
        #expect(heard() == ["short"])
    }

    /// The engine moves on to the prepared song by itself, with no gap: that song is a new play too.
    @Test func theSongAfterAGaplessHandOverIsCounted() {
        let (store, engine, heard) = makeManual()
        store.play(songs: [Song(videoId: "a", title: "A", duration: 200), Song(videoId: "b", title: "B", duration: 200)])
        engine.advance(31)
        engine.position = 0
        store.engineDidAdvanceToPreparedSong(engine)
        #expect(store.current?.videoId == "b")
        engine.advance(31)
        #expect(heard() == ["a", "b"])
    }

    /// "This song once more": the song after the extra play is prepared during it, so it joins on without a gap and is
    /// not loaded afresh.
    @Test func theSongAfterTheExtraPlayOfRepeatOnceIsThePreparedOne() {
        let (store, engine, _) = makeManual()
        store.play(songs: [Song(videoId: "a", title: "A", duration: 200), Song(videoId: "b", title: "B", duration: 200)])
        store.cycleRepeatMode()
        store.cycleRepeatMode()
        #expect(store.repeatMode == .once)
        engine.calls = []
        store.engineDidFinishSong(engine)
        #expect(store.repeatMode == .off)
        #expect(engine.calls.last == "prepare b")
        #expect(engine.calls.contains("load a"))
        engine.position = 0
        store.engineDidAdvanceToPreparedSong(engine)
        #expect(store.current?.videoId == "b")
        #expect(!engine.calls.contains("load b"))
    }

    /// A song that ended with nothing after it, played again from its end, is a second play.
    @Test func playingAFinishedSongAgainCountsAgain() {
        let (store, engine, heard) = makeManual()
        store.isAutoplayEnabled = false
        store.play(songs: [Song(videoId: "a", title: "A", duration: 40)])
        engine.advance(40)
        store.engineDidFinishSong(engine)
        #expect(store.status == .paused && heard() == ["a"])
        store.resume()
        engine.advance(31)
        #expect(heard() == ["a", "a"])
    }

    /// Trying a song again after a failure is the same play: counted once, before or after the failure.
    @Test func aRetryNeverCountsAPlayTwice() {
        let (store, engine, heard) = makeManual()
        store.play(songs: [Song(videoId: "a", title: "A", duration: 200)])
        engine.advance(31)
        store.engine(engine, didChange: .failed("lost"))
        store.retry()
        engine.advance(60)
        #expect(heard() == ["a"])

        let (other, otherEngine, otherHeard) = makeManual()
        other.play(songs: [Song(videoId: "b", title: "B", duration: 200)])
        otherEngine.advance(10)
        other.engine(otherEngine, didChange: .failed("lost"))
        other.retry()
        otherEngine.advance(31)
        #expect(otherHeard() == ["b"])
    }

    @Test func aSongOnRepeatCountsEachTimeRound() async {
        let (store, _) = makeStore()
        var heard: [String] = []
        store.onListen = { heard.append($0.videoId) }
        store.setRepeatMode(.forever)
        store.play(songs: [Song(videoId: "loop", title: "Loop", duration: 0.8)])
        #expect(await eventually(6) { heard.count >= 3 })
        #expect(Set(heard) == ["loop"])
    }

    /// Counted on the next turn of the main actor, never inside the engine's callback that heard it.
    @Test func theAppCountsWhatThePlayerHears() async {
        let engine = ManualEngine()
        let defaults = UserDefaults(suiteName: "boom.tests.\(UUID().uuidString)")!
        let api = StubAPI()
        let player = PlayerStore(api: api, engine: engine, defaults: defaults)
        let services = AppServices(
            api: api, player: player, equalizer: EqualizerStore(defaults: defaults),
            session: SessionStore(api: api, previewAccount: nil), cache: CacheStore(backend: nil, defaults: defaults),
            downloads: DownloadStore(backend: nil, defaults: defaults))
        player.play(songs: [Song(videoId: "a", title: "A", duration: 200)])
        engine.advance(31)
        #expect(services.listening.listens.isEmpty)
        #expect(await eventually { services.listening.listens.map(\.id) == ["a"] })
    }
}

#if canImport(AppKit)
/// The real engine, with nothing sent to the speakers and no network: each song is one of the audio tests' 12-second
/// tones (an Opus one or an AAC one), put in the cache beforehand so the broker has it in hand at once. The format
/// line the player shows ("Opus · …" or "AAC · …") tells which song is really being heard.
@MainActor
@Suite(.serialized) struct LiveEngineQueueTests {
    private func makeLivePlayer(opus: [String], aac: [String]) throws -> (PlayerStore, () -> Void) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "boom.queue.\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func keep(_ fixture: String, _ demuxer: any AudioDemuxer, as ids: [String]) throws {
            let url = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appending(path: "BoomAudioTests/Fixtures/\(fixture)")
            let buffer = TrackBuffer()
            for event in try demuxer.feed(try Data(contentsOf: url)) {
                switch event {
                case .track(let info): buffer.setTrack(info)
                case .packets(let packets): buffer.append(packets)
                }
            }
            buffer.seal()
            let file = try #require(buffer.serialized())
            for id in ids { try file.write(to: folder.appending(path: "\(id).boomtrk")) }
        }
        try keep("sine-opus.webm", WebMDemuxer(), as: opus)
        try keep("sine-aac.frag.mp4", FragmentedMP4Demuxer(), as: aac)
        let defaults = try #require(UserDefaults(suiteName: "boom.tests.\(UUID().uuidString)"))
        let browser = HiddenBrowser(defaults: defaults, sweepsForgottenStores: false)
        let broker = StreamBroker(browser: browser, cache: AudioCache(folder: folder), defaults: defaults)
        let engine = LiveEngine(broker: broker, system: SystemAudio(), rendersOffline: true)
        let player = PlayerStore(api: StubAPI(), engine: engine, defaults: defaults)
        player.isAutoplayEnabled = false
        return (player, {
            player.stop()
            try? FileManager.default.removeItem(at: folder)
        })
    }

    private func tone(_ id: String) -> Song { Song(videoId: id, title: id, duration: 12) }

    /// Near the end of a song, with the next one already joined on behind it, the listener turns repeat on (one tap,
    /// this song forever): the same song starts again, each time round, and the next song is never heard.
    @Test func repeatTurnedOnAfterTheNextSongWasPrepared() async throws {
        let (player, done) = try makeLivePlayer(opus: ["aaa"], aac: ["bbb"])
        defer { done() }
        player.play(songs: [tone("aaa"), tone("bbb")])
        #expect(await eventually(5) { player.status == .playing && player.audioFormat?.hasPrefix("Opus") == true })
        for _ in 0..<2 {
            player.seek(to: 9.5)
            try await Task.sleep(for: .milliseconds(500))
            player.setRepeatMode(.forever)
            // Past the end of the song: it has started again from the top.
            try await Task.sleep(for: .milliseconds(3000))
            #expect(player.current?.videoId == "aaa")
            #expect(await eventually(3) { player.status == .playing && player.clock.position < 3 })
            #expect(player.audioFormat?.hasPrefix("Opus") == true)
        }
    }

    /// Two taps (this song once more) on the real engine: the song plays one more time from the top, repeat is off
    /// during that play, and then the next song is heard.
    @Test func repeatOncePlaysTheSongAgainThenTheNext() async throws {
        let (player, done) = try makeLivePlayer(opus: ["aaa"], aac: ["bbb"])
        defer { done() }
        player.play(songs: [tone("aaa"), tone("bbb")])
        #expect(await eventually(5) { player.status == .playing && player.audioFormat?.hasPrefix("Opus") == true })
        player.cycleRepeatMode()
        player.cycleRepeatMode()
        player.seek(to: 10)
        #expect(await eventually(6) { player.repeatMode == .off })
        #expect(player.current?.videoId == "aaa")
        #expect(await eventually(3) { player.status == .playing && player.clock.position < 3 })
        #expect(player.audioFormat?.hasPrefix("Opus") == true)
        player.seek(to: 10)
        #expect(await eventually(6) { player.current?.videoId == "bbb" })
        #expect(await eventually(3) { player.status == .playing && player.audioFormat?.hasPrefix("AAC") == true })
    }

    /// Shuffle switched on, and later off, after the next song was already joined on: the song "Up next" shows is
    /// the one that is heard.
    @Test func shuffleSwitchedAfterTheNextSongWasPreparedPlaysWhatUpNextShows() async throws {
        let others = (2..<8).map { "t\($0)" }
        let (player, done) = try makeLivePlayer(opus: ["t0"] + others, aac: ["t1"])
        defer { done() }
        player.play(songs: (["t0", "t1"] + others).map(tone))
        #expect(await eventually(5) { player.status == .playing })

        // t1, the AAC song, is prepared next; shuffle on must put another (an Opus one) in its place.
        player.seek(to: 9.5)
        try await Task.sleep(for: .milliseconds(500))
        repeat {
            if player.isShuffled { player.toggleShuffle() }
            player.toggleShuffle()
        } while player.upNext.first?.song.videoId == "t1"
        let shown = try #require(player.upNext.first?.song.videoId)
        #expect(await eventually(6) { player.current?.videoId == shown })
        #expect(await eventually(3) { player.status == .playing && player.clock.position < 3 })
        #expect(player.audioFormat?.hasPrefix("Opus") == true)

        // Shuffled, an Opus song is prepared next; shuffle off brings t1 back to the front, and t1 is what is heard.
        while player.upNext.first?.song.videoId == "t1" {
            player.toggleShuffle()
            player.toggleShuffle()
        }
        player.seek(to: 9.5)
        try await Task.sleep(for: .milliseconds(500))
        player.toggleShuffle()
        #expect(player.upNext.first?.song.videoId == "t1")
        #expect(await eventually(6) { player.current?.videoId == "t1" })
        #expect(await eventually(3) { player.status == .playing && player.audioFormat?.hasPrefix("AAC") == true })
    }
}
#endif
