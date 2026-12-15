import Foundation
import Testing
@testable import FeatureNotch

struct EnergyTests {
    private let loudnesses = stride(from: Float(-90), through: 12, by: 0.5).map { $0 }

    @Test(arguments: [Float(-40), -18, -8])
    func risesWithLoudness(reference: Float) {
        for volume: Float in [0.05, 0.4, 1] {
            let values = loudnesses.map { Energy.value(rms: $0, reference: reference, volume: volume) }
            #expect(zip(values, values.dropFirst()).allSatisfy { $0 <= $1 })
            #expect(values.last ?? 0 > 0.2)
        }
    }

    @Test func risesWithVolume() {
        let volumes = stride(from: Float(0), through: 1, by: 0.01).map { $0 }
        let values = volumes.map { Energy.value(rms: -20, reference: -18, volume: $0) }
        #expect(zip(values, values.dropFirst()).allSatisfy { $0 <= $1 })
        #expect(values.last == Energy.value(rms: -20, reference: -18, volume: 1))
    }

    @Test func staysWithinZeroAndOne() {
        let odd: [Float] = [-.infinity, -500, .nan, 40, 500, .infinity]
        for rms in loudnesses + odd {
            for volume: Float in [-1, 0, 0.5, 1, 3, .nan] {
                let value = Energy.value(rms: rms, reference: -18, volume: volume)
                #expect((0...1).contains(value), "rms \(rms) volume \(volume) gave \(value)")
            }
        }
        #expect(Energy.value(rms: 6, reference: -18, volume: 1) == 1)
    }

    @Test func darkAtZeroVolumeAndInSilence() {
        for rms in loudnesses { #expect(Energy.value(rms: rms, reference: -18, volume: 0) == 0) }
        #expect(Energy.value(rms: -60, reference: -40, volume: 1) == 0)
    }

    /// A song mastered 24 dB quieter than another still lights up as much once the reference has followed it.
    @Test func quietMasterStillMoves() {
        func peakEnergy(level: Float) -> Double {
            var signal = LightSignal()
            var peak = 0.0
            for index in 0..<(30 * 20) {
                let time = Double(index) / 30
                let swing = Float(sin(time * 2 * .pi * 2)) * 5
                let reading = MeterReading(rmsLeft: level + swing, rmsRight: level + swing, spectrum: [])
                _ = signal.step(reading, volume: 1, isOn: true, elapsed: 1 / 30)
                if time > 15 { peak = max(peak, signal.frame.energy) }
            }
            return peak
        }
        let loud = peakEnergy(level: -10), quiet = peakEnergy(level: -34)
        #expect(quiet > 0.6)
        #expect(abs(loud - quiet) < 0.15)
    }

    @Test func mutedSignalIsDark() {
        var signal = LightSignal()
        for _ in 0..<90 {
            _ = signal.step(MeterReading(rmsLeft: -12, rmsRight: -12, spectrum: []), volume: 0, isOn: true, elapsed: 1 / 30)
        }
        #expect(signal.frame.energy == 0)
        #expect(signal.frame.beat == 0)
        #expect(signal.frame.presence > 0.9)
    }

    @Test func tiltLeansToTheLouderSide() {
        #expect(Loudness.tilt(left: -10, right: -20) < -0.9)
        #expect(Loudness.tilt(left: -20, right: -14) > 0.5)
        #expect(Loudness.tilt(left: -15, right: -15) == 0)
        #expect(Loudness.tilt(left: -60, right: -60) == 0)
    }
}
