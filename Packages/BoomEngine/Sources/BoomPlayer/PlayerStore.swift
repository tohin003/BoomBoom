import BoomModels
import Foundation
import Observation

/// Where the current song is. Kept apart from `PlayerStore` so that only the views showing time redraw as it runs.
@MainActor
@Observable
public final class PlaybackClock {
    /// Seconds into the song.
    public internal(set) var position: TimeInterval = 0
    /// The song's length in seconds, 0 until known.
    public internal(set) var duration: TimeInterval = 0
    /// How much of the song has been fetched, 0...1 (the lighter part of the scrubber's track).
    public internal(set) var bufferedFraction: Double = 0

    public init() {}

    /// 0...1 for a progress bar.
    public var progress: Double { duration > 0 ? min(1, max(0, position / duration)) : 0 }
    public var remaining: TimeInterval { max(0, duration - position) }
}

/// The player as the screens see it: the queue, what is playing, and every control.
///
/// Read its properties from SwiftUI views (it is `@Observable`); call its methods from buttons. All of it lives on
/// the main actor. Time lives in `clock`.
@MainActor
@Observable
public final class PlayerStore: PlaybackEngineDelegate {
    // MARK: What the screens read

    /// Everything queued: songs already played, the current one, and what is up next.
    /// How the player came to the current song. It decides what happens when that song cannot be played.
    private enum Arrival {
        /// The listener picked this very song (a tap on it): a failure is shown, with a way to try again.
        case chosen
        /// The queue moved on to it (the song before ended, or the listener skipped): an unplayable song is passed
        /// over, as long as that does not happen `failuresInARow` times running (then the trouble is not the song).
        case passing(failuresInARow: Int)
    }

    /// Shuffle is either off, or on together with the order to put back when it is turned off.
    private enum Shuffle {
        case off
        case on(orderBefore: [UUID])
    }

    public private(set) var queue: [QueueEntry] = []
    public private(set) var currentEntryID: UUID?
    /// The listener's setting, like repeat: it stays on for every list started after it, and across launches.
    private var shuffle = Shuffle.off {
        didSet { defaults.set(isShuffled, forKey: Keys.shuffle) }
    }
    @ObservationIgnored private var arrival = Arrival.chosen
    @ObservationIgnored private var skipTask: Task<Void, Never>?
    /// After this many unplayable songs in a row the player stops passing over them.
    private static let mostSkipsInARow = 3
    public private(set) var status: PlaybackStatus = .idle
    /// What the queue was started from ("Playing from …").
    public private(set) var source: QueueSource?
    public private(set) var repeatMode: RepeatMode
    /// True while the songs up next are in shuffled order.
    public var isShuffled: Bool {
        if case .on = shuffle { return true }
        return false
    }

    /// The listener's rating of the current song.
    public var likeStatus: LikeStatus { current?.likeStatus ?? .indifferent }
    public private(set) var sleepTimer: SleepTimer?
    /// The audio format being heard: "Opus · 141 kbps · 48 kHz". Nil until known.
    public private(set) var audioFormat: String?
    /// Where the sound is going: "AirPods Pro · 48 kHz · not resampled". Nil until something plays.
    public private(set) var audioOutput: String?
    /// When on, a radio of similar songs carries on after the last queued song.
    public var isAutoplayEnabled: Bool {
        didSet {
            defaults.set(isAutoplayEnabled, forKey: Keys.autoplay)
            prepareNext()
        }
    }
    /// The player's own loudness, 0...1, on top of the system's (the Mac's volume slider). Kept across launches.
    /// Nothing sets it on the iPhone, where it stays 1.
    public var volume: Float {
        didSet {
            let clamped = Self.clamped(volume)
            // Under @Observable, setting it here runs this observer again, with the value in range.
            guard clamped == volume else { volume = clamped; return }
            defaults.set(volume, forKey: Keys.volume)
            engine.setVolume(volume)
            if volume > 0 { unmutedVolume = volume }
        }
    }
    /// The level `toggleMute` brings back: the last volume above zero, one for every volume control.
    @ObservationIgnored private var unmutedVolume: Float = 0.6
    public let clock = PlaybackClock()

