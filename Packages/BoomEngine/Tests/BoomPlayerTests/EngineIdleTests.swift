#if os(macOS)
import BoomAudio
import BoomModels
import Foundation
import Testing
@testable import BoomPlayer

/// A paused player lets the Mac's output device go, and playing takes it up again.
@MainActor
@Suite struct EngineIdleTests {
    private let harness = CaptureRig()
    private let engine: LiveEngine
    private let song = Song(videoId: "a", title: "A", duration: 12)

    init() {
        engine = LiveEngine(broker: harness.broker, system: SystemAudio(), rendersOffline: true, coolDown: 0.2)
    }

    private func wait(until condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    /// The song's audio arrives.
    private func fill() throws {
        let fixture = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "BoomAudioTests/Fixtures/sine-opus.webm")
        let buffer = harness.broker.track(for: "a", purpose: .playing).buffer
        for event in try WebMDemuxer().feed(try Data(contentsOf: fixture)) {
            switch event {
            case .track(let info): buffer.setTrack(info)
            case .packets(let packets): buffer.append(packets)
            }
        }
        buffer.seal()
    }

    private var isHeard: Bool { engine.heard.state.withLock { $0.frames } > 0 }

    @Test func aSongPausedWhileItLoadsLetsTheEngineSleepAndPlaysLater() async throws {
        engine.load(song, autoplay: true, startAt: 0)
        #expect(engine.output.isRunning)
        engine.pause()
        #expect(await wait { !engine.output.isRunning })
        try fill()
        try await Task.sleep(for: .milliseconds(100))
        #expect(!engine.output.isRunning && !isHeard, "audio that arrives does not start it")
        engine.seek(to: 3)
        engine.play()
        #expect(engine.output.isRunning)
        #expect(await wait { isHeard && engine.position > 3 })
        engine.stop()
        #expect(await wait { !engine.output.isRunning })
    }

    @Test func theEndOfTheQueueLetsItSleep() async throws {
        try fill()
        engine.load(song, autoplay: true, startAt: 11.5)
        #expect(await wait { isHeard })
        #expect(await wait { !engine.output.isRunning })
        #expect(abs(engine.position - 12) < 0.1)
        engine.load(song, autoplay: true, startAt: 5)
        #expect(engine.output.isRunning)
    }

    @Test func aSongLoadedPausedDoesNotKeepItAwake() async throws {
        try fill()
        engine.load(song, autoplay: false, startAt: 2)
        #expect(await wait { !engine.output.isRunning })
        #expect(!isHeard && engine.position == 2)
    }
}
#endif
