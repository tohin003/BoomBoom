import BoomIsland
import BoomModels
import Foundation
import Testing
@testable import BoomPlayer

/// A data source that is never asked for anything but a rating.
private final class QuietAPI: MusicAPI, @unchecked Sendable {
    func rate(videoId: String, _ status: LikeStatus) async throws {}

    func watchQueue(_ endpoint: WatchEndpoint) async throws -> WatchQueue { WatchQueue(songs: [], currentIndex: 0) }
    func watchQueueContinuation(_ token: String) async throws -> SongsContinuation { .init(songs: [], continuation: nil) }
    func lyrics(browseId: String) async throws -> Lyrics { Lyrics(lines: []) }
    func related(browseId: String) async throws -> [Shelf] { [] }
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

/// An engine that plays at once and whose time moves only when a test moves it.
@MainActor
private final class StillEngine: PlaybackEngine {
    weak var delegate: (any PlaybackEngineDelegate)?
    var position: TimeInterval = 0
    var duration: TimeInterval = 0
    var bufferedFraction: Double { 1 }
    /// False: a song stays loading until a test says it plays.
    var startsAtOnce = true

    func load(_ song: Song, autoplay: Bool, startAt: TimeInterval) {
        position = startAt
        duration = song.duration ?? 0
        delegate?.engine(self, didChange: startsAtOnce ? .playing : .loading)
    }
    func prepareNext(_ song: Song?) {}
    func play() { delegate?.engine(self, didChange: .playing) }
    func pause() { delegate?.engine(self, didChange: .paused) }
    func seek(to seconds: TimeInterval) { position = seconds }
    func stop() {}

    /// The song has played on to `seconds`.
    func reach(_ seconds: TimeInterval) {
        position = seconds
        delegate?.engine(self, didChange: .playing)
    }
}

@MainActor
@Suite struct IslandStateTests {
    private let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
    private let player: PlayerStore
    private let engine = StillEngine()
    private let equalizer = EqualizerStore(defaults: UserDefaults(suiteName: "boom.tests.\(UUID().uuidString)")!)

    init() {
        player = PlayerStore(api: QuietAPI(), engine: engine, defaults: UserDefaults(suiteName: "boom.tests.\(UUID().uuidString)")!)
    }

    private var state: IslandState? { IslandState(player: player, equalizer: equalizer, now: now) }

    private func playLong(_ count: Int = 1, duration: TimeInterval? = 200) {
        let songs = (0..<count).map {
            Song(videoId: "v\($0)", title: "Song \($0)", artists: [ArtistRef(name: "Someone")], duration: duration)
        }
        player.play(songs: songs)
    }

    @Test func nothingLoadedShowsNothing() {
        #expect(state == nil)
    }

    @Test func playingRunsByItselfFromWhereTheSongIs() throws {
        playLong()
        engine.reach(30)
        let state = try #require(state)
        #expect(state.title == "Song 0")
        #expect(state.artist == "Someone")
        #expect(state.isPlaying)
        #expect(state.position == .running(since: now.addingTimeInterval(-30)))
        #expect(state.runningSpan == now.addingTimeInterval(-30)...now.addingTimeInterval(170))
        #expect(state.duration == 200)
    }

    @Test func pausedStandsStill() throws {
        playLong()
        engine.reach(50)
        player.pause()
        let state = try #require(state)
        #expect(!state.isPlaying)
        #expect(state.position == .stopped(at: 50))
        #expect(state.runningSpan == nil)
        #expect(state.fraction(at: now.addingTimeInterval(500)) == 0.25)
    }

    @Test func aLoadingSongShowsPauseButStandsStill() throws {
        engine.startsAtOnce = false
        playLong()
        let state = try #require(state)
        #expect(state.isPlaying)
        #expect(state.position == .stopped(at: 0))
    }

