@_spi(Demo) import FeatureNotch
import Foundation

/// A song for the light, written down rather than heard: eight bars of a quiet verse, eight with a voice, eight of
/// chorus, over and over.
enum DemoSong {
    enum Part: String, CaseIterable {
        case silence, quiet, voice, chorus
    }

    /// The parts as steady moments: what lies between their drums and syllables.
    static func steady(_ part: Part, at time: Double = 0) -> NotchController.Scripted {
        var moment = NotchController.Scripted(time: time)
        // (loudness, voice, how loud the lowest, the middle and the highest tones are)
        let (level, voice, low, middle, high) = switch part {
        case .silence: (0.0, 0.0, 0.0, 0.0, 0.0)
        case .quiet: (0.3, 0.0, 0.35, 0.3, 0.12)
        case .voice: (0.45, 0.8, 0.4, 0.6, 0.25)
        case .chorus: (0.95, 0.75, 0.85, 0.8, 0.7)
        }
        moment.level = level
        moment.voice = voice
        let last = Double(moment.tones.count - 1)
        for index in moment.tones.indices {
            let place = Double(index) / last * 2
            let base = place < 1 ? low + (middle - low) * place : middle + (high - middle) * (place - 1)
            // Two slow waves of chords wander through the tones.
            let wave = sin(Double(index) * 0.7 + time * 1.3) * 0.6 + sin(Double(index) * 0.31 - time * 0.9) * 0.4
            moment.tones[index] = min(max(base * (1 + 0.35 * wave), 0), 1)
        }
        return moment
    }

    static func moment(at time: Double, beat: Double) -> NotchController.Scripted {
        let beats = time / beat, bar = beats.truncatingRemainder(dividingBy: 4)
        let part = [Part.quiet, .voice, .chorus][Int((beats / 32).truncatingRemainder(dividingBy: 3))]
        var moment = steady(part, at: time)
        func drum(_ hits: [Double], fade: Double) -> Double {
            hits.map { exp(-(bar - $0 + 4).truncatingRemainder(dividingBy: 4) * beat / fade) }.max() ?? 0
        }
        let strength = part == .chorus ? 1 : 0.55
        moment.kick = strength * drum([0, 2, 2.75], fade: 0.12)
        moment.snare = strength * drum([1, 3], fade: 0.1)
        moment.hat = strength * 0.8 * drum((0..<8).map { Double($0) / 2 }, fade: 0.05)
        for index in 0..<5 { moment.tones[index] = max(moment.tones[index], moment.kick) }
        // Three syllables a second, with a breath now and then.
        moment.voice *= max(0, 0.55 + 0.45 * sin(time * 19)) * (sin(time * 1.1) > -0.6 ? 1 : 0)
        moment.tilt = 0.3 * sin(time / 3)
        return moment
    }
}
