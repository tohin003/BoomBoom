import CBoomAudio
import Foundation
import Testing

// What the full processor (the iPhone's and the Mac's) does beyond the plain one, fed with made-up signals.

private let rate = 48_000.0
private typealias Stereo = (left: [Float], right: [Float])

private func sound(points: [BoomPoint] = [], _ change: (inout BoomSound) -> Void = { _ in }) -> BoomSound {
    var result = BoomSound()
    result.params.enabled = true
    result.params.limiter = true
    result.params.width = 1
    if !points.isEmpty { result.mode = BoomEqualizerParametric }
    result.point_count = UInt32(points.count)
    withUnsafeMutableBytes(of: &result.points) { raw in
        for (index, point) in points.prefix(16).enumerated() { raw.bindMemory(to: BoomPoint.self)[index] = point }
    }
    change(&result)
    return result
}

private func point(_ id: UInt64, _ kind: BoomPointKind, _ hertz: Double, gain: Double = 0, q: Double = 1, on: Bool = true) -> BoomPoint {
    BoomPoint(id: id, kind: kind, enabled: on, frequency: hertz, gain_db: gain, q: q)
}

private func setBands(_ gains: [Float], in sound: inout BoomSound) {
    withUnsafeMutableBytes(of: &sound.params.band_gain_db) { raw in
        for (index, gain) in gains.enumerated() { raw.bindMemory(to: Float.self)[index] = gain }
    }
}

private final class FullProcessor {
    /// Only used from in here, so that the processor cannot be gone while it is at work.
    private let pointer: OpaquePointer
    var loudness: BoomLoudness { boom_dsp_loudness(pointer) }
    var latency: Int { Int(boom_dsp_latency(pointer)) }

    init(_ sound: BoomSound) {
        pointer = boom_dsp_create_full(rate)!
        set(sound)
    }

    deinit { boom_dsp_destroy(pointer) }

    func set(_ sound: BoomSound) {
        var sound = sound
        boom_dsp_set_sound(pointer, &sound)
    }

    func takeLevels() -> BoomLevels {
        var levels = BoomLevels()
        boom_dsp_take_levels(pointer, &levels)
        return levels
    }

    func process(_ input: [Float], right: [Float]? = nil, block: Int = 480) -> Stereo {
        run(pointer, input, right ?? input, block: block)
    }
}

