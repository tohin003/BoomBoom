import BoomPlayer
import Foundation

/// A silent stand-in for the audio engine's meters: a dance track at `bpm` (kick on every beat, snare on two and
/// four, off-beat hats, a bass line and a pad) that wanders between the speakers. It produces levels and an 85 ms
/// spectrum the way the engine does, and nothing at all while the player is not playing.
@MainActor
final class DemoSound: SoundProcessing {
    private let beat: Double
    private let isPlaying: @MainActor () -> Bool
    private let start = Date()

    init(bpm: Double, isPlaying: @escaping @MainActor () -> Bool) {
        beat = 60 / bpm
        self.isPlaying = isPlaying
    }

    func apply(_ settings: SoundSettings) {}
    var isHeadTrackingAvailable: Bool { false }

    private struct Part {
        var hertz: Double
        /// Spread in octaves.
        var width: Double
    }

    private static let kick = Part(hertz: 55, width: 0.6)
    private static let bass = Part(hertz: 110, width: 0.45)
    private static let snare = Part(hertz: 900, width: 1.3)
    private static let hat = Part(hertz: 9000, width: 0.6)
    private static let pad = Part(hertz: 600, width: 1.5)

    /// Each part's power at a moment.
    private func powers(at time: Double) -> [(Part, Double)] {
        guard time >= 0 else { return [] }
        let phase = time.truncatingRemainder(dividingBy: beat)
        let count = Int(time / beat)
        let half = time.truncatingRemainder(dividingBy: beat / 2)
        let kick = exp(-phase / 0.07)
        let snare = count % 2 == 1 ? exp(-phase / 0.09) : 0
        let hat = Int(time / (beat / 2)) % 2 == 1 ? exp(-half / 0.03) : 0
        let bass = 0.5 + 0.2 * sin(2 * .pi * time / (4 * beat))
        let pad = 0.25 + 0.1 * sin(2 * .pi * time / 7)
        return [
            (Self.kick, kick * kick), (Self.bass, 0.12 * bass * bass), (Self.snare, 0.25 * snare * snare),
            (Self.hat, 0.09 * hat * hat), (Self.pad, 0.03 * pad * pad),
        ]
    }

    /// -1 left ... 1 right, drifting over eleven seconds.
    private func pan(at time: Double) -> Double { 0.7 * sin(2 * .pi * time / Self.panPeriod) }
    private static let panPeriod = 11.0

    /// Seconds until the sound leans furthest to the right (or left).
    func secondsUntilLean(right: Bool) -> Double {
        let now = Date().timeIntervalSince(start)
        let peak = Self.panPeriod * (right ? 0.25 : 0.75)
        let wait = (peak - now).truncatingRemainder(dividingBy: Self.panPeriod)
        return wait < 0 ? wait + Self.panPeriod : wait
    }

    func takeLevels() -> SoundLevels {
        var levels = SoundLevels()
        guard isPlaying() else { return levels }
        let now = Date().timeIntervalSince(start)
        // The last 33 ms, as the engine gathers between readings.
        let moments = stride(from: now - 0.033, through: now, by: 0.004).map { moment in
            sqrt(powers(at: moment).reduce(0) { $0 + $1.1 }) * 0.45
        }
        let rms = sqrt(moments.reduce(0) { $0 + $1 * $1 } / Double(max(moments.count, 1)))
        let peak = moments.max() ?? 0
        let lean = pan(at: now)
        let left = 1 - 0.5 * max(0, lean), right = 1 - 0.5 * max(0, -lean)
        levels.rmsLeft = Float(min(rms * left, 1))
        levels.rmsRight = Float(min(rms * right, 1))
        levels.peakLeft = Float(min(peak * 1.4 * left, 1))
        levels.peakRight = Float(min(peak * 1.4 * right, 1))
        return levels
    }

    func spectrum(bands: Int) -> [Float] {
        guard isPlaying() else { return Array(repeating: -90, count: bands) }
        let now = Date().timeIntervalSince(start)
        let window = stride(from: now - 0.085, through: now, by: 0.0085).map(powers(at:))
        return (0..<bands).map { band in
            let hertz = 20 * pow(1000, (Double(band) + 0.5) / Double(bands))
            var power = 0.0
            for parts in window {
                for (part, level) in parts {
                    let octaves = log2(hertz / part.hertz) / part.width
                    power += level * exp(-0.5 * octaves * octaves)
                }
            }
            power = power / Double(max(window.count, 1)) + 3e-5
            return Float(max(10 * log10(power) - 6, -90))
        }
    }
}
