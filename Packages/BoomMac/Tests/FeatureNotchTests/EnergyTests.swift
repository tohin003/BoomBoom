import BoomPlayer
import Foundation
import Testing
@testable import FeatureNotch

/// The loudness, the tones and the voice.
struct EnergyTests {
    private func values(_ room: ListeningRoom, _ value: (LightFrame) -> Double, from: Double, to: Double) -> [Double] {
        room.pictures.filter { (from..<to).contains($0.seen - room.songStart) }.map { value($0.frame) }
    }

    private func mean(_ values: [Double]) -> Double { values.reduce(0, +) / Double(max(values.count, 1)) }

    @Test(arguments: [-24.0, -10]) func verseIsDimAndChorusIsBright(master: Double) throws {
        var sound = MadeUpSong(bpm: 120, kickSlots: [0, 2, 4, 6], master: .level(-14), seconds: 32).make().sound
        sound.scale { time in Int(time / 8) % 2 == 0 ? 0.251 : 1 }
        sound.bring(to: master)
        let room = ListeningRoom()
        room.load(try sound.song())
        room.run(31)
        let verse = mean(values(room, \.level, from: 5, to: 7.8) + values(room, \.level, from: 16.4, to: 23.8))
        let chorus = mean(values(room, \.level, from: 8.4, to: 15.8) + values(room, \.level, from: 24.4, to: 31))
        print(String(format: "LEVEL at %.0f dB: verse %.2f, chorus %.2f", master, verse, chorus))
        #expect(verse <= 0.5 && verse > 0.1)
        #expect(chorus >= 0.85)
    }

    @Test func levelFollowsTheLoudness() throws {
        var sound = MadeUpSong(bpm: 100, kickSlots: [0, 3, 4], master: .level(-14), seconds: 40).make().sound
        // A new strength every bar and a bit.
        let steps: [Float] = [0.3, 1, 0.5, 0.12, 0.8, 0.2, 0.9, 0.4, 1, 0.6, 0.15, 0.7, 0.35, 1, 0.25, 0.5]
        sound.scale { steps[Int($0 / 2.6) % steps.count] }
        let room = ListeningRoom()
        room.load(try sound.song())
        room.run(39)
        var levels: [Double] = [], loudnesses: [Double] = []
        for time in stride(from: 1.0, to: 38, by: 0.1) {
            levels.append(mean(values(room, \.level, from: time - 0.02, to: time + 0.02)))
            loudnesses.append(sound.loudness(from: time - 0.2, for: 0.4))
        }
        let found = correlation(levels, loudnesses)
        print(String(format: "LEVEL correlation with the loudness of 0.4 s around each moment: %.3f", found))
        #expect(found >= 0.9)
    }

    @Test func sweepLightsTheTonesOneAfterAnother() throws {
        let sweep = 12.0
        var phase = 0.0
        let sound = Sound(seconds: 3 * sweep) { time in
            phase += 40 * pow(350, time.truncatingRemainder(dividingBy: sweep) / sweep) / Sound.rate
            return Float(0.3 * sin(2 * .pi * phase))
        }
        let room = ListeningRoom()
        room.load(try sound.song())
        room.run(3 * sweep - 0.5)
        var right = 0, count = 0, lit = Set<Int>()
        for picture in room.pictures {
            let time = picture.seen - room.songStart, place = time.truncatingRemainder(dividingBy: sweep) / sweep
            guard time > 0.2, place > 0.005, place < 0.995 else { continue }
            let tones = picture.frame.tones, expected = place * Double(tones.count - 1)
            // Two neighbours may share the light: the middle of what is brightest.
            let most = tones.max() ?? 0, brightest = tones.indices.filter { tones[$0] >= 0.9 * most }
            let found = Double(brightest.reduce(0, +)) / Double(brightest.count)
            count += 1
            if most > 0.5, abs(found - expected) <= 1 { right += 1 }
            brightest.forEach { lit.insert($0) }
        }
        print("TONES in a sweep: the right one in \(right) of \(count) pictures, \(lit.count) of them lit")
        #expect(Double(right) >= 0.97 * Double(count) && lit.count == LightFrame.toneCount)
    }

    @Test(arguments: ["song", "drums", "pads"]) func noVoiceWhereNobodySings(kind: String) throws {
        var song = MadeUpSong(bpm: 110, kickSlots: [0, 3, 4], master: .level(-14))
        song.hasMusic = kind != "drums"
        song.hasDrums = kind != "pads"
        let room = ListeningRoom()
        room.load(try song.make().sound.song())
        room.run(19)
        let voice = values(room, \.voice, from: 0, to: 19)
        print(String(format: "VOICE in made-up %@: %.3f on average, %.2f at most", kind, mean(voice), voice.max() ?? 0))
        #expect(mean(voice) < 0.15)
    }

    // MARK: One step at a time

    private func hop(_ power: Float) -> SoundHop {
        var hop = SoundHop()
        (hop.left, hop.right) = (power, power)
        return hop
    }

    private func lit(volume: Float, power: Float = 0.04, voice: Float = 0.04) -> LightFrame {
        var signal = LightSignal()
        let hops = Array(repeating: hop(power), count: 300)
        _ = signal.step(
            SoundAhead(run: .init(stream: 1, first: 0, hops: hops), voices: [.init(stream: 1, first: 0, powers: hops.map { _ in voice })]),
            volume: volume, balance: 0, isOn: true, elapsed: 0)
        for tick in 0..<60 {
            let ear = SoundAhead.Ear(stream: 1, place: 20 + Double(tick) * 3.3, loudest: .init(power: 0.04, tones: Array(repeating: 0.04, count: 24)))
            _ = signal.step(SoundAhead(ear: ear), volume: volume, balance: 0, isOn: true, elapsed: 1 / 60)
        }
        return signal.frame
    }

    @Test func risesWithVolumeAndIsDarkWithoutIt() {
        let frames = [0, 0.1, 0.4, 0.8, 1].map { lit(volume: $0) }
        #expect(zip(frames, frames.dropFirst()).allSatisfy { $0.level < $1.level && $0.voice < $1.voice })
        #expect(frames[0].level == 0 && frames[0].voice == 0 && frames[0].presence > 0.9)
        #expect(frames[4].level > 0.95 && frames[4].voice > 0.95)
        #expect(lit(volume: .nan).level == 0 && lit(volume: 7).level <= 1)
    }

    @Test func darkInSilence() {
        let frame = lit(volume: 1, power: 0, voice: 0)
        #expect(frame.level == 0 && frame.voice == 0 && frame.tilt == 0 && frame.tones.allSatisfy { $0 == 0 })
    }

    @Test func tiltLeansToTheLouderSide() {
        func tilt(_ left: Float, _ right: Float, balance: Float = 0) -> Double {
            var hop = SoundHop()
            (hop.left, hop.right) = (left, right)
            return Loudness.tilt([hop][...], balance: balance)
        }
        #expect(tilt(0.1, 0.01) == -1)
        #expect(tilt(0.01, 0.04) > 0.5)
        #expect(tilt(0.03, 0.03) == 0)
        #expect(tilt(1e-7, 1e-8) == 0)
        #expect(tilt(0.03, 0.03, balance: 0.5) > 0.5 && tilt(0.03, 0.03, balance: -1) == -1)
    }
}
