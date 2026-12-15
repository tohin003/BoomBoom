import Foundation

/// One reading of the output meter, in decibels: the parts of `LevelMeter` the light uses.
struct MeterReading: Equatable, Sendable {
    var rmsLeft: Float
    var rmsRight: Float
    /// `LevelMeter.spectrumBands` bands from 20 Hz to 20 kHz, -90...0 dB.
    var spectrum: [Float]
}

/// What the light shows at one moment, already smoothed: the views draw these numbers as they are.
struct LightFrame: Equatable, Sendable {
    /// 0 off ... 1 on: rises when playback starts, fades when it pauses.
    var presence: Double
    /// How loud the music is now, levelled against its own recent loudness and scaled by the volume. 0...1.
    var energy: Double
    /// Jumps on each bass onset and decays before the next. 0...1.
    var beat: Double
    /// Which side is louder: -1 left ... 1 right.
    var tilt: Double
    /// A small live spectrum, low to high, each 0...1.
    var bars: [Double]

    static let barCount = SpectrumBars.groups.count
    static let dark = LightFrame(presence: 0, energy: 0, beat: 0, tilt: 0, bars: Array(repeating: 0, count: barCount))
}

/// Every derived number of the light, one meter reading at a time. Pure: the model feeds it, tests drive it.
struct LightSignal {
    private(set) var frame = LightFrame.dark
    private var beats = BeatDetector()
    private var reference = LoudnessReference()
    private var spectrum = SpectrumBars()

    /// Starts listening for beats afresh (after a pause). The loudness reference is kept: the music is the same.
    mutating func restart() {
        beats = BeatDetector()
    }

    /// One step. `volume` is what reaches the ears (the player's volume times the Mac's, 0 when muted); `isOn` is
    /// whether the light should be lit at all. Returns true when this reading starts a beat.
    mutating func step(_ reading: MeterReading, volume: Float, isOn: Bool, elapsed: Double) -> Bool {
        let audible = Double(min(max(volume.isFinite ? volume : 0, 0), 1)).squareRoot()
        let rms = Loudness.combined(reading.rmsLeft, reading.rmsRight)
        reference.step(rms: rms, elapsed: elapsed)
        let onset = beats.step(spectrum: reading.spectrum, elapsed: elapsed)

        frame.presence = approach(frame.presence, isOn ? 1 : 0, rise: 0.3, fall: 0.4, elapsed: elapsed)
        let energy = Energy.value(rms: rms, reference: reference.decibels, volume: volume)
        frame.energy = approach(frame.energy, energy, rise: 0.05, fall: 0.25, elapsed: elapsed)
        frame.beat = beats.pulse * audible
        frame.tilt = approach(frame.tilt, Loudness.tilt(left: reading.rmsLeft, right: reading.rmsRight), rise: 0.3, fall: 0.3, elapsed: elapsed)
        frame.bars = spectrum.step(reading.spectrum, elapsed: elapsed).map { $0 * audible }
        return onset
    }
}

/// Finds kick drums: a sudden rise of the low bands, well above how much they usually rise, at most one per
/// refractory time. A steady tone or silence never rises, so it never pulses.
struct BeatDetector {
    /// About 30 to 150 Hz: the kick's body. The meter's bands are spaced evenly in log frequency from 20 Hz to 20 kHz.
    static let bassBands = 2..<14
    /// At most one beat in this long: about 230 a minute.
    static let refractory = 0.26
    /// The least rise in decibels, between two readings, that can count as a beat.
    static let minimumRise: Float = 4.5
    /// How many deviations above the usual rise a beat must be.
    static let sensitivity: Float = 1.5
    /// Below this the bass is silence.
    static let floor: Float = -66
    /// Readings to learn the usual rise from before the first beat.
    static let warmUp = 0.5
    /// How quickly the pulse decays: its time constant in seconds.
    static let decay = 0.16
    /// Over how long the usual rise is averaged, in seconds.
    static let memory = 1.5
    /// A drop after a quiet passage rises far more than any kick; it counts as this much, so the beats right after
    /// it are not missed.
    static let largestLearnedRise: Float = 24

    /// 1 on a beat, decaying toward 0 until the next.
    private(set) var pulse = 0.0
    /// The bass of the last two readings, newest last. The engine analyses about 85 ms of sound for each spectrum,
    /// so a kick's rise is spread over two readings 33 ms apart.
    private var recent: [Float] = []
    private var meanRise: Float = 0
    private var meanSquareRise: Float = 0
    private var time = 0.0
    private var lastBeat = -Double.infinity

