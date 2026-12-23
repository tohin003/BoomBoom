import CBoomAudio
import CTornVoice
import Testing

/// The owner heard the voice "torn" with the curve, the amplifier and Full Sound up. Android's tests hold the same (torn_voice.rs).
@Suite struct TornVoiceTests {
    private static let song: (left: [Float], right: [Float]) = {
        var left = [Float](repeating: 0, count: 12 * 48_000), right = left
        torn_voice_song(&left, &right, UInt32(left.count))
        return (left, right)
    }()

    private func measure(_ sound: BoomSound) -> TornVoice {
        var sound = sound
        return torn_voice(&sound, Self.song.left, Self.song.right, UInt32(Self.song.left.count))
    }

    @Test(arguments: [true, false]) func aBoostedVoiceIsNotTorn(limiter: Bool) {
        let result = measure(torn_voice_owners_sound(limiter))
        #expect(result.worst < TORN_VOICE_LIMIT, "at \(result.worstAt) s")
        #expect(result.pull < 1.5)
        #expect(result.peak < -0.3)
        // Not by turning it all down.
        #expect(result.loudness > TORN_VOICE_LOUDNESS)
    }

    @Test(arguments: [true, false]) func norWithEverySliderUp(limiter: Bool) {
        let result = measure(torn_voice_largest_sound(limiter))
        #expect(result.worst < TORN_VOICE_LIMIT, "at \(result.worstAt) s")
        #expect(result.pull < 1.5)
        #expect(result.peak < -0.3)
        #expect(result.loudness > TORN_VOICE_LARGEST_LOUDNESS)
    }
}