private func run(_ pointer: OpaquePointer, _ left: [Float], _ right: [Float], block: Int = 480) -> Stereo {
    var left = left, right = right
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

private func tone(_ hertz: Double, amplitude: Double, seconds: Double) -> [Float] {
    (0..<Int(seconds * rate)).map { Float(amplitude * sin(2 * .pi * hertz * Double($0) / rate)) }
}

private func noise(_ count: Int, amplitude: Float = 0.9) -> [Float] {
    var generator = SystemRandomNumberGenerator()
    return (0..<count).map { _ in Float.random(in: -amplitude...amplitude, using: &generator) }
}

/// The level of the component at `hertz` in a stretch of signal, in decibels.
private func level(_ samples: ArraySlice<Float>, at hertz: Double) -> Double {
    var inPhase = 0.0, quadrature = 0.0
    for (index, sample) in samples.enumerated() {
        let angle = 2 * Double.pi * hertz * Double(index) / rate
        inPhase += Double(sample) * sin(angle)
        quadrature += Double(sample) * cos(angle)
    }
    return 20 * log10(2 * (inPhase * inPhase + quadrature * quadrature).squareRoot() / Double(samples.count) + 1e-20)
}

private func curve(_ sound: BoomSound, at frequencies: [Double]) -> [Double] {
    var sound = sound
    var result = [Double](repeating: 0, count: frequencies.count)
    boom_sound_response(&sound, rate, frequencies, UInt32(frequencies.count), &result)
    return result
}

/// The analog filter a point stands for, in decibels at `x` times its frequency.
private func analog(_ point: BoomPoint, at x: Double) -> Double {
    let a = pow(10, point.gain_db / 40), root = a.squareRoot(), q = point.q
    var n = (1.0, 0.0, 1.0), d = (1.0, 1 / q, 1.0)
    switch point.kind {
    case BoomPointBell: n.1 = a / q; d.1 = 1 / (a * q)
    case BoomPointLowShelf: n = (a * a, a * root / q, a); d = (1, root / q, a)
    case BoomPointHighShelf: n = (a, a * root / q, a * a); d = (a, root / q, 1)
    case BoomPointLowCut: n.0 = 0
    case BoomPointHighCut: n.2 = 0
    default: break
    }
    func power(_ p: (Double, Double, Double)) -> Double { pow(p.0 - p.2 * x * x, 2) + pow(p.1 * x, 2) }
    return 10 * log10(power(n) / power(d) + 1e-30)
}

/// How far the loudest sample above 6 kHz stays under the tone (110 Hz) while `change` is called before every block: a
/// click is a burst over the whole spectrum, and the tone itself has nothing up there. In decibels.
private func quietAboveTheTone(blocks: Int, _ change: (FullProcessor, Int) -> Void) -> Double {
    let processor = FullProcessor(sound())
    var states = [(Double, Double)](repeating: (0, 0), count: 4), loudest = 0.0
    let cosine = cos(2 * Double.pi * 6000 / rate)
    let sections = [0.51, 0.6, 0.9, 2.56].map { sin(2 * Double.pi * 6000 / rate) / (2 * $0) }
    for block in 0..<blocks {
        change(processor, block)
        let input = (0..<64).map { Float(0.2 * sin(2 * .pi * 110 * Double(block * 64 + $0) / rate)) }
        for sample in processor.process(input, block: 64).left {
            var x = Double(sample)
            for (index, alpha) in sections.enumerated() {
                let edge = (1 + cosine) / 2 / (1 + alpha)
                let y = edge * x + states[index].0
                states[index].0 = -2 * edge * x + 2 * cosine / (1 + alpha) * y + states[index].1
                states[index].1 = edge * x - (1 - alpha) / (1 + alpha) * y
                x = y
            }
            if block > 40 { loudest = max(loudest, abs(x)) }
        }
    }
    return -20 * log10(loudest / 0.2)
}

@Suite struct FullProcessorTests {
    // MARK: Nothing set

    @Test func withNothingSetEverySampleLeavesAsItCame() {
        let left = noise(24_000), right = noise(24_000)
        let neutral = [point(1, BoomPointBell, 300), point(2, BoomPointNotch, 900, on: false), point(3, BoomPointHighShelf, 9000)]
        let cases = [
            sound(), sound(points: neutral),
            sound(points: [point(1, BoomPointLowCut, 2000)]) { $0.params.enabled = false; $0.params.boost_db = 12 },
        ]
        for setting in cases {
            let processor = FullProcessor(setting)
            let out = processor.process(left, right: right, block: 471)
            #expect(processor.latency == 1008)
            #expect(Array(out.left[1008...]) == Array(left[..<(left.count - 1008)]))
            #expect(Array(out.right[1008...]) == Array(right[..<(right.count - 1008)]))
        }
    }

    @Test func thePlainProcessorKeepsItsDelayAndItsCurve() {
        // Android's tests pin both.
        let plain = boom_dsp_create(rate)!
        defer { boom_dsp_destroy(plain) }
        #expect(boom_dsp_latency(plain) == 247)
        var params = sound { setBands([0, 0, 0, 0, 0, 0, 0, 0, 0, 12], in: &$0) }.params
        var result = [Double](repeating: 0, count: 3)
        boom_dsp_response(&params, rate, [10_000, 12_500, 20_000], 3, &result)
        for (got, wanted) in zip(result, [3.42, 8.15, 9.28]) { #expect(abs(got - wanted) < 0.006) }
    }

    // MARK: Filters

    @Test(arguments: [BoomPointBell, BoomPointLowShelf, BoomPointHighShelf, BoomPointLowCut, BoomPointHighCut].map(\.rawValue))
    func filtersFollowTheAnalogCurveUpToTwentyKilohertz(kind: UInt32) {
        let kind = BoomPointKind(rawValue: kind)
        let isShelf = kind == BoomPointLowShelf || kind == BoomPointHighShelf
        let places = (0...100).map { 20 * pow(1000, Double($0) / 100) }
        var worst = 0.0
        for frequency in [40.0, 1000, 4000, 8000, 12_000, 16_000, 18_000] {
            for q in isShelf ? [0.4, 0.7071, 1.4] : [0.4, 0.7071, 1.4, 4, 10] {
                for gain in kind.rawValue < 3 ? [-18.0, -6, 6, 18] : [0] {
                    let point = point(1, kind, frequency, gain: gain, q: q)
                    for (place, got) in zip(places, curve(sound(points: [point]), at: places)) {
                        let wanted = analog(point, at: place / frequency)
                        if wanted > -40 { worst = max(worst, abs(got - wanted)) }
                    }
                }
            }
        }
        #expect(worst < 1.5)
    }

    @Test func aSineIsLiftedByWhatTheCurveSays() {
        let kinds = [BoomPointBell, BoomPointLowShelf, BoomPointHighShelf, BoomPointLowCut, BoomPointHighCut, BoomPointNotch]
        let all = kinds.enumerated().map { point(UInt64($0 + 1), $1, 60 * pow(3, Double($0)), gain: $0 == 2 ? -9 : 11, q: 0.8) }
        let bands = sound {
            setBands([-3, 6, 4, -12, 12, -1, 0.5, 2.5, 12, 12], in: &$0)
            $0.params.bass_db = 5
            $0.params.treble_db = 7
        }
        for var setting in [sound(points: all), bands] {
            setting.params.limiter = false
            for hertz in [50.0, 400, 3000, 9000, 15_000, 19_000] {
                let input = tone(hertz, amplitude: 0.01, seconds: 1)
                let out = FullProcessor(setting).process(input).left
                let lift = level(out[24_000...], at: hertz) - level(input[24_000...], at: hertz)
                #expect(abs(lift - curve(setting, at: [hertz])[0]) < 0.1)
            }
        }
    }

    @Test func theCurvePassesThroughEverySlider() {
        let shape: [Float] = [5, 4, 3, 1.5, -12, 12, 0.5, 2.5, 3.5, 12]
        let centres = (0..<10).map { boom_dsp_band_frequency($0) }
        for (wanted, got) in zip(shape, curve(sound { setBands(shape, in: &$0) }, at: centres)) {
            #expect(abs(Double(wanted) - got) < 0.01)
        }
    }

    @Test func thePeakOfTheCurveSeesANarrowPoint() {
        var narrow = sound(points: [point(1, BoomPointBell, 1030, gain: 18, q: 12)])
        #expect(abs(boom_sound_peak_response(&narrow, rate) - 18) < 0.01)
    }

    @Test func valuesOutOfRangeNeverReachTheSound() {
        let odd = [
            point(1, BoomPointBell, .nan, gain: 6), point(2, BoomPointBell, 1000, gain: .infinity),
            point(3, BoomPointKind(rawValue: 77), 1000, gain: 6), point(4, BoomPointBell, 1000, gain: 500, q: 0.7),
        ]
        var setting = sound(points: odd) {
            $0.params.limiter = false
            $0.params.preamp_db = .nan
            $0.params.balance = .nan
            $0.params.bass_db = -.infinity
        }
        setting.point_count = 4_000_000
        #expect(abs(curve(setting, at: [1000])[0] - 18) < 0.01)
        let input = tone(1000, amplitude: 0.01, seconds: 1)
        let out = FullProcessor(setting).process(input)
        #expect(abs(level(out.left[24_000...], at: 1000) - level(input[24_000...], at: 1000) - 18) < 0.1)
        #expect(out.left == out.right)
    }

    // MARK: Changes

    @Test func noChangeClicks() {
        // For comparison: the same tone cut off at once is 20 dB under it. Today's sliders are 44 dB under in the worst case.
        let drag = quietAboveTheTone(blocks: 1500) { processor, block in
            // From 20 Hz to 20 kHz and back, a second each way.
            let way = Double(block % 1500) / 750
            let hertz = 20 * pow(1000, way > 1 ? 2 - way : way)
            // Six decibels down, so that the tone stays under full scale and the amplifier has nothing to do.
            processor.set(sound(points: [point(1, BoomPointBell, hertz, gain: 18, q: 6)]) {
                $0.params.limiter = false
                $0.params.preamp_db = -6
            })
        }
        #expect(drag > 96)
        let kinds = quietAboveTheTone(blocks: 2100) { processor, block in
            guard block % 300 == 0 else { return }
            processor.set(sound(points: [point(1, BoomPointKind(rawValue: UInt32(block / 300 % 6)), 150, gain: 9, q: 1.5)]))
        }
        #expect(kinds > 55)
        let several = quietAboveTheTone(blocks: 2100) { processor, block in
            guard block % 200 == 0 else { return }
            let round = block / 200
            let points = (0..<16).filter { (round * 7 + $0 * 5) % 3 != 0 }.map {
                point(UInt64($0 + 1), BoomPointKind(rawValue: UInt32($0 % 6)), 40 * pow(1.5, Double($0)), gain: $0 % 2 == 0 ? -9 : 6)
            }
            processor.set(sound(points: points) {
                setBands((0..<10).map { $0 % 2 == 0 ? 8 : -8 }, in: &$0)
                $0.params.enabled = round % 4 != 3
                $0.mode = round % 3 == 0 ? BoomEqualizerGraphic : BoomEqualizerParametric
            })
        }
        #expect(several > 45)
    }

    @Test func removingAPointLeavesTheOthersAlone() {
        let high = point(9, BoomPointBell, 5000, gain: 12, q: 2)
        let processor = FullProcessor(sound(points: [point(4, BoomPointBell, 60, gain: 6), high]) { $0.params.limiter = false })
        let input = tone(5000, amplitude: 0.05, seconds: 0.5)
        _ = processor.process(input)
        processor.set(sound(points: [high]) { $0.params.limiter = false })
        let out = processor.process(input).left
        for start in stride(from: 0, to: 9600, by: 960) {
            #expect(abs(level(out[start..<(start + 960)], at: 5000) - level(input[0..<960], at: 5000) - 12) < 0.05)
        }
    }

    // MARK: The amplifier

    /// A kick drum twice a second under a steady 1 kHz tone, 12 dB up: how far the kick pulls the tone about, in decibels.
    private func swing(_ process: ([Float]) -> Stereo) -> Double {
        let input = (0..<Int(5 * rate)).map { index in
            let at = (Double(index) / rate).truncatingRemainder(dividingBy: 0.5)
            let kick = 0.8 * exp(-at * 18) * sin(2 * .pi * (50 * at + 30 * (1 - exp(-at * 30)) / 30))
            return Float(kick + 0.1 * sin(2 * .pi * 1000 * Double(index) / rate))
        }
        let out = process(input).left
        let levels = stride(from: 144_000, to: 238_800, by: 1200).map { level(out[$0..<($0 + 1200)], at: 1000) }
        return levels.max()! - levels.min()!
    }

    @Test func aKickNoLongerPullsAVoiceDown() {
        let loud = sound { $0.params.boost_db = 12 }
        let full = FullProcessor(loud)
        #expect(swing { full.process($0) } < 3.5)
        let plain = boom_dsp_create(rate)!
        defer { boom_dsp_destroy(plain) }
        var params = loud.params
        boom_dsp_set_params(plain, &params)
        #expect(swing { run(plain, $0, $0) } > 7)
    }

    @Test func aHeldBassNoteStaysClean() {
        for hertz in [40.0, 50, 100] {
            let input = tone(hertz, amplitude: 0.7, seconds: 2)
            let out = FullProcessor(sound { $0.params.boost_db = 12 }).process(input).left
            let note = level(out[48_000...], at: hertz)
            for harmonic in 2...5 { #expect(level(out[48_000...], at: hertz * Double(harmonic)) - note < -70) }
        }
    }

    @Test func nothingPassesTheCeilingHoweverHardItIsPushed() {
        let count = 48_000
        let hits = (0..<count).map { index -> Float in
            let at = Double(index % 9600) / rate, time = Double(index) / rate
            return Float(exp(-at * 20) * sin(2 * .pi * 55 * time) + 0.4 * exp(-at * 60) * sin(2 * .pi * 7000 * time)
                + 0.3 * sin(2 * .pi * 440 * time))
        }
        let processor = FullProcessor(sound { $0.params.boost_db = 12; $0.params.preamp_db = 10 })
        let out = processor.process(hits, right: hits.map { -$0 })
        #expect((out.left.map(abs).max() ?? 9) <= 0.96606 && (out.right.map(abs).max() ?? 9) <= 0.96606)
        // Between the samples as well: the wave rebuilt eight times finer.
        var peak = 0.0
        for index in 9_500..<12_000 {
            for step in 0..<8 {
                var sum = 0.0
                for tap in -23...24 {
                    let distance = Double(tap) - Double(step) / 8
                    let sinc = abs(distance) < 1e-9 ? 1 : sin(.pi * distance) / (.pi * distance)
                    sum += Double(out.left[index + tap]) * sinc * (0.5 + 0.5 * cos(.pi * distance / 24.5))
                }
                peak = max(peak, abs(sum))
            }
        }
        #expect(20 * log10(peak) < -0.25)
        #expect(processor.takeLevels().gain_reduction_db > 12)
    }

    @Test func aBoostThatFitsIsPlainGain() {
        let input = tone(80, amplitude: 0.1, seconds: 0.5)
        let processor = FullProcessor(sound { $0.params.boost_db = 12; $0.params.limiter = false })
        let out = processor.process(input).left
        let gain = Float(pow(10, 12.0 / 20))
        #expect(zip(out[1008...], input).allSatisfy { abs($0 - $1 * gain) < 1e-5 })
    }

    @Test func aSampleThatIsNoNumberDoesNotStay() {
        let setting = sound(points: [point(1, BoomPointLowShelf, 100, gain: 6), point(2, BoomPointLowCut, 30)]) {
            $0.params.boost_db = 9
            $0.params.deep_bass = 1
            $0.params.air = 1
            $0.params.crossfeed = 1
            $0.params.spatial = 1
        }
        let clean = tone(200, amplitude: 0.5, seconds: 3)
        var dirty = clean
        for (index, value) in [Float.nan, .infinity, -.infinity, 3e38].enumerated() { dirty[1000 + index * 300] = value }
        let out = FullProcessor(setting).process(dirty).left
        #expect(out.allSatisfy { $0.isFinite && abs($0) <= 0.96606 })
        let wanted = FullProcessor(setting).process(clean).left
        #expect(abs(level(out[120_000...], at: 200) - level(wanted[120_000...], at: 200)) < 0.1)
    }

    // MARK: Loudness

    @Test func loudnessIsMeasuredAsBroadcastersDo() {
        // EBU Tech 3341: a 1 kHz tone at -23 dBFS on both sides is -23 LUFS.
        let input = tone(1000, amplitude: pow(10, -23.0 / 20), seconds: 3.2)
        let processor = FullProcessor(sound { $0.params.boost_db = 6 })
        _ = processor.process(Array(input[..<96_000]))
        #expect(!processor.loudness.valid)
        _ = processor.process(Array(input[96_000...]))
        let reading = processor.loudness
        #expect(reading.valid)
        #expect(abs(reading.before + 23) < 0.1)
        #expect(abs(reading.after + 17) < 0.1)
        processor.set(sound { $0.params.enabled = false })
        _ = processor.process(input)
        #expect(!processor.loudness.valid)
    }

    @Test func theReadingTellsWhatTheAmplifierReallyGives() {
        // A tone 1 dB under full scale has next to no room: of the 12 dB asked for it gets what is left under the ceiling, which
        // is 0.44 dB under full scale: 1 + 3 - 0.44.
        let input = tone(1000, amplitude: pow(10, -1.0 / 20), seconds: 3.2)
        let processor = FullProcessor(sound { $0.params.boost_db = 12; $0.params.preamp_db = -3 })
        _ = processor.process(input)
        let reading = processor.loudness
        #expect(reading.valid && abs(reading.before + 4) < 0.1)
        #expect(abs(reading.after - reading.before - 3.56) < 0.05)
    }
}
