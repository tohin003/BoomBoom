import Foundation
import Testing
@testable import FeatureNotch

/// Spectra as `LevelMeter` hands them out about 30 times a second: each band rises at once to the sound's level and
/// falls back at 45 dB a second.
private func meterFrames(seconds: Double, fps: Double = 30, sound: (Double) -> [Float]) -> [[Float]] {
    let count = Int(seconds * fps)
    var bars = [Float](repeating: -90, count: 48)
    var frames: [[Float]] = []
    for index in 0..<count {
        let raw = sound(Double(index) / fps)
        for band in bars.indices { bars[band] = max(raw[band], bars[band] - Float(45 / fps), -90) }
        frames.append(bars)
    }
    return frames
}

/// A dance track's low end as the engine's analyser hears it: a kick on every beat (a 60 ms decay) over a held bass
/// line, averaged over the 85 ms each spectrum covers, with a little noise in every band.
private func kickPattern(bpm: Double) -> (Double) -> [Float] {
    { time in
        let window = stride(from: time - 0.085, through: time, by: 0.005).map { moment -> Double in
            guard moment >= 0 else { return 0 }
            let since = moment.truncatingRemainder(dividingBy: 60 / bpm)
            return exp(-since / 0.06) * exp(-since / 0.06)
        }
        let kickPower = window.reduce(0, +) / Double(window.count)
        let kick = Float(10 * log10(max(kickPower, 1e-9))) - 6
        return (0..<48).map { band in
            let noise = Float(sin(Double(band) * 12.9898 + time * 78.233)) * 0.8
            if band < 14 { return max(kick, band >= 8 ? -30 : -45) + noise }
            return -48 + noise
        }
    }
}

private func onsets(in frames: [[Float]], fps: Double = 30) -> (times: [Double], pulses: [Double]) {
    var detector = BeatDetector()
    var times: [Double] = [], pulses: [Double] = []
    for (index, frame) in frames.enumerated() {
        if detector.step(spectrum: frame, elapsed: 1 / fps) { times.append(Double(index) / fps) }
        pulses.append(detector.pulse)
    }
    return (times, pulses)
}

struct BeatDetectorTests {
    @Test(arguments: [(120.0, 6.0), (90, 5), (128, 6)])
    func kickPatternGivesItsTempo(bpm: Double, tolerance: Double) {
        let found = onsets(in: meterFrames(seconds: 60, sound: kickPattern(bpm: bpm))).times
        #expect(abs(Double(found.count) - bpm) <= tolerance, "\(found.count) beats in a minute at \(bpm) bpm")
    }

    @Test func steadyToneGivesNoBeats() {
        let tone: (Double) -> [Float] = { time in
            (0..<48).map { band in (band < 14 ? -12 : -50) + Float(sin(Double(band) + time * 40)) * 0.4 }
        }
        let found = onsets(in: meterFrames(seconds: 20, sound: tone)).times
        #expect(found.filter { $0 >= BeatDetector.warmUp }.isEmpty)
    }

    @Test func silenceGivesNoBeats() {
        let found = onsets(in: meterFrames(seconds: 20) { _ in Array(repeating: -90, count: 48) }).times
        #expect(found.isEmpty)
    }

    @Test func pulseDecaysBetweenBeats() throws {
        let (times, pulses) = onsets(in: meterFrames(seconds: 10, sound: kickPattern(bpm: 120)))
        try #require(times.count >= 4)
        let first = Int((times[1] * 30).rounded()), next = Int((times[2] * 30).rounded())
        #expect(pulses[first] >= 0.6)
        for index in (first + 1)..<next { #expect(pulses[index] < pulses[index - 1]) }
        #expect(pulses[next - 1] < 0.15)
    }

    /// Music starting out of silence is not itself a beat, and the kicks are found within a second of it.
    @Test func beatsStartPromptlyAfterSilence() throws {
        let kicks = kickPattern(bpm: 120)
        let frames = meterFrames(seconds: 6) { time in time < 2 ? Array(repeating: -90, count: 48) : kicks(time - 2) }
        let found = onsets(in: frames).times
        let first = try #require(found.first)
        #expect(first >= 2 && first < 3)
        #expect(found.count >= 7)
    }

    @Test func spectrumWithoutBassBandsIsIgnored() {
        var detector = BeatDetector()
        for _ in 0..<60 {
            let started = detector.step(spectrum: [0, -90, 0], elapsed: 1 / 30)
            #expect(!started)
        }
    }
}
