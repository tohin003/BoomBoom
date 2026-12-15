#if os(macOS)
import BoomModels
import Foundation
import Observation

/// The Mac's Song / Video switch in full Now Playing: what the listener chose (remembered for the next tracks) and
/// the picture's life. The picture view says whether it is on screen and when its first picture is up; the picture
/// is fetched through the engine only while it is wanted there, and let go `VideoState.grace` after it stops being.
@MainActor
@Observable
public final class VideoStore {
    public private(set) var state: VideoState
    /// The picture of the playing track's video while it is wanted or resting (`VideoState.heldSource`). Nil
    /// otherwise.
    public private(set) var picture: PictureTrack?

    @ObservationIgnored private var context = VideoState.Context(source: nil, isOnScreen: false)
    @ObservationIgnored private var viewers: Set<ObjectIdentifier> = []
    @ObservationIgnored private let engine: LiveEngine
    @ObservationIgnored private let player: PlayerStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: @MainActor () -> Date
    /// Runs once a second while the state needs time to pass (`tick`); nil otherwise.
    @ObservationIgnored private var ticker: Task<Void, Never>?

    /// For test runs without an account: a song made to have this video version. Set by the Mac's diagnostics
    /// (`-BoomVideoCounterpart`); nil otherwise.
    @ObservationIgnored public var madeUp: (songId: String, version: VideoVersion)? {
        didSet { sourceMayHaveChanged() }
    }

    static let modeKey = "player.videoMode"

    init(
        engine: LiveEngine, player: PlayerStore, defaults: UserDefaults = .standard,
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.engine = engine
        self.player = player
        self.defaults = defaults
        self.now = now
        state = defaults.string(forKey: Self.modeKey) == VideoMode.video.rawValue ? .video(.off) : .song
        context.source = source
        watchPlayingTrack()
    }

    /// The video of what is playing; nil when it has none, and then there is no switch.
    public var source: VideoSource? {
        guard var song = player.current else { return nil }
        if let madeUp, madeUp.songId == song.videoId { song.videoVersion = madeUp.version }
        return VideoSource(song)
    }

    public func choose(_ mode: VideoMode) {
        defaults.set(mode.rawValue, forKey: Self.modeKey)
        send(.chose(mode))
    }

    /// A picture view came on screen or left it (Now Playing closed, the window closed or covered, the app hidden).
    /// Counted per view, so that a view put up in place of another is not undone by the old one leaving after it.
    public func setOnScreen(_ isOnScreen: Bool, viewer: ObjectIdentifier) {
        if isOnScreen { viewers.insert(viewer) } else { viewers.remove(viewer) }
        guard context.isOnScreen != !viewers.isEmpty else { return }
        context.isOnScreen = !viewers.isEmpty
        send(.contextChanged)
    }

    public func pictureShown(for source: VideoSource) {
        send(.firstFrame(source))
    }

    public func pictureMissing(for source: VideoSource) {
        send(.pictureMissing(source))
    }

    public func pictureFailed(for source: VideoSource, _ message: String) {
        send(.failed(source, message))
    }

    /// The moment of the video that matches the sound heard now; nil when no picture is wanted, or the video has
    /// nothing for this moment.
    public var videoTime: TimeInterval? {
        state.wantedSource?.videoTime(at: engine.heardPosition)
    }

    /// True while the sound moves (not paused, loading or waiting for audio).
    public var isPlaying: Bool { player.status == .playing }

    /// Once a second while a picture is in hand: a rest whose time is up ends, and the engine learns where the
    /// listener is in a wanted video.
    func tick() {
        if case .resting = state { send(.timePassed) }
        guide()
    }

    /// Whether the once-a-second `tick` runs.
    var isTicking: Bool { ticker != nil }

    /// The one place the state changes. What is held and fetched follows it.
    private func send(_ event: VideoState.Event) {
        context.now = now()
        let before = state
        state = before.after(event, in: context)
        if state != before {
            let line = "video \(Self.describe(before)) -> \(Self.describe(state))"
            BoomTrace.note(line)
            if defaults.bool(forKey: "BoomTrace") { print("BOOM " + line) }
        }
        follow()
        keepTime()
    }

    /// Time matters only while a picture is in hand: a rest runs out, a wanted picture follows the listener. Song,
    /// off and failed wait for an event, so nothing wakes then.
    private func keepTime() {
        guard state.heldSource != nil else {
            ticker?.cancel()
            ticker = nil
            return
        }
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                self.tick()
            }
        }
    }

    /// Makes what is held and fetched match the state: the wanted source's picture is fetched from the listener's
    /// place on; a resting one is kept but not fetched; anything else is let go. It may run again from inside itself
    /// (a failure the engine reports at once), so it reads only the state and tells the engine last.
    private func follow() {
        if let picture, picture.videoId != state.heldSource?.videoId || picture.failure != nil {
            self.picture = nil
        }
        guard let source = state.wantedSource else {
            engine.showPicture(nil, at: 0)
            return
        }
        if picture == nil {
            let track = PictureTrack(videoId: source.videoId)
            track.onUpdate = { [weak self, weak track] in
                guard let self, let track, let failure = track.failure, self.picture === track,
                      let wanted = self.state.wantedSource, wanted.videoId == track.videoId
                else { return }
                self.pictureFailed(for: wanted, failure)
            }
            picture = track
        }
        guide()
    }

    private func guide() {
        guard let picture, let time = videoTime else { return }
        engine.showPicture(picture, at: time)
    }

    private func watchPlayingTrack() {
        withObservationTracking {
            _ = player.current?.videoId
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.watchPlayingTrack()
                self.sourceMayHaveChanged()
            }
        }
    }

    private func sourceMayHaveChanged() {
        let source = source
        guard source != context.source else { return }
        context.source = source
        send(.contextChanged)
    }

    /// For the trace: the state with ids, no titles.
    public static func describe(_ state: VideoState) -> String {
        switch state {
        case .song: "song"
        case .video(.off): "video(off)"
        case .video(.gettingReady(let source)): "video(gettingReady \(source.videoId))"
        case .video(.showing(let source)): "video(showing \(source.videoId))"
        case .video(.failed(let source, let message)): "video(failed \(source.videoId): \(message))"
        case .resting(let mode, let source, _): "resting(\(mode.rawValue) \(source.videoId))"
        }
    }
}
#endif