    @Test func aSeekIsANewPictureAndATickIsNot() throws {
        playLong()
        engine.reach(30)
        let before = try #require(state)
        engine.reach(30.1)
        #expect(try #require(state).looksLike(before))
        player.seek(to: 120)
        let after = try #require(state)
        #expect(after.position == .running(since: now.addingTimeInterval(-120)))
        #expect(!after.looksLike(before))
    }

    @Test func aSongOfUnknownLengthHasNoBar() throws {
        playLong(duration: nil)
        engine.reach(12)
        let state = try #require(state)
        #expect(state.duration == nil)
        #expect(state.runningSpan == nil)
        #expect(state.elapsed(at: now) == 12)
        #expect(state.fraction(at: now) == 0)
    }

    @Test func eachRepeatMode() throws {
        playLong()
        for (mode, shown) in [(RepeatMode.off, IslandState.Repeat.off), (.all, .all), (.one, .one)] {
            player.setRepeatMode(mode)
            #expect(try #require(state).repeatMode == shown)
        }
    }

    @Test func likeAndShuffle() throws {
        playLong(3)
        #expect(try #require(state).isLiked == false)
        player.setLike(.like)
        #expect(try #require(state).isLiked)
        player.setLike(.dislike)
        #expect(try #require(state).isLiked == false)
        player.toggleShuffle()
        #expect(try #require(state).isShuffled)
    }

    @Test func nextExistsOnlyWhereThereIsASong() throws {
        playLong(2)
        #expect(try #require(state).hasNext)
        player.next()
        #expect(try #require(state).hasNext == false)
    }

    @Test func equaliserOffOnWithAPresetAndOnByHand() throws {
        playLong()
        equalizer.setEnabled(false)
        #expect(try #require(state).isEqualizerOn == false)
        let bass = try #require(equalizer.presets.first { $0.id == "bass-boost" })
        equalizer.select(bass)
        var state = try #require(state)
        #expect(state.isEqualizerOn && state.presetName == "Bass boost")
        equalizer.setGain(3, band: 9)
        state = try #require(self.state)
        #expect(state.isEqualizerOn && state.presetName == nil)
    }

    @Test func eachSleepTimer() throws {
        playLong()
        #expect(try #require(state).sleep == nil)
        let later = now.addingTimeInterval(900)
        player.setSleepTimer(.at(later))
        #expect(try #require(state).sleep == .at(later))
        player.setSleepTimer(.endOfSong)
        #expect(try #require(state).sleep == .endOfSong)
        player.setSleepTimer(nil)
        #expect(try #require(state).sleep == nil)
    }

    @Test func theNextPresetCyclesTheFavouritesOrElseTheBuiltInOnes() throws {
        let builtIn = equalizer.presets.filter(\.isBuiltIn)
        equalizer.select(builtIn[0])
        #expect(equalizer.nextQuickPreset == builtIn[1])
        equalizer.setFavorite(true, presetID: builtIn[2].id)
        equalizer.setFavorite(true, presetID: builtIn[4].id)
        #expect(equalizer.nextQuickPreset == builtIn[2])
        equalizer.select(builtIn[4])
        #expect(equalizer.nextQuickPreset == builtIn[2])
    }

    @Test func aStopEndsTheIsland() {
        playLong()
        player.stop()
        #expect(state == nil)
    }

    // MARK: Staleness

    @Test func aPlayingSongGoesStaleShortlyAfterItsEnd() throws {
        playLong()
        engine.reach(50)
        #expect(try #require(state).staleDate(sentAt: now) == now.addingTimeInterval(150 + 30))
    }

    @Test func aPausedSongNeverGoesStaleAndALoadingOneSoon() throws {
        engine.startsAtOnce = false
        playLong()
        #expect(try #require(state).staleDate(sentAt: now) == now.addingTimeInterval(180))
        engine.reach(50)
        player.pause()
        #expect(try #require(state).staleDate(sentAt: now) == nil)
    }

