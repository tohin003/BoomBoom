#if os(macOS)
import BoomAudio
import BoomModels
import Foundation
import Testing
@testable import BoomPlayer

/// The Mac's video store with a real engine on a made-up tab: the picture it holds follows its one state value.
@MainActor
@Suite struct VideoStoreTests {
    @MainActor private final class Rig {
        let capture = CaptureRig()
        let engine: LiveEngine
        let player: PlayerStore
        let store: VideoStore

        init() {
            let defaults = UserDefaults(suiteName: "boom.video.\(UUID().uuidString)")!
            engine = LiveEngine(broker: capture.broker, system: SystemAudio(), rendersOffline: true)
            player = PlayerStore(api: StubAPI(), engine: engine, defaults: defaults)
            player.isAutoplayEnabled = false
            store = VideoStore(engine: engine, player: player, defaults: defaults, now: { [clock = capture.clock] in clock.now })
        }

        /// Lets the store hear about a change of track, which reaches it a turn later.
        func settle() async {
            for _ in 0..<20 { await Task.yield() }
        }
    }

    private func video(_ id: String) -> VideoSource { VideoSource(songId: id, videoId: id, version: nil) }

    @Test func thePictureIsLetGoOnEachWayOfNoLongerBeingWanted() async throws {
        let rig = Rig()
        let viewer = ObjectIdentifier(rig)
        let m = "mmmmmmmmmmm", n = "nnnnnnnnnnn"
        rig.player.play(songs: [
            Song(videoId: m, title: "M", duration: 200, kind: .video),
            Song(videoId: n, title: "N", duration: 200, kind: .video),
            Song(videoId: "sssssssssss", title: "S", duration: 200),
        ])
        await rig.settle()
        rig.store.setOnScreen(true, viewer: viewer)
        rig.store.choose(.video)
        #expect(rig.store.state == .video(.gettingReady(video(m))))
        let first = try #require(rig.store.picture)

        // Song chosen: the picture rests for the grace, a way back within it finds it at once, then it goes.
        rig.store.choose(.song)
        #expect(rig.store.state == .resting(.song, video(m), until: rig.capture.now + VideoState.grace))
        rig.capture.now += VideoState.grace - 1
        rig.store.tick()
        #expect(rig.store.picture === first)
        // As in the app: on Song the picture view leaves, and comes back once Video is chosen.
        rig.store.setOnScreen(false, viewer: viewer)
        rig.store.choose(.video)
        rig.store.setOnScreen(true, viewer: viewer)
        #expect(rig.store.state == .video(.gettingReady(video(m))))
        #expect(rig.store.picture === first)
        rig.store.choose(.song)
        rig.capture.now += VideoState.grace
        rig.store.tick()
        #expect(rig.store.state == .song)
        #expect(rig.store.picture == nil)

        // Off screen: the same.
        rig.store.choose(.video)
        let second = try #require(rig.store.picture)
        #expect(second !== first)
        rig.store.setOnScreen(false, viewer: viewer)
        #expect(rig.store.picture === second)
        rig.capture.now += VideoState.grace
        rig.store.tick()
        #expect(rig.store.state == .video(.off))
        #expect(rig.store.picture == nil)

        // The next track: the picture of the one before goes at once.
        rig.store.setOnScreen(true, viewer: viewer)
        let third = try #require(rig.store.picture)
        rig.player.next()
        await rig.settle()
        #expect(rig.store.state == .video(.gettingReady(video(n))))
        #expect(rig.store.picture !== third && rig.store.picture?.videoId == n)

        // A failure: at once.
        rig.store.picture?.fail(PictureTrack.unavailable)
        #expect(rig.store.state == .video(.failed(video(n), PictureTrack.unavailable)))
        #expect(rig.store.picture == nil)

        // A track without a video: at once.
        rig.store.setOnScreen(false, viewer: viewer)
        rig.store.setOnScreen(true, viewer: viewer)
        #expect(rig.store.picture?.videoId == n)
        rig.player.next()
        await rig.settle()
        #expect(rig.store.state == .video(.off))
        #expect(rig.store.picture == nil)
    }

