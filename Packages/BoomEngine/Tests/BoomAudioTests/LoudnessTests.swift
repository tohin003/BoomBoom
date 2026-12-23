import CBoomAudio
import Foundation
import Testing

// How loud the full processor gets, and what it does to the sound on the way, on a made-up song.

private let rate = 48_000.0
private typealias Stereo = (left: [Float], right: [Float])

private func setting(boost: Float = 0, limiter: Bool = true, full: Bool = false, enabled: Bool = true) -> BoomSound {
    var result = BoomSound()
    result.params.enabled = enabled
    result.params.limiter = limiter
    result.params.width = 1
    result.params.boost_db = boost
    result.full = full
    return result
}

private final class Processor {
    private let pointer = boom_dsp_create_full(rate)!
    var loudness: BoomLoudness { boom_dsp_loudness(pointer) }
    var latency: Int { Int(boom_dsp_latency(pointer)) }

    init(_ sound: BoomSound) { set(sound) }
    deinit { boom_dsp_destroy(pointer) }

    func set(_ sound: BoomSound) {
        var sound = sound
        boom_dsp_set_sound(pointer, &sound)
    }

    func process(_ input: Stereo, block: Int = 480) -> Stereo {
        var (left, right) = input
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                for start in stride(from: 0, to: l.count, by: block) {
                    let count = min(block, l.count - start)
                    _ = boom_dsp_process(pointer, l.baseAddress! + start, r.baseAddress! + start, UInt32(count), false)
                }
            }
        }
        return (left, right)
    }
}

/// Noise that is the same every time.
private struct Noise {
    var state: UInt64 = 88_172_645_463_325_252
    mutating func next() -> Double {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return Double(state >> 11) / Double(1 << 52) - 1
    }
}

/// A kick, a bass, cymbals to the sides and, in the middle, a voice of 200 Hz with syllables: about -19 LUFS at a gain of 1.
private func song(seconds: Double, gain: Double = 1, low: Double = 1) -> Stereo {
    var noise = Noise(), past = (0.0, 0.0), left: [Float] = [], right: [Float] = []
    for index in 0..<Int(seconds * rate) {
        let time = Double(index) / rate, beat = time.truncatingRemainder(dividingBy: 0.5)
        let kick = low * 0.25 * exp(-beat * 18) * sin(2 * .pi * (50 * beat + 1 - exp(-beat * 30)))
        let bass = low * 0.08 * sin(2 * .pi * 82 * time)
        var voice = 0.0
        for harmonic in 1...14 { voice += sin(2 * .pi * 200 * Double(harmonic) * time + Double(harmonic * harmonic)) / Double(harmonic + 1) }
        voice *= 0.14 * (0.65 + 0.35 * sin(2 * .pi * 3 * time))
        let fresh = noise.next(), hiss = fresh - past.1
        past = (fresh, past.0)
        let cymbal = 0.06 * exp(-(time + 0.25).truncatingRemainder(dividingBy: 0.25) * 30) * hiss
        left.append(Float(gain * (kick + bass + voice + cymbal)))
        right.append(Float(gain * (kick + bass + voice - 0.6 * cymbal)))
    }
    return (left, right)
}

private func tone(_ hertz: Double, amplitude: Double, seconds: Double) -> [Float] {
    (0..<Int(seconds * rate)).map { Float(amplitude * sin(2 * .pi * hertz * Double($0) / rate)) }
}

/// The level of the component at `hertz`, in decibels.
private func level(_ samples: ArraySlice<Float>, at hertz: Double) -> Double {
    var inPhase = 0.0, quadrature = 0.0
    for (index, sample) in samples.enumerated() {
        let angle = 2 * Double.pi * hertz * Double(index) / rate
        inPhase += Double(sample) * sin(angle)
        quadrature += Double(sample) * cos(angle)
    }
    return 20 * log10(2 * (inPhase * inPhase + quadrature * quadrature).squareRoot() / Double(samples.count) + 1e-20)
}