    @Test func aStaleIslandClaimsNothing() throws {
        playLong()
        engine.reach(150)
        player.setSleepTimer(.endOfSong)
        let stale = try #require(state).stale(at: now.addingTimeInterval(3600))
        #expect(!stale.isPlaying)
        #expect(stale.position == .stopped(at: 200))
        #expect(stale.runningSpan == nil)
        #expect(stale.sleep == nil)
    }

    // MARK: Texts by size

    @Test func longTextsAreCutByBytesAtCharacterBoundaries() throws {
        let family = "👨‍👩‍👧‍👦"
        let accented = "e" + String(repeating: "\u{0301}\u{0316}", count: 12)
        #expect(family.count == 1 && family.utf8.count == 25)
        #expect(accented.count == 1 && accented.utf8.count == 49)
        player.play(songs: [Song(
            videoId: "v", title: String(repeating: family, count: 400),
            artists: [ArtistRef(name: String(repeating: accented, count: 400))], duration: 200)])
        equalizer.saveCurrentAsPreset(named: String(repeating: "🏳️‍🌈é", count: 300))
        let state = try #require(state)
        #expect(state.title == String(repeating: family, count: 9))
        #expect(state.artist == String(repeating: accented, count: 3))
        let preset = try #require(state.presetName)
        #expect(preset.utf8.count <= 60 && String(repeating: "🏳️‍🌈é", count: 300).hasPrefix(preset))
        #expect(try JSONEncoder().encode(state).count < 2048)
    }

    @Test func aCharacterLargerThanTheLimitIsLeftOutWhole() {
        let huge = "a" + String(repeating: "\u{0301}", count: 200)
        #expect(("xy" + huge).prefix(utf8Bytes: 100) == "xy")
        #expect("héllo".prefix(utf8Bytes: 2) == "h")
        #expect("héllo".prefix(utf8Bytes: 3) == "hé")
    }
}

/// Each of the island's buttons, run against a real player and equaliser: each changes its own one thing.
@MainActor
@Suite struct IslandCommandTests {
    private let player: PlayerStore
    private let engine = StillEngine()
    private let equalizer = EqualizerStore(defaults: UserDefaults(suiteName: "boom.tests.\(UUID().uuidString)")!)

    /// The middle of three songs, one second in.
    init() {
        player = PlayerStore(api: QuietAPI(), engine: engine, defaults: UserDefaults(suiteName: "boom.tests.\(UUID().uuidString)")!)
        player.play(songs: (0..<3).map { Song(videoId: "v\($0)", title: "Song \($0)", artists: [], duration: 200) })
        player.next()
        engine.reach(1)
    }

    private func run(_ command: IslandCommand) {
        command.run(player: player, equalizer: equalizer)
    }

    @Test func pausePauses() {
        #expect(player.status == .playing)
        run(.pause)
        #expect(player.status == .paused)
    }

    @Test func playPlaysAPausedSong() {
        player.pause()
        #expect(player.status == .paused)
        run(.play)
        #expect(player.status == .playing)
    }

    @Test func playWhilePlayingLeavesItPlaying() {
        #expect(player.status == .playing)
        run(.play)
        #expect(player.status == .playing)
    }

    @Test func pauseWhilePausedLeavesItPaused() {
        player.pause()
        #expect(player.status == .paused)
        run(.pause)
        #expect(player.status == .paused)
    }

    @Test func previousGoesToTheSongBefore() {
        run(.previous)
        #expect(player.current?.videoId == "v0")
    }

    @Test func nextGoesToTheSongAfter() {
        run(.next)
        #expect(player.current?.videoId == "v2")
    }

    @Test func likeLikesAndTakesItBack() {
        run(.like)
        #expect(player.likeStatus == .like)
        run(.like)
        #expect(player.likeStatus == .indifferent)
    }

    @Test func shuffleShuffles() {
        #expect(!player.isShuffled)
        run(.shuffle)
        #expect(player.isShuffled)
    }

    @Test func repeatMovesToTheNextMode() {
        #expect(player.repeatMode == .off)
        run(.repeatMode)
        #expect(player.repeatMode == .all)
    }