    /// Feeds one spectrum (decibels per band), `elapsed` seconds after the last. True when it starts a beat.
    mutating func step(spectrum: [Float], elapsed: Double) -> Bool {
        time += elapsed
        pulse *= exp(-elapsed / Self.decay)
        guard spectrum.count >= Self.bassBands.upperBound else {
            recent = []
            return false
        }
        let bass = Loudness.powerMean(spectrum[Self.bassBands])
        defer { recent = Array((recent + [bass]).suffix(2)) }
        guard let lowest = recent.min() else { return false }

        // Sound starting out of silence is not a beat, and must not teach the detector that rises are huge.
        guard lowest > Self.floor else { return false }
        let rise = max(0, bass - lowest)
        let deviation = max(0, meanSquareRise - meanRise * meanRise).squareRoot()
        let threshold = max(Self.minimumRise, meanRise + Self.sensitivity * deviation)
        let weight = Float(min(1, elapsed / Self.memory)), learned = min(rise, Self.largestLearnedRise)
        meanRise += weight * (learned - meanRise)
        meanSquareRise += weight * (learned * learned - meanSquareRise)

        guard time >= Self.warmUp, bass > Self.floor, rise > threshold, time - lastBeat >= Self.refractory
        else { return false }
        lastBeat = time
        // A clear kick pulses fully; one just over the threshold a little less.
        pulse = Double(min(1, 0.6 + 0.4 * (rise - threshold) / threshold))
        return true
    }
}

/// The loudness the light measures against: follows the music's own level, so a quietly mastered song moves the
/// light as much as a loud one. Rises within seconds, falls slowly, and holds through silence.
struct LoudnessReference {
    static let range: ClosedRange<Float> = -42 ... -8
    private(set) var decibels: Float = -18

    mutating func step(rms: Float, elapsed: Double) {
        guard rms > Energy.silence else { return }
        let time = rms > decibels ? 3.0 : 8.0
        decibels += Float(min(1, elapsed / time)) * (rms - decibels)
        decibels = min(max(decibels, Self.range.lowerBound), Self.range.upperBound)
    }
}

enum Energy {
    /// The meter rests at -60 dB; anything this quiet is silence.
    static let silence: Float = -57

    /// How bright the light is for a loudness `rms` (dB), measured against the recent `reference` (dB), at a
    /// `volume` of 0...1. 0 at 20 dB under the reference, full at 4 dB over it; 0 when silent or at volume 0.
    /// Never decreases as `rms` or `volume` rise.
    static func value(rms: Float, reference: Float, volume: Float) -> Double {
        guard rms.isFinite, reference.isFinite, volume.isFinite, volume > 0, rms > silence else { return 0 }
        let position = min(max(Double(rms - reference + 20) / 24, 0), 1)
        return pow(position, 1.6) * Double(min(volume, 1)).squareRoot()
    }
}

enum Loudness {
    /// The average power of some bands in decibels: one loud band counts, as the ear hears it.
    static func powerMean(_ decibels: ArraySlice<Float>) -> Float {
        guard !decibels.isEmpty else { return -90 }
        let power = decibels.reduce(Float(0)) { $0 + pow(10, $1 / 10) } / Float(decibels.count)
        return power > 0 ? 10 * log10(power) : -90
    }

    static func combined(_ left: Float, _ right: Float) -> Float {
        powerMean([left, right][...])
    }

    /// -1 (all left) ... 1 (all right): 8 dB of difference leans fully. 0 in silence.
    static func tilt(left: Float, right: Float) -> Double {
        guard max(left, right) > Energy.silence else { return 0 }
        return min(max(Double(right - left) / 8, -1), 1)
    }
}

/// Seven bars from about 30 Hz to 14 kHz, each measured against its own recent level so the treble moves as much
/// as the bass.
struct SpectrumBars {
    static let groups: [Range<Int>] = [3..<9, 9..<15, 15..<21, 21..<27, 27..<33, 33..<39, 39..<45]
    private var averages = [Float](repeating: -40, count: groups.count)

    mutating func step(_ spectrum: [Float], elapsed: Double) -> [Double] {
        guard spectrum.count >= Self.groups[Self.groups.count - 1].upperBound else {
            return Array(repeating: 0, count: Self.groups.count)
        }
        let weight = Float(min(1, elapsed / 4))
        return Self.groups.indices.map { index in
            let level = Loudness.powerMean(spectrum[Self.groups[index]])
            guard level > -80 else { return 0 }
            averages[index] += weight * (level - averages[index])
            return min(max(0.5 + Double(level - averages[index]) / 16, 0.06), 1)
        }
    }
}

/// Moves `value` toward `target` with a time constant of `rise` seconds going up and `fall` going down.
func approach(_ value: Double, _ target: Double, rise: Double, fall: Double, elapsed: Double) -> Double {
    let time = target > value ? rise : fall
    return value + (target - value) * (1 - exp(-elapsed / time))
}