/// The height of the wave, between the samples too, in decibels.
private func truePeak(_ samples: [Float]) -> Double {
    let weights = (0..<8).map { step in
        (-23...24).map { tap -> Double in
            let distance = Double(tap) - Double(step) / 8
            return (abs(distance) < 1e-9 ? 1 : sin(.pi * distance) / (.pi * distance)) * (0.5 + 0.5 * cos(.pi * distance / 24.5))
        }
    }
    var peak = 0.0
    for index in 23..<(samples.count - 24) where abs(samples[index]) > 0.8 {
        for row in weights {
            var sum = 0.0
            for tap in 0..<48 { sum += Double(samples[index - 23 + tap]) * row[tap] }
            peak = max(peak, abs(sum))
        }
    }
    return 20 * log10(peak + 1e-9)
}

private func highest(_ sound: Stereo) -> Float { max(sound.left.map(abs).max() ?? 9, sound.right.map(abs).max() ?? 9) }

@Suite struct LoudnessTests {
    @Test func everyStepOfTheBoostIsHeardWhileThereIsRoom() {
        // The second song is as loud as it can be clean by the middle of the boost. More of it could only be had by tearing
        // the voice (TornVoiceTests), so there the last steps are small; but none makes the sound quieter.
        for (gain, full, least) in [(1.4, false, [Float(0.5), 0.5, 0.5, 0.5]), (2.6, false, [0.5, 0.5, 0.5, 0.2]), (2.6, true, [0.5, 0.5, 0.2, 0.1])] {
            let input = song(seconds: 4, gain: gain)
            let steps = [Float(0), 3, 6, 9, 12].map { boost in
                let processor = Processor(setting(boost: boost, full: full))
                _ = processor.process(input)
                return processor.loudness.after
            }
            for (step, needed) in least.enumerated() { #expect(steps[step + 1] - steps[step] > needed) }
        }
    }

    @Test(arguments: [true, false]) func nothingPassesFullScaleWithTheLimiterOnOrOff(limiter: Bool) {
        var noise = Noise()
        // With next to nothing at the very top, as in a record: over 20 kHz the limiter does not see every peak between samples.
        let white = (0..<48_002).map { _ in Float(noise.next()) }
        let hiss = (0..<48_000).map { (white[$0] + 2 * white[$0 + 1] + white[$0 + 2]) / 2 }
        for input in [song(seconds: 1.5, gain: 4), (hiss, hiss.map { -$0 })] {
            var hot = setting(boost: 12, limiter: limiter, full: true)
            hot.params.preamp_db = 8
            let out = Processor(hot).process(input, block: 471)
            #expect(highest(out) <= 0.96606)
            #expect(truePeak(out.left) < 0)
        }
    }

    @Test(arguments: [true, false]) func aHeldNoteIsNeverRounded(limiter: Bool) {
        for hertz in [50.0, 100, 440, 1200] {
            let input = tone(hertz, amplitude: 0.7, seconds: 1.5)
            let out = Processor(setting(boost: 12, limiter: limiter, full: true)).process((input, input)).left
            for harmonic in [2.0, 3, 5] {
                #expect(level(out[48_000...], at: hertz * harmonic) - level(out[48_000...], at: hertz) < -60)
            }
        }
    }

    @Test func theFullSoundWorksWithEverythingElseOff() {
        for (gain, least) in [(1.4, Float(2.5)), (2.6, 1.5)] {
            let input = song(seconds: 4, gain: gain)
            let plain = Processor(setting())
            _ = plain.process(input)
            let full = Processor(setting(full: true, enabled: false))
            let out = full.process(input)
            #expect(full.loudness.valid)
            #expect(abs(full.loudness.before - plain.loudness.before) < 0.01)
            #expect(full.loudness.after - full.loudness.before > least)
            #expect(truePeak(out.left) < -0.3)
        }
    }

    @Test func theFullSoundLiftsTheVoiceInTheMiddle() {
        // The same tone in the middle and, as its own opposite, at the sides.
        for hertz in [500.0, 1000, 2500] {
            let input = tone(hertz, amplitude: 0.05, seconds: 1), opposite = input.map { -$0 }
            let middle = Processor(setting(full: true, enabled: false)).process((input, input)).left
            let sides = Processor(setting(full: true, enabled: false)).process((input, opposite)).left
            let lift = level(middle[24_000...], at: hertz) - level(sides[24_000...], at: hertz)
            #expect(lift > 1.8 && lift < 3.5)
        }
    }

    /// The power below `hertz` of the last two seconds, in decibels.
    private func bass(_ samples: [Float], below hertz: Double) -> Double {
        let share = 1 - exp(-2 * .pi * hertz / rate)
        var low = (0.0, 0.0), power = 0.0
        for sample in samples.suffix(96_000) {
            low.0 += (Double(sample) - low.0) * share
            low.1 += (low.0 - low.1) * share
            power += low.1 * low.1
        }
        return 10 * log10(power / 96_000)
    }

    @Test func theFullSoundTakesNoBassOutOfALoudSong() {
        let input = song(seconds: 4, gain: 2.6, low: 1.5)
        let change = bass(Processor(setting(full: true, enabled: false)).process(input).left, below: 120) - bass(input.left, below: 120)
        #expect(change > -1)
    }

    @Test(arguments: [true, false]) func aSliderIsHeardAtTheLimit(limiter: Bool) {
        // The bass against the words, with the lowest two sliders 6 dB up and without.
        let input = song(seconds: 4, gain: 2.6, low: 1.5)
        func balance(_ slider: Float) -> Double {
            var sound = setting(boost: 3, limiter: limiter, full: true)
            sound.params.band_gain_db.0 = slider
            sound.params.band_gain_db.1 = slider
            let out = Processor(sound).process(input).left
            return bass(out, below: 60) - level(out.suffix(96_000), at: 1000)
        }
        let heard = balance(6) - balance(0)
        #expect(heard > 1.5)
    }

    @Test func theFullSoundLiftsNoHiss() {
        var noise = Noise()
        let quiet = (0..<48_000).map { _ in Float(0.003 * noise.next()) }
        let processor = Processor(setting(full: true, enabled: false))
        let out = processor.process((quiet, quiet)).left
        #expect(Array(out[processor.latency...]) == Array(quiet[..<(quiet.count - processor.latency)]))
    }

    @Test func aSuddenStartStaysUnderFullScaleAndSilenceStaysSilent() {
        let silence = [Float](repeating: 0, count: 24_000), loud = song(seconds: 1, gain: 3)
        for limiter in [true, false] {
            let out = Processor(setting(boost: 12, limiter: limiter, full: true)).process((silence + loud.left + silence, silence + loud.right + silence))
            #expect(highest(out) <= 0.96606)
            #expect(out.left[..<24_480].allSatisfy { $0 == 0 })
            #expect(out.left.suffix(12_000).allSatisfy { $0 == 0 })
        }
    }

    @Test func switchingGlidesAndLeavesNothingBehind() {
        // A click is a burst over the whole spectrum; the tone itself has nothing above 6 kHz.
        let input = tone(110, amplitude: 0.2, seconds: 6), block = 12_000
        let processor = Processor(setting(enabled: false))
        let states = [
            setting(enabled: false), setting(full: true, enabled: false), setting(boost: 9, full: true),
            setting(boost: 9, limiter: false, full: true), setting(boost: 9, limiter: false), setting(boost: 9), setting(enabled: false),
        ]
        var out: [Float] = []
        for (index, start) in stride(from: 0, to: input.count, by: block).enumerated() {
            processor.set(states[min(index, states.count - 1)])
            let part = Array(input[start..<(start + block)])
            out += processor.process((part, part), block: 64).left
        }
        // The fourth difference: 110 Hz all but vanishes in it, a jump does not. (The tone's own start is left out.)
        var worst = 0.0
        for index in (processor.latency + 52)..<out.count {
            let bend = Double(out[index]) - 4 * Double(out[index - 1]) + 6 * Double(out[index - 2]) - 4 * Double(out[index - 3]) + Double(out[index - 4])
            worst = max(worst, abs(bend))
        }
        // Where a glide begins the tone bends a little; how much depends on where in its wave that is. A jump is ten times that.
        #expect(worst < 0.2 * 0.003)
        // And once all is off again, every sample passes as it came.
        let latency = processor.latency
        #expect(Array(out[(out.count - 48_000)...]) == Array(input[(input.count - 48_000 - latency)..<(input.count - latency)]))
    }

    @Test func aSampleThatIsNoNumberDoesNotStay() {
        var dirty = song(seconds: 2)
        for (index, value) in [Float.nan, .infinity, -.infinity, 3e38].enumerated() { dirty.left[1000 + index * 300] = value }
        for limiter in [true, false] {
            let out = Processor(setting(boost: 9, limiter: limiter, full: true)).process(dirty)
            #expect(out.left.allSatisfy { $0.isFinite && abs($0) <= 0.96606 })
            #expect(level(out.left[60_000...], at: 1000) > -40)
        }
    }
}