    /// Silences the player, or brings back the last level it had above zero.
    public func toggleMute() {
        volume = volume > 0 ? 0 : max(unmutedVolume, 0.05)
    }

    private static func clamped(_ volume: Float) -> Float { volume.isNaN ? 1 : min(max(volume, 0), 1) }

    public var currentIndex: Int? {
        guard let currentEntryID else { return nil }
        return queue.firstIndex { $0.id == currentEntryID }
    }

    public var current: Song? { currentIndex.map { queue[$0].song } }

    /// The entries after the current one.
    public var upNext: [QueueEntry] {
        guard let index = currentIndex, index + 1 < queue.count else { return [] }
        return Array(queue[(index + 1)...])
    }

    /// True when the play button should show "pause": playing, or about to.
    public var isPlayingOrAboutTo: Bool {
        switch status {
        case .playing, .loading, .buffering: true
        case .idle, .paused, .failed: false
        }
    }

    public var hasNext: Bool {
        guard let index = currentIndex else { return false }
        return index + 1 < queue.count || continuation != nil
    }

    public var hasPrevious: Bool { (currentIndex ?? 0) > 0 }

    // MARK: Inside

    @ObservationIgnored private let api: any MusicAPI
    @ObservationIgnored private let engine: any PlaybackEngine
    @ObservationIgnored private let defaults: UserDefaults
    /// Loads more of a radio queue.
    /// Where the radio carries on from. Observed, because whether there is a next song depends on it.
    private var continuation: String?
    /// Goes up whenever the queue is replaced, so answers to older requests are dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var sleepTask: Task<Void, Never>?
    /// The queue (its `generation`) a request for more is out for; nil while none is. A request for an earlier queue
    /// does not hold up this one.
    @ObservationIgnored private var fetchingMoreFor: Int?
    @ObservationIgnored private var extras: [String: (lyrics: String?, related: String?)] = [:]
    /// Called after anything a Lock Screen would show has changed (song, playing or paused, a jump in time).
    @ObservationIgnored public var onChange: (@MainActor (PlayerStore) -> Void)?
    /// Called once each time the listener has really heard a song: 30 seconds of it playing, or half of a song shorter
    /// than a minute. Paused time and seeking do not count; a song on repeat counts each time round.
    @ObservationIgnored public var onListen: (@MainActor (Song) -> Void)?
    /// How long the current song has been heard this time round, and where and when that was last looked at.
    @ObservationIgnored private var heard: TimeInterval = 0
    @ObservationIgnored private var heardMark: (position: TimeInterval, at: Date)?
    @ObservationIgnored private var didCountListen = false

    private enum Keys {
        static let repeatMode = "player.repeatMode"
        static let shuffle = "player.shuffle"
        static let autoplay = "player.autoplay"
        static let volume = "player.volume"
    }

    public init(api: any MusicAPI, engine: any PlaybackEngine, defaults: UserDefaults = .standard) {
        self.api = api
        self.engine = engine
        self.defaults = defaults
        repeatMode = defaults.string(forKey: Keys.repeatMode).flatMap(RepeatMode.init(rawValue:)) ?? .off
        if defaults.bool(forKey: Keys.shuffle) { shuffle = .on(orderBefore: []) }
        isAutoplayEnabled = defaults.object(forKey: Keys.autoplay) as? Bool ?? true
        let saved = defaults.object(forKey: Keys.volume) == nil ? 1 : defaults.float(forKey: Keys.volume)
        volume = Self.clamped(saved)
        if volume > 0 { unmutedVolume = volume }
        engine.delegate = self
        engine.setVolume(volume)
    }

    // MARK: Starting playback