    @Test func equaliserTurnsOnAndOff() {
        let before = equalizer.settings.isEnabled
        run(.equalizer)
        #expect(equalizer.settings.isEnabled == !before)
    }

    @Test func nextPresetMovesToTheNextPreset() {
        let builtIn = equalizer.presets.filter(\.isBuiltIn)
        equalizer.select(builtIn[0])
        run(.nextPreset)
        #expect(equalizer.selectedPresetID == builtIn[1].id)
        #expect(equalizer.settings.gains == builtIn[1].gains)
    }

    @Test func nextPresetNeverReplacesASoundTunedByHand() throws {
        let bass = try #require(equalizer.presets.first { $0.id == "bass-boost" })
        equalizer.select(bass)
        equalizer.setGain(3, band: 9)
        let tuned = equalizer.settings
        #expect(equalizer.selectedPresetID == nil)
        #expect(equalizer.nextQuickPreset == nil)
        run(.nextPreset)
        #expect(equalizer.settings == tuned)
        #expect(equalizer.selectedPresetID == nil)
    }

    @Test func nextPresetDoesNothingBeforeAnyPresetIsChosen() {
        let untouched = equalizer.settings
        run(.nextPreset)
        #expect(equalizer.settings == untouched)
        #expect(equalizer.selectedPresetID == nil)
    }
}

/// The order of the island's updates.
@MainActor
@Suite struct IslandOutboxTests {
    /// What the fake system was sent, and how many sends were in flight at most.
    @MainActor
    private final class System {
        var present: IslandState?
        var sent: [(title: String?, mayStart: Bool)] = []
        var inFlight = 0
        var mostInFlight = 0
        var refuses = false
    }

    private static func state(_ title: String, at seconds: TimeInterval = 0) -> IslandState {
        IslandState(
            title: title, artist: "", isPlaying: true, position: .running(since: Date(timeIntervalSinceReferenceDate: -seconds)),
            duration: 200, isLiked: false, isShuffled: false, repeatMode: .off, isEqualizerOn: false, presetName: nil,
            sleep: nil, hasNext: true)
    }

    private let system = System()
    private let outbox: IslandOutbox

    init() {
        let system = system
        outbox = IslandOutbox(present: { system.present }) { state, mayStart in
            system.inFlight += 1
            system.mostInFlight = max(system.mostInFlight, system.inFlight)
            try? await Task.sleep(for: .milliseconds(30))
            system.sent.append((state?.title, mayStart))
            system.inFlight -= 1
            return system.refuses ? nil : state
        }
    }

    @Test func oneSendAtATimeAndTheNewestGoesLast() async {
        system.present = Self.state("A")
        let first = Task { await outbox.refresh(mayStart: false) }
        while system.inFlight == 0 { await Task.yield() }
        system.present = Self.state("B")
        let second = Task { await outbox.refresh(mayStart: true) }
        system.present = Self.state("C")
        let third = Task { await outbox.refresh(mayStart: false) }
        _ = await (first.value, second.value, third.value)
        #expect(system.sent.map(\.title) == ["A", "C"])
        #expect(system.sent.last?.mayStart == true)
        #expect(system.mostInFlight == 1)
        #expect(outbox.shown?.title == "C")
    }

    @Test func aTickThatChangesNothingShownSendsNothing() async {
        system.present = Self.state("A")
        await outbox.refresh(mayStart: true)
        system.present = Self.state("A", at: 0.1)
        await outbox.refresh(mayStart: true)
        #expect(system.sent.count == 1)
        await outbox.refresh(mayStart: true, fresh: true)
        #expect(system.sent.count == 2)
    }

    @Test func aRefusedSendIsNotRememberedAsShown() async {
        system.refuses = true
        system.present = Self.state("A")
        await outbox.refresh(mayStart: true)
        #expect(outbox.shown == nil)
        system.refuses = false
        await outbox.refresh(mayStart: true)
        #expect(system.sent.count == 2)
        #expect(outbox.shown?.title == "A")
    }
}