    @Test func nothingWakesWhileNoPictureIsInHand() async throws {
        let rig = Rig()
        let viewer = ObjectIdentifier(rig)
        let m = "mmmmmmmmmmm"
        // On Song, before anything plays and while it plays: no clock.
        #expect(rig.store.state == .song && !rig.store.isTicking)
        rig.player.play(songs: [Song(videoId: m, title: "M", duration: 200, kind: .video)])
        await rig.settle()
        #expect(!rig.store.isTicking)
        // Video chosen with no picture view on screen: off, and still none.
        rig.store.choose(.video)
        #expect(rig.store.state == .video(.off) && !rig.store.isTicking)
        // A picture wanted follows the listener; a resting one waits out its grace; then the clock stops.
        rig.store.setOnScreen(true, viewer: viewer)
        #expect(rig.store.isTicking)
        rig.store.choose(.song)
        #expect(rig.store.isTicking)
        rig.capture.now += VideoState.grace
        rig.store.tick()
        #expect(rig.store.state == .song && !rig.store.isTicking)
        // A picture that failed waits for the listener: no clock either.
        rig.store.choose(.video)
        #expect(rig.store.isTicking)
        try #require(rig.store.picture).fail(PictureTrack.unavailable)
        #expect(rig.store.state == .video(.failed(video(m), PictureTrack.unavailable)) && !rig.store.isTicking)
    }
}

/// The picture feeder's one queue value and its pure steps.
@MainActor
@Suite struct PictureFeederTests {
    private func sample(_ decodeTime: Int64, sync: Bool = false) -> VideoSample {
        VideoSample(decodeTime: decodeTime, presentationOffset: 0, duration: 100, isSync: sync, data: Data([0, 0, 0, 1, 0x65]))
    }

    @Test func aRunMovesOnByItsPureSteps() {
        var run = PictureFeeder.Run(from: 1000, place: 1.5)
        #expect(run.last == 999 && run.expected == 1000 && run.feedEnd == 1.5 + PictureFeeder.lookAhead)
        #expect(run.queuedUntil == nil && !run.hasCaughtUp)
        // Before the place: decoded only to reach it.
        run = run.queued(sample(1000, sync: true), shownAt: 1.0, frame: 0.1)
        #expect(run.last == 1000 && run.expected == 1100 && run.queuedUntil == 1.0 && !run.hasCaughtUp)
        run = run.queued(sample(1500), shownAt: 1.5, frame: 0.1)
        #expect(run.hasCaughtUp && run.queuedUntil == 1.5)
        // Stored out of display order: the latest moment queued stays.
        run = run.queued(sample(1600), shownAt: 1.45, frame: 0.1)
        #expect(run.queuedUntil == 1.5 && run.expected == 1700)
    }

    @Test func aRunStartsAfreshOnAJumpOrWhenItFallsBehind() {
        var run = PictureFeeder.Run(from: 0, place: 10)
        #expect(!run.mustRestart(clock: 10.05, target: 10))
        #expect(!run.mustRestart(clock: 9.5, target: 10))
        #expect(run.mustRestart(clock: 10.2, target: 10))
        #expect(run.mustRestart(clock: 8.9, target: 10))
        run.hasCaughtUp = true
        run.queuedUntil = 9.7
        #expect(run.mustRestart(clock: 10, target: 10))
        run.queuedUntil = 9.9
        #expect(!run.mustRestart(clock: 10, target: 10))
    }

    @Test func stopLetsGoOfEverything() throws {
        let track = PictureTrack(videoId: "clip")
        track.setTrack(VideoTrackInfo(timescale: 1000, width: 16, height: 16, avcC: MP4.avcC, leadIn: 0, duration: 10))
        track.append((0..<20).map { sample(Int64($0 * 100), sync: $0 % 10 == 0) })
        let feeder = PictureFeeder()
        // Nothing in hand at 5 s: the cover stands in.
        #expect(feeder.tick(track, at: 5, playing: false) == .missing)
        #expect(feeder.queue.track === track && feeder.queue.run == nil)
        _ = feeder.tick(track, at: 0.5, playing: false)
        let run = try #require(feeder.queue.run)
        #expect(run.hideBefore == 0.5 && run.hasCaughtUp)
        feeder.stop()
        #expect(feeder.queue.track == nil && feeder.queue.run == nil)
    }
}
#endif