    /// Plays one song now and fills the queue with a radio based on it (a tap on a song in search or on Home).
    public func play(_ song: Song) {
        let entry = QueueEntry(song: song)
        replaceQueue(
            [entry], current: entry.id,
            source: QueueSource(kind: .radio, label: "Radio", title: song.title))
        let request = generation
        Task {
            guard let radio = try? await api.watchQueue(WatchEndpoint(videoId: song.videoId)),
                  request == generation else { return }
            rememberExtras(for: song.videoId, from: radio)
            // The radio starts with the song itself; everything after it goes up next.
            let own = radio.songs.firstIndex { $0.videoId == song.videoId }
            // The radio's copy knows the song's video version, which the tapped row does not: the entry takes it,
            // in place.
            if let own, let version = radio.songs[own].videoVersion,
               let index = queue.firstIndex(where: { $0.id == entry.id }) {
                queue[index].song.videoVersion = version
            }
            let start = own.map { $0 + 1 } ?? 0
            appendArrivals(radio.songs[min(start, radio.songs.count)...].filter(\.isAvailable))
            continuation = radio.continuation
            prepareNext()
        }
    }

    /// Plays a list (an album, a playlist, "Top songs") from the song at `index`. `shuffled` sets shuffle for it (the
    /// list's own Play or Shuffle button); nil keeps the listener's setting (a tap on one of its songs).
    public func play(songs: [Song], startAt index: Int = 0, source: QueueSource? = nil, shuffled: Bool? = nil) {
        let playable = songs.enumerated().filter { $0.element.isAvailable || $0.offset == index }
        guard !playable.isEmpty else { return }
        let entries = playable.map { QueueEntry(song: $0.element) }
        let position = playable.firstIndex { $0.offset == index } ?? 0
        replaceQueue(entries, current: entries[position].id, source: source, shuffled: shuffled)
    }

    /// Plays what a button's endpoint describes: "Shuffle", "Radio", "Play" on a playlist card.
    public func play(_ endpoint: WatchEndpoint, source: QueueSource? = nil, shuffled: Bool? = nil) {
        generation += 1
        let request = generation
        if queue.isEmpty { status = .loading }
        Task {
            do {
                let result = try await api.watchQueue(endpoint)
                guard request == generation else { return }
                let songs = result.songs.filter(\.isAvailable)
                guard !songs.isEmpty else {
                    if queue.isEmpty { status = .failed("Nothing to play here.") }
                    return
                }
                let entries = songs.map { QueueEntry(song: $0) }
                let wanted = result.songs.indices.contains(result.currentIndex)
                    ? result.songs[result.currentIndex].videoId : songs[0].videoId
                let start = entries.first { $0.song.videoId == wanted } ?? entries[0]
                if let videoId = endpoint.videoId { rememberExtras(for: videoId, from: result) }
                replaceQueue(entries, current: start.id, source: source, shuffled: shuffled, keepsOrder: true)
                continuation = result.continuation
            } catch {
                guard request == generation else { return }
                if queue.isEmpty { status = .failed("Couldn't load this. Check your connection.") }
            }
        }
    }

    /// Starts a radio of songs like `song`.
    public func startRadio(from song: Song) {
        play(song)
    }

    // MARK: Transport

    public func togglePlayPause() {
        switch status {
        case .playing, .buffering, .loading: pause()
        case .paused: resume()
        case .failed: retry()
        case .idle: break
        }
    }

    public func resume() {
        guard current != nil else { return }
        // At the very end of the last song, "play" starts it again.
        if clock.duration > 0, clock.position >= clock.duration - 0.25 { seek(to: 0) }
        engine.play()
    }

    public func pause() {
        engine.pause()
    }

    /// Tries the current song again after a failure.
    public func retry() {
        guard let song = current else { return }
        skipTask?.cancel()
        arrival = .chosen
        start(song, at: 0)
    }

    public func seek(to seconds: TimeInterval) {
        guard current != nil else { return }
        let target = max(0, clock.duration > 0 ? min(seconds, clock.duration) : seconds)
        // Back from the very end of the song: it is played again, a new play.
        if clock.duration > 0, clock.position >= clock.duration - 0.25, target < clock.position { startListening() }
        engine.seek(to: target)
        clock.position = target
        heardMark = (target, Date())
        onChange?(self)
    }

