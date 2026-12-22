import BoomAudio
import BoomPlayer
import Foundation

/// What the light shows at one moment: the views draw these numbers as they are.
struct LightFrame: Equatable, Sendable {
    /// 0 off ... 1 on: rises when playback starts, fades when it pauses.
    var presence: Double
    /// How loud the music is at this moment against the song's own loudest passages, scaled by the volume. 0...1:
    /// a full chorus sits near 1, a quiet verse near 0.3, silence at 0.
    var level: Double
    /// Three drums, each jumping to its hit's strength (0...1) at the instant the hit is heard, then decaying: the kick,
    /// the snare or clap, the hi-hat or cymbal.
    var kick: Double
    var snare: Double
    var hat: Double
    /// Which side is louder: -1 left ... 1 right.
    var tilt: Double
    /// A small live spectrum, low to high, each 0...1.
    var bars: [Double]
    /// The song's shape at this moment: `LightFrame.toneCount` (24) bands in equal steps of pitch, 40 Hz first, 14 kHz last,
    /// each 0...1 against the loudest that band gets in this song. Up at once, down within about 0.15 s.
    var tones: [Double]
    /// How strongly a voice sounds at this moment, 0...1, rising and falling with the syllables; 0 while nobody sings.
    var voice: Double

    static let toneCount = SoundHop.toneCount
    static let dark = LightFrame(
        presence: 0, level: 0, kick: 0, snare: 0, hat: 0, tilt: 0, bars: Array(repeating: 0, count: SoundHop.barCount),
        tones: Array(repeating: 0, count: toneCount), voice: 0)
}

/// Every derived number of the light, one picture at a time, from the sound around the moment that picture is seen.
/// Pure: the model feeds it, tests drive it.
struct LightSignal {
    /// A hit that starts to show in this step, and how long ago (in seconds) it was heard.
    struct Shown: Equatable {
        var drum: Drum
        var age: Double
    }

    private(set) var frame = LightFrame.dark
    /// The runs of sound the ear is in or still has to reach, oldest first.
    private var runs: [Run] = []
    private var bars = SpectrumBars()
    /// Each drum's pulse, before the volume.
    private var pulses = [Double](repeating: 0, count: Drum.allCases.count)

    private struct Run {
        let stream: UInt64
        /// The number of the first hop kept.
        var first: Int
        var hops: [SoundHop]
        var finder: HitFinder
        /// What each tenth of a second reaches, oldest first.
        var peaks: [(first: Int, tones: [Float])] = []
        /// The voice's power, hop by hop; it arrives after the hops themselves.
        var voices: [SoundAhead.Voice] = []
        /// The hits found and not shown yet.
        var hits: [Hit] = []

        mutating func append(_ new: [SoundHop]) {
            hops += new
            finder.append(new)
            while true {
                let start = peaks.last.map { $0.first + Self.tenth } ?? first
                guard start + Self.tenth <= first + hops.count else { return }
                peaks.append((start, SoundAhead.Peaks(of: around(start..<start + Self.tenth)).tones))
            }
        }

        private static let tenth = 20

        /// The most each tone gets from half a second before a hop to as far ahead as is known.
        func tonePeaks(around hop: Int) -> [Float] {
            peaks.reduce(into: Array(repeating: 0, count: LightFrame.toneCount)) { most, tenth in
                guard tenth.first >= hop - 100 else { return }
                for tone in most.indices { most[tone] = max(most[tone], tenth.tones[tone]) }
            }
        }

        /// The hops of `range` that are there.
        func around(_ range: Range<Int>) -> ArraySlice<SoundHop> {
            let there = range.clamped(to: first..<first + hops.count)
            return hops[there.lowerBound - first..<there.upperBound - first]
        }

        /// The voice's mean power over the hops of `range` that are known.
        func voice(_ range: Range<Int>) -> Float {
            var sum: Float = 0, count = 0
            for piece in voices {
                let there = range.clamped(to: piece.first..<piece.first + piece.powers.count)
                for hop in there { sum += piece.powers[hop - piece.first] }
                count += there.count
            }
            return count > 0 ? sum / Float(count) : 0
        }
    }

    /// How quickly each drum's pulse decays: its time constant in seconds.
    static func decay(of drum: Drum) -> Double {
        switch drum {
        case .kick: 0.16
        case .snare: 0.12
        case .hat: 0.06
        }
    }

    /// Hops ahead of the ear by which a hit must have been found.
    private static let urgent = 20
    /// Hops behind the ear that are still needed.
    private static let kept = 110

