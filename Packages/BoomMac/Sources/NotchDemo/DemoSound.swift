import BoomPlayer
import Foundation
import QuartzCore

/// A silent stand-in for the audio engine: a dance track at `bpm` (kick on every beat, snare on two and four, off-beat
/// hats, a bass line and a pad) that wanders between the speakers. The sound is really made, a little ahead of time as
/// the engine's is, and measured as the engine measures it; it is only never played. Nothing at all while the player is not
/// playing.
@MainActor
final class DemoSound: SoundProcessing {
    private let beat: Double
    private let isPlaying: @MainActor () -> Bool
    private let start = CACurrentMediaTime()
    private let bands = SoundBands()
    /// The next hop to make. The hops are counted from `start` on, played or not.
    private var next: Int?
    private var stream: UInt64 = 0

    init(bpm: Double, isPlaying: @escaping @MainActor () -> Bool) {
        beat = 60 / bpm
        self.isPlaying = isPlaying
    }

    func apply(_ settings: SoundSettings) {}
    var isHeadTrackingAvailable: Bool { false }
    func takeLevels() -> SoundLevels { SoundLevels() }
    func spectrum(bands: Int) -> [Float] { Array(repeating: -90, count: bands) }

    func listenAhead(at time: TimeInterval) -> SoundAhead {
        guard isPlaying() else {
            next = nil
            return SoundAhead()
        }
        let place = (time - start) / SoundHop.duration
        let ahead = Int(place) + 300
        var first = next ?? Int.min
        if first < Int(place) {
            // The start, or after a pause: a new run from here.
            first = Int(place)
            stream += 1
            bands.reset()
        }
        next = max(ahead, first)
        let hops = first..<max(ahead, first)
        return SoundAhead(
            run: SoundAhead.Run(stream: stream, first: first, hops: measure(hops)),
            voices: [SoundAhead.Voice(stream: stream, first: first, powers: hops.map(voice))],
            ear: SoundAhead.Ear(stream: stream, place: place, loudest: Self.peaks))
    }

    /// About what the track below reaches.
    private static let peaks = SoundAhead.Peaks(
        power: 0.02, tones: (0..<SoundHop.toneCount).map { 0.02 * pow(0.72, Float($0)) })

    /// Somebody sings two bars out of four, a syllable to each half beat. Only the voice's measure: it is not in the sound.
    private func voice(_ hop: Int) -> Float {
        let beats = Double(hop) * SoundHop.duration / beat
        guard beats.truncatingRemainder(dividingBy: 16) < 8 else { return 0 }
        return 0.008 * Float(pow(sin(.pi * (beats * 2).truncatingRemainder(dividingBy: 1)), 2))
    }

    private func measure(_ hops: Range<Int>) -> [SoundHop] {
        var left: [Float] = [], right: [Float] = []
        for frame in hops.lowerBound * SoundHop.frames..<hops.upperBound * SoundHop.frames {
            let time = Double(frame) / 48_000
            let sample = sample(at: time), lean = pan(at: time)
            left.append(Float(sample * (1 - 0.5 * max(0, lean))))
            right.append(Float(sample * (1 - 0.5 * max(0, -lean))))
        }
        return left.withUnsafeBufferPointer { left in
            right.withUnsafeBufferPointer { right in bands.measure(left: left, right: right) }
        }
    }

    private func sample(at time: Double) -> Double {
        let phase = time.truncatingRemainder(dividingBy: beat), count = Int(time / beat)
        let half = phase.truncatingRemainder(dividingBy: beat / 2)
        let noise = Double.random(in: -1...1)
        // The kick's tone falls from 160 to 50 Hz.
        var sum = 0.5 * exp(-phase / 0.09) * sin(2 * .pi * (50 * phase + 2.75 * (1 - exp(-phase / 0.025))))
        if count % 2 == 1 { sum += exp(-phase / 0.07) * (0.15 * sin(2 * .pi * 195 * phase) + 0.15 * noise) }
        if phase >= beat / 2 { sum += 0.08 * exp(-half / 0.025) * noise }
        sum += 0.12 * sin(2 * .pi * 55 * time)
        for hertz in [220.0, 277, 330] { sum += 0.02 * (1 + 0.4 * sin(2 * .pi * time / 7)) * sin(2 * .pi * hertz * time) }
        return sum
    }

    /// -1 left ... 1 right, drifting over eleven seconds.
    private func pan(at time: Double) -> Double { 0.7 * sin(2 * .pi * time / Self.panPeriod) }
    private static let panPeriod = 11.0

    /// Seconds until the sound leans furthest to the right (or left).
    func secondsUntilLean(right: Bool) -> Double {
        let now = CACurrentMediaTime() - start
        let peak = Self.panPeriod * (right ? 0.25 : 0.75)
        let wait = (peak - now).truncatingRemainder(dividingBy: Self.panPeriod)
        return wait < 0 ? wait + Self.panPeriod : wait
    }
}
