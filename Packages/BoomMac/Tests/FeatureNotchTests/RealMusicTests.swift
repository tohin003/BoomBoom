import Foundation
import Testing
@testable import FeatureNotch

/// A real song, when the machine that runs this has one: `BOOM_SONG` names raw 48 kHz stereo floats, `BOOM_VOICE` the voice
/// alone in it (48 kHz, one channel), 60 seconds of which are compared.
struct RealMusicTests {
    static let song = ProcessInfo.processInfo.environment["BOOM_SONG"]

    static func floats(_ path: String, _ count: Int) throws -> [Float] {
        try Data(contentsOf: URL(filePath: path), options: .mappedIfSafe).withUnsafeBytes { Array($0.bindMemory(to: Float.self).prefix(count)) }
    }

    @Test(.enabled(if: song != nil)) func voiceAndTonesFollowTheSong() throws {
        let seconds = 62
        let samples = try Self.floats(try #require(Self.song), seconds * 96_000)
        var sound = Sound(seconds: 0)
        sound.left = stride(from: 0, to: samples.count, by: 2).map { samples[$0] }
        sound.right = stride(from: 1, to: samples.count, by: 2).map { samples[$0] }
        let room = ListeningRoom()
        room.load(try sound.song())
        room.run(61)
        func values(_ value: (LightFrame) -> Double, from: Double, to: Double) -> [Double] {
            room.pictures.filter { (from..<to).contains($0.seen - room.songStart) }.map { value($0.frame) }
        }
        func mean(_ values: [Double]) -> Double { values.reduce(0, +) / Double(max(values.count, 1)) }
        let before = mean(values(\.voice, from: 0, to: 18)), singing = mean(values(\.voice, from: 20, to: 60))
        print(String(format: "VOICE %.3f before the singing, %.3f in it", before, singing))
        #expect(before < 0.1 && singing > 0.4)

        if let path = ProcessInfo.processInfo.environment["BOOM_VOICE"] {
            let voice = try Self.floats(path, 60 * 48_000 + 48_000), late = 2688
            var heard: [Double] = [], amplitudes: [Double] = [], levels: [Double] = []
            for slot in 0..<1200 {
                let time = Double(slot) / 20, start = Int(time * 48_000) + late
                let power = voice[start..<start + 2400].reduce(0) { $0 + $1 * $1 } / 2400
                heard.append(mean(values(\.voice, from: time, to: time + 0.05)))
                amplitudes.append(Double(power.squareRoot()))
                levels.append(max(-50, 10 * log10(Double(power) + 1e-10)))
            }
            let first = correlation(heard, amplitudes), second = correlation(heard, levels)
            let sung = (400..<1200)
            print(String(format: "VOICE correlation with its amplitude %.3f, with its dB %.3f; while sung %.3f and %.3f", first, second, correlation(Array(heard[sung]), Array(amplitudes[sung])), correlation(Array(heard[sung]), Array(levels[sung]))))
            #expect(max(first, second) >= 0.9)
        }
        for tone in 0..<LightFrame.toneCount {
            let all = values({ $0.tones[tone] }, from: 1, to: 60).sorted()
            print(String(format: "TONE %2d: least %.2f, a quarter under %.2f, half under %.2f, most %.2f", tone, all[0], all[all.count / 4], all[all.count / 2], all[all.count - 1]))
            #expect(all[all.count - 1] >= 0.8 && all[0] <= 0.3)
        }
    }
}

/// Pearson's.
func correlation(_ a: [Double], _ b: [Double]) -> Double {
    let meanA = a.reduce(0, +) / Double(a.count), meanB = b.reduce(0, +) / Double(b.count)
    var ab = 0.0, aa = 0.0, bb = 0.0
    for (x, y) in zip(a, b) {
        ab += (x - meanA) * (y - meanB)
        aa += (x - meanA) * (x - meanA)
        bb += (y - meanB) * (y - meanB)
    }
    return ab / (aa * bb).squareRoot()
}