    /// The next song. At the end of the queue: loads more of a radio.
    public func next() {
        guard let index = currentIndex else { return }
        if index + 1 < queue.count {
            move(to: queue[index + 1].id)
        } else {
            fetchMore(thenAdvance: true)
        }
    }

    /// Back to the start of the song, or to the song before when already near the start.
    public func previous() {
        guard let index = currentIndex else { return }
        if clock.position > 3 || index == 0 {
            seek(to: 0)
            if status == .paused { resume() }
        } else {
            move(to: queue[index - 1].id)
        }
    }

    /// Plays a queued entry now (a tap in "Up next").
    public func jump(to entryID: UUID) {
        guard queue.contains(where: { $0.id == entryID }) else { return }
        move(to: entryID, arrival: .chosen)
    }

    public func stop() {
        generation += 1
        skipTask?.cancel()
        engine.stop()
        ticker?.cancel()
        queue = []
        currentEntryID = nil
        continuation = nil
        source = nil
        status = .idle
        clock.position = 0
        clock.duration = 0
        clock.bufferedFraction = 0
        setSleepTimer(nil)
        onChange?(self)
    }

    // MARK: Queue

    /// Puts songs right after the current one.
    public func playNext(_ songs: [Song]) {
        let entries = songs.filter(\.isAvailable).map { QueueEntry(song: $0) }
        guard !entries.isEmpty else { return }
        guard let index = currentIndex else {
            play(songs: songs)
            return
        }
        queue.insert(contentsOf: entries, at: index + 1)
        // Kept first in the order that shuffle off puts back.
        if case .on(let order) = shuffle { shuffle = .on(orderBefore: entries.map(\.id) + order) }
        prepareNext()
    }

    /// Puts songs at the end of the queue.
    public func addToQueue(_ songs: [Song]) {
        let entries = songs.filter(\.isAvailable).map { QueueEntry(song: $0) }
        guard !entries.isEmpty else { return }
        guard currentIndex != nil else {
            play(songs: songs)
            return
        }
        queue.append(contentsOf: entries)
        if case .on(let order) = shuffle { shuffle = .on(orderBefore: order + entries.map(\.id)) }
        prepareNext()
    }

    /// Reorders the queue (drag in "Up next"). Offsets are positions in `queue`.
    public func moveQueue(fromOffsets source: IndexSet, toOffset destination: Int) {
        let moving = source.filter { queue.indices.contains($0) }.map { queue[$0] }
        guard !moving.isEmpty else { return }
        let ids = Set(moving.map(\.id))
        let before = queue[..<min(max(destination, 0), queue.count)].filter { !ids.contains($0.id) }.count
        queue.removeAll { ids.contains($0.id) }
        queue.insert(contentsOf: moving, at: min(before, queue.count))
        // The listener has put the queue in an order of their own: that is now the order to keep.
        if isShuffled { shuffle = .on(orderBefore: queue.map(\.id)) }
        prepareNext()
    }

    public func removeFromQueue(_ entryIDs: Set<UUID>) {
        guard !entryIDs.isEmpty else { return }
        if let currentEntryID, entryIDs.contains(currentEntryID), let index = currentIndex {
            // The current song goes: carry on with the next that stays, or stop.
            if let successor = queue[(index + 1)...].first(where: { !entryIDs.contains($0.id) }) {
                queue.removeAll { entryIDs.contains($0.id) }
                move(to: successor.id)
            } else {
                stop()
            }
            return
        }
        queue.removeAll { entryIDs.contains($0.id) }
        prepareNext()
    }

    /// Empties "Up next", keeping what has played and the current song.
    public func clearUpNext() {
        guard let index = currentIndex else { return }
        queue.removeSubrange((index + 1)...)
        continuation = nil
        prepareNext()
    }