    /// One step. `volume` is what reaches the ears (the player's volume times the Mac's, 0 when muted), `balance` the
    /// equaliser's (-1 left ... 1 right); `isOn` is whether the light should be lit at all. Returns the hits that show for
    /// the first time.
    mutating func step(_ sound: SoundAhead, volume: Float, balance: Float, isOn: Bool, elapsed: Double) -> [Shown] {
        if let run = sound.run { take(run) }
        for voice in sound.voices {
            if let index = runs.lastIndex(where: { $0.stream == voice.stream }) { runs[index].voices.append(voice) }
        }
        let audible = Double(min(max(volume.isFinite ? volume : 0, 0), 1)).squareRoot()
        for drum in Drum.allCases { pulses[drum.rawValue] *= exp(-elapsed / Self.decay(of: drum)) }

        var shown: [Shown] = []
        var level = 0.0, tilt = 0.0, voice = 0.0, spectrum: [Float]?
        var tones = [Double](repeating: 0, count: LightFrame.toneCount)
        if let ear = sound.ear,
           let index = runs.lastIndex(where: { $0.stream == ear.stream && Double($0.first) <= ear.place }) {
            runs.removeFirst(index)
            shown = showHits(upTo: ear.place)
            let here = Int(ear.place), run = runs[0]
            level = Loudness.level(run.around(here - 40..<here + 40), loudest: ear.loudest?.power)
            tilt = Loudness.tilt(run.around(here - 60..<here + 60), balance: balance)
            spectrum = SpectrumBars.powers(run.around(here - 3..<here + 3))
            tones = Tones.values(at: here, in: run.around, peaks: run.tonePeaks(around: here), loudest: ear.loudest?.tones)
            voice = Loudness.voice(run.voice(here - 5..<here + 5), loudest: ear.loudest?.power)
            forget(before: here - Self.kept)
        }

        frame.presence = approach(frame.presence, isOn ? 1 : 0, rise: 0.3, fall: 0.15, elapsed: elapsed)
        // Smooth only as far as a jump or a pause needs.
        frame.level = approach(frame.level, level * audible, rise: 0.03, fall: 0.08, elapsed: elapsed)
        frame.kick = pulses[Drum.kick.rawValue] * audible
        frame.snare = pulses[Drum.snare.rawValue] * audible
        frame.hat = pulses[Drum.hat.rawValue] * audible
        frame.tilt = approach(frame.tilt, tilt, rise: 0.1, fall: 0.1, elapsed: elapsed)
        frame.bars = bars.step(spectrum, elapsed: elapsed).map { $0 * audible }
        for tone in tones.indices {
            frame.tones[tone] = approach(frame.tones[tone], tones[tone] * audible, rise: 0.005, fall: 0.06, elapsed: elapsed)
        }
        frame.voice = approach(frame.voice, voice * audible, rise: 0.015, fall: 0.03, elapsed: elapsed)
        return shown
    }

    /// Adds newly decoded sound: to the last run when it follows on from it, else as a run of its own.
    private mutating func take(_ new: SoundAhead.Run) {
        if runs.last.map({ $0.stream != new.stream || $0.first + $0.hops.count != new.first }) ?? true {
            runs.append(Run(stream: new.stream, first: new.first, hops: [], finder: HitFinder(first: new.first)))
        }
        runs[runs.count - 1].append(new.hops)
    }

    /// Finds the hits in the run the ear is in, and lets those it has reached pulse. One noticed late starts as far
    /// into its decay as it would be.
    private mutating func showHits(upTo place: Double) -> [Shown] {
        runs[0].hits += runs[0].finder.judge(urgent: Int(place) + Self.urgent)
        let due = runs[0].hits.prefix { $0.place <= place }
        runs[0].hits.removeFirst(due.count)
        return due.compactMap { hit in
            let age = (place - hit.place) * SoundHop.duration, drum = hit.drum.rawValue
            // Long past: the light was looking elsewhere.
            guard age < 0.3 else { return nil }
            pulses[drum] = max(pulses[drum], hit.strength * exp(-age / Self.decay(of: hit.drum)))
            return Shown(drum: hit.drum, age: age)
        }
    }

    private mutating func forget(before hop: Int) {
        let old = min(hop - runs[0].first, runs[0].hops.count)
        // Now and then, as it moves everything kept.
        guard old > 200 else { return }
        runs[0].hops.removeFirst(old)
        runs[0].first += old
        runs[0].peaks.removeAll { $0.first < hop }
        runs[0].voices.removeAll { $0.first + $0.powers.count <= hop }
    }
}

enum Loudness {
    /// Anything this quiet (-57 dB) is silence.
    static let silence: Float = 2e-6
    /// The loudest passages of a song nothing is known of yet, and the least a song's are taken to be (-14 and -45 dB).
    static let usual: Float = 0.04, least: Float = 3e-5

