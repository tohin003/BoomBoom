import Testing
@testable import BoomPlayer

/// A test run's silence (`-BoomSilent 1` turns the output down to nothing) is apart from the listener's volume.
@MainActor
@Suite struct SilentRunTests {
    @Test func noVolumeChangeUndoesASilentRun() {
        let rig = CaptureRig()
        let engine = LiveEngine(broker: rig.broker, system: SystemAudio(), rendersOffline: true)
        engine.setVolume(0.5)
        #expect(engine.outputVolume == 0.5)
        engine.setOutputVolume(0)
        for volume: Float in [1, 0.3, 0, 1] {
            engine.setVolume(volume)
            #expect(engine.outputVolume == 0)
        }
        // Back to an ordinary run: the listener's volume holds again.
        engine.setOutputVolume(1)
        #expect(engine.outputVolume == 1)
    }
}