    public func toggleShuffle() {
        defer { prepareNext() }
        let index = currentIndex ?? -1
        let upcoming = index + 1 < queue.count ? Array(queue[(index + 1)...]) : []
        switch shuffle {
        case .off:
            shuffle = .on(orderBefore: upcoming.map(\.id))
            if !upcoming.isEmpty { queue.replaceSubrange((index + 1)..., with: upcoming.shuffled()) }
        case .on(let orderBefore):
            shuffle = .off
            guard !upcoming.isEmpty, !orderBefore.isEmpty else { return }
            // Back to the order from before, for the entries that are still queued; newer ones keep their place
            // after them.
            let rank = Dictionary(orderBefore.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
            let restored = upcoming.enumerated().sorted { a, b in
                let left = rank[a.element.id] ?? Int.max, right = rank[b.element.id] ?? Int.max
                return left == right ? a.offset < b.offset : left < right
            }.map(\.element)
            queue.replaceSubrange((index + 1)..., with: restored)
        }
    }

    public func cycleRepeatMode() {
        switch repeatMode {
        case .off: setRepeatMode(.forever)
        case .forever: setRepeatMode(.once)
        case .once: setRepeatMode(.off)
        }
    }

    public func setRepeatMode(_ mode: RepeatMode) {
        repeatMode = mode
        defaults.set(mode.rawValue, forKey: Keys.repeatMode)
        prepareNext()
    }

    // MARK: The current song's extras

    /// Rates the current song. Shows at once; put back if YouTube Music refuses.
    public func setLike(_ newStatus: LikeStatus) {
        guard let index = currentIndex else { return }
        let entry = queue[index]
        let before = entry.song.likeStatus
        queue[index].song.likeStatus = newStatus
        onChange?(self)
        Task {
            do {
                try await api.rate(videoId: entry.song.videoId, newStatus)
            } catch {
                // Refused: put the rating back on that entry, wherever in the queue it is now.
                guard let index = queue.firstIndex(where: { $0.id == entry.id }),
                      queue[index].song.likeStatus == newStatus else { return }
                queue[index].song.likeStatus = before
                onChange?(self)
            }
        }
    }

    /// The current song's lyrics, or nil when it has none.
    public func lyrics() async throws -> Lyrics? {
        guard let song = current else { return nil }
        guard let browseId = try await extras(for: song).lyrics else { return nil }
        return try await api.lyrics(browseId: browseId)
    }

    /// The shelves of the player's "Related" tab for the current song.
    public func related() async throws -> [Shelf] {
        guard let song = current else { return [] }
        guard let browseId = try await extras(for: song).related else { return [] }
        return try await api.related(browseId: browseId)
    }

    /// Pauses after a while, or at the end of the song. Nil turns the timer off.
    public func setSleepTimer(_ timer: SleepTimer?) {
        sleepTask?.cancel()
        sleepTimer = timer
        guard case .at(let date) = timer else { return }
        sleepTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow)))
            guard let self, !Task.isCancelled else { return }
            self.pause()
            self.sleepTimer = nil
        }
    }

    // MARK: PlaybackEngineDelegate

    public func engine(_ engine: any PlaybackEngine, didChange state: EngineState) {
        switch state {
        case .loading: status = .loading
        case .playing: status = .playing
        case .paused: status = .paused
        case .buffering: status = .buffering
        case .failed(let message):
            status = .failed(message)
            passOverIfUnplayable()
        }
        if status == .playing, case .passing = arrival { arrival = .passing(failuresInARow: 0) }
        syncClock()
        if status == .playing || status == .buffering || status == .loading { startTicker() } else { ticker?.cancel() }
        onChange?(self)
    }

    public func engineDidAdvanceToPreparedSong(_ engine: any PlaybackEngine) {
        guard let successor = successorForAutoAdvance() else { return }
        currentEntryID = successor.id
        startListening()
        didChangeSong()
        if sleepTimer == .endOfSong {
            pause()
            sleepTimer = nil
        }
    }

    public func engineDidFinishSong(_ engine: any PlaybackEngine) {
        if sleepTimer == .endOfSong {
            sleepTimer = nil
            status = .paused
            syncClock()
            onChange?(self)
            return
        }
        if repeatMode != .off, let song = current {
            startListening()
            start(song, at: 0)
            // After the load, so the song that now follows is prepared behind this last play.
            if repeatMode == .once { setRepeatMode(.off) }
        } else if let successor = successorForAutoAdvance() {
            move(to: successor.id)
        } else if isAutoplayEnabled, continuation != nil || source?.kind != .radio {
            fetchMore(thenAdvance: true)
        } else {
            status = .paused
            syncClock()
            onChange?(self)
        }
    }

    // MARK: Inside: moving through the queue

    /// `shuffled` sets shuffle for the new queue; nil keeps it as it is. Shuffled, the chosen song comes first and
    /// every other one follows in random order, unless `keepsOrder`: a queue the service returned keeps its order, and
    /// shuffle on then records that same order for when it goes off.
    private func replaceQueue(
        _ entries: [QueueEntry], current: UUID, source: QueueSource?, shuffled: Bool? = nil, keepsOrder: Bool = false
    ) {
        generation += 1
        if shuffled ?? isShuffled, let chosen = entries.first(where: { $0.id == current }) {
            let others = entries.filter { $0.id != current }
            queue = keepsOrder ? entries : [chosen] + others.shuffled()
            shuffle = .on(orderBefore: others.map(\.id))
        } else {
            queue = entries
            shuffle = .off
        }
        continuation = nil
        self.source = source
        move(to: current, arrival: .chosen)
    }

    /// Songs that join the end of the queue by themselves (a radio, more of it, autoplay after a list). They keep the
    /// order the service gave, shuffle or not, and that order is recorded for when shuffle goes off.
    private func appendArrivals(_ songs: [Song]) {
        let entries = songs.map { QueueEntry(song: $0) }
        guard case .on(let orderBefore) = shuffle else {
            queue.append(contentsOf: entries)
            return
        }
        shuffle = .on(orderBefore: orderBefore + entries.map(\.id))
        queue.append(contentsOf: entries)
    }

    /// Makes an entry the current song and starts it. `arrival` says whether the listener picked it or the queue
    /// moved on to it; passing over keeps count of failures in a row.
    private func move(to entryID: UUID, arrival next: Arrival = .passing(failuresInARow: 0)) {
        guard let entry = queue.first(where: { $0.id == entryID }) else { return }
        skipTask?.cancel()
        switch (arrival, next) {
        case (.passing(let failures), .passing) where status.isFailure:
            arrival = .passing(failuresInARow: failures)
        default:
            arrival = next
        }
        currentEntryID = entryID
        startListening()
        start(entry.song, at: 0)
        didChangeSong()
    }

    /// The current song cannot be played. If the queue was passing through it, move on after a moment.
    private func passOverIfUnplayable() {
        guard case .passing(let failures) = arrival, failures + 1 < Self.mostSkipsInARow,
              let index = currentIndex, index + 1 < queue.count else { return }
        arrival = .passing(failuresInARow: failures + 1)
        let failed = currentEntryID
        skipTask?.cancel()
        skipTask = Task { [weak self] in
            // Long enough to read what went wrong.
            try? await Task.sleep(for: .milliseconds(1200))
            guard let self, !Task.isCancelled, self.currentEntryID == failed, self.status.isFailure,
                  let index = self.currentIndex, index + 1 < self.queue.count else { return }
            self.move(to: self.queue[index + 1].id)
        }
    }

    /// Loads the song into the engine. Not a new play by itself: a retry carries on the play that failed.
    private func start(_ song: Song, at seconds: TimeInterval) {
        clock.position = seconds
        clock.duration = song.duration ?? 0
        clock.bufferedFraction = 0
        status = .loading
        engine.load(song, autoplay: true, startAt: seconds)
    }

    private func didChangeSong() {
        syncClock()
        prepareNext()
        if let index = currentIndex, index >= queue.count - 3 { fetchMore(thenAdvance: false) }
        onChange?(self)
    }

    /// The entry that follows by itself when the current song ends.
    private func successorForAutoAdvance() -> QueueEntry? {
        guard repeatMode == .off, let index = currentIndex, index + 1 < queue.count else { return nil }
        return queue[index + 1]
    }

    private func prepareNext() {
        let successor = successorForAutoAdvance()
        engine.prepareNext(successor?.song)
        // And the few after that, for fetching ahead.
        guard let successor, let index = queue.firstIndex(where: { $0.id == successor.id }) else {
            engine.fetchAhead([])
            return
        }
        engine.fetchAhead(queue[(index + 1)...].prefix(3).map(\.song))
    }

    /// Loads more of the radio. At the end of a plain list, starts a radio from its last song when autoplay is on.
    private func fetchMore(thenAdvance: Bool) {
        guard fetchingMoreFor != generation, let last = queue.last else { return }
        let token = continuation
        guard token != nil || (isAutoplayEnabled && thenAdvance) else { return }
        let request = generation
        fetchingMoreFor = request
        let known = Set(queue.map(\.song.videoId))
        Task {
            defer { if fetchingMoreFor == request { fetchingMoreFor = nil } }
            var songs: [Song] = []
            var nextToken: String?
            if let token {
                guard let more = try? await api.watchQueueContinuation(token) else {
                    // The request failed (a lost connection): the radio's place is kept, so that it carries on
                    // the next time more is asked for, instead of ending here.
                    return
                }
                songs = more.songs
                nextToken = more.continuation
            } else if let radio = try? await api.watchQueue(WatchEndpoint(videoId: last.song.videoId)) {
                songs = radio.songs
                nextToken = radio.continuation
            }
            guard request == generation else { return }
            continuation = nextToken
            appendArrivals(songs.filter { $0.isAvailable && !known.contains($0.videoId) })
            prepareNext()
            if thenAdvance {
                if let index = currentIndex, index + 1 < queue.count {
                    move(to: queue[index + 1].id)
                } else {
                    status = .paused
                    onChange?(self)
                }
            }
        }
    }

    private func rememberExtras(for videoId: String, from queue: WatchQueue) {
        extras[videoId] = (queue.lyricsBrowseId, queue.relatedBrowseId)
    }

    private func extras(for song: Song) async throws -> (lyrics: String?, related: String?) {
        if let known = extras[song.videoId] { return known }
        let result = try await api.watchQueue(WatchEndpoint(videoId: song.videoId))
        rememberExtras(for: song.videoId, from: result)
        return (result.lyricsBrowseId, result.relatedBrowseId)
    }

    // MARK: Inside: time

    private func syncClock() {
        clock.position = engine.position
        let duration = engine.duration
        if duration > 0 { clock.duration = duration }
        clock.bufferedFraction = engine.bufferedFraction
        let format = engine.formatDescription
        if format != audioFormat { audioFormat = format }
        let output = format == nil ? nil : engine.outputDescription
        if output != audioOutput { audioOutput = output }
        noteListening()
    }

    /// A song starts (again): nothing of it heard yet.
    private func startListening() {
        heard = 0
        heardMark = nil
        didCountListen = false
    }

    /// Adds the time heard since the last look, and counts the song once enough of it has been heard.
    private func noteListening() {
        let now = Date()
        let position = clock.position
        defer { heardMark = (position, now) }
        guard status == .playing, !didCountListen, let mark = heardMark, let song = current else { return }
        let moved = position - mark.position
        // The position can only run as fast as time passes: a bigger jump is a seek, not listening.
        if moved > 0, moved <= now.timeIntervalSince(mark.at) + 1 { heard += moved }
        let needed = clock.duration > 0 && clock.duration < 60 ? clock.duration / 2 : 30
        guard heard >= needed else { return }
        didCountListen = true
        onListen?(song)
    }

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, !Task.isCancelled else { return }
                self.syncClock()
            }
        }
    }
}