    /// How loud some hops sound against the song's loudest passages: 1 as loud as those, 0.3 at 12 dB under them, 0 in
    /// silence. Halves with every 7 dB.
    static func level(_ hops: ArraySlice<SoundHop>, loudest: Float?) -> Double {
        let sides = mean(hops), power = (sides.left + sides.right) / 2
        guard power > silence else { return 0 }
        return min(1, pow(Double(power / max(loudest ?? usual, least)), 0.435))
    }

    /// -1 (all left) ... 1 (all right): 8 dB of difference leans fully. 0 in silence.
    static func tilt(_ hops: ArraySlice<SoundHop>, balance: Float) -> Double {
        let sides = mean(hops)
        let left = sides.left * pow(1 - max(0, balance), 2), right = sides.right * pow(1 + min(0, balance), 2)
        guard max(left, right) > silence else { return 0 }
        return min(max(10 * log10(Double((right + 1e-9) / (left + 1e-9))) / 8, -1), 1)
    }

    /// How strongly a voice of this power sings in a song this loud: 1 where it leads, 0 from 24 dB under the song on, where
    /// the isolation leaves only traces of the other instruments.
    static func voice(_ power: Float, loudest: Float?) -> Double {
        let under = 10 * log10(Double((power + 1e-12) / max(loudest ?? usual, least)))
        return min(max((under + 24) / 16, 0), 1)
    }

    /// Each side's mean power.
    private static func mean(_ hops: ArraySlice<SoundHop>) -> (left: Float, right: Float) {
        var left: Float = 0, right: Float = 0
        for hop in hops {
            left += hop.left
            right += hop.right
        }
        let count = Float(max(hops.count, 1))
        return (left / count, right / count)
    }
}

/// The bars from about 30 Hz to 13 kHz, each measured against its own recent level so the treble moves as much as the
/// bass.
struct SpectrumBars {
    private var averages = [Float?](repeating: nil, count: SoundHop.barCount)
    private var values = [Double](repeating: 0, count: SoundHop.barCount)

    static func powers(_ hops: ArraySlice<SoundHop>) -> [Float] {
        (0..<SoundHop.barCount).map { bar in
            hops.isEmpty ? 0 : hops.reduce(0) { $0 + $1.bars[bar] } / Float(hops.count)
        }
    }

    /// One step, with the bands' powers now; nil when nothing is heard.
    mutating func step(_ powers: [Float]?, elapsed: Double) -> [Double] {
        for bar in values.indices {
            var target = 0.0
            if let power = powers?[bar], power > 1e-8 {
                let level = 10 * log10(power)
                let average = averages[bar] ?? level
                averages[bar] = average + Float(min(1, elapsed / 4)) * (level - average)
                target = min(max(0.5 + Double(level - average) / 16, 0.06), 1)
            }
            values[bar] = approach(values[bar], target, rise: 0.01, fall: 0.08, elapsed: elapsed)
        }
        return values
    }
}

/// The narrow bands, each against the loudest it gets in the song, so that the treble moves as much as the bass.
enum Tones {
    /// Hops by which each band's filter answers late: a low, narrow one needs a few swings of its tone.
    private static let delays: [Int] = (0..<LightFrame.toneCount).map { tone in
        let step = pow(350, 1 / Double(LightFrame.toneCount - 1)), hertz = 40 * pow(step, Double(tone))
        return Int((4 * step.squareRoot() / (step - 1) / (2 * .pi * hertz) / SoundHop.duration).rounded())
    }

    /// `peaks` is what the tones reach around the hop: the song's `loudest`, looked up here and there, may not know of it.
    static func values(
        at hop: Int, in hops: (Range<Int>) -> ArraySlice<SoundHop>, peaks: [Float], loudest: [Float]?
    ) -> [Double] {
        let peaks = zip(peaks, loudest ?? peaks).map { max($0, $1) }
        let most = peaks.max() ?? 0
        return delays.indices.map { tone in
            let here = hops(hop + delays[tone] - 2..<hop + delays[tone] + 2)
            guard !here.isEmpty else { return 0 }
            let power = here.reduce(0) { $0 + $1.tones[tone] } / Float(here.count)
            // A band the song hardly uses stays dark instead of showing its noise.
            return min(1, pow(Double(power / max(peaks[tone], most * 1e-6, 1e-9)), 0.435))
        }
    }
}

/// Moves `value` toward `target` with a time constant of `rise` seconds going up and `fall` going down.
func approach(_ value: Double, _ target: Double, rise: Double, fall: Double, elapsed: Double) -> Double {
    let time = target > value ? rise : fall
    return value + (target - value) * (1 - exp(-elapsed / time))
}
