import Foundation
import Testing
@testable import FeatureNotch

/// The three drums, from a song's packets to the light's numbers.
struct BeatDetectorTests {
    static let songs = [
        MadeUpSong(bpm: 60, kickSlots: [0, 2, 4, 6], master: .level(-24)),
        MadeUpSong(bpm: 75, kickSlots: [0, 3, 4], master: .level(-14)),
        MadeUpSong(bpm: 90, kickSlots: [0, 5], master: .level(-8)),
        MadeUpSong(bpm: 104, kickSlots: [0, 2, 4, 6], master: .limited),
        MadeUpSong(bpm: 120, kickSlots: [0, 2, 4, 6], master: .level(-24)),
        MadeUpSong(bpm: 128, kickSlots: [0, 2, 4, 6], master: .level(-14)),
        MadeUpSong(bpm: 140, kickSlots: [0, 3, 6], master: .level(-8)),
        MadeUpSong(bpm: 160, kickSlots: [0, 2, 4, 6], master: .limited),
        MadeUpSong(bpm: 180, kickSlots: [0, 2, 4, 6], master: .level(-14)),
        MadeUpSong(bpm: 180, kickSlots: [0, 2, 4, 6], master: .level(-24)),
    ]

    /// Ticks that come 8 ms early or late and one that hangs for 150 ms; the hits that fall in that gap are not counted.
    private static func listen(to song: MadeUpSong) throws -> [Fit] {
        let made = song.make(), room = ListeningRoom()
        room.load(try made.sound.song())
        room.run(song.seconds / 2)
        let gap = room.now
        room.stall(0.15)
        room.run(song.seconds / 2 - 0.15)
        let isOutside = { (time: Double) in time < gap - 0.02 || time > gap + 0.2 }
        let drums: [(KeyPath<LightFrame, Double>, [Double])] = [(\.kick, made.kicks), (\.snare, made.snares), (\.hat, made.hats)]
        return drums.map { drum, moments in
            Fit(room.jumps(drum).filter(isOutside), to: moments.map { $0 + room.songStart }.filter(isOutside))
        }
    }

    @Test func everyDrumJumpsWithItsHit() async throws {
        let fits = try await withThrowingTaskGroup(of: (Int, [Fit]).self) { group in
            for (index, song) in Self.songs.enumerated() { group.addTask { (index, try Self.listen(to: song)) } }
            return try await group.reduce(into: [Int: [Fit]]()) { $0[$1.0] = $1.1 }
        }
        var sums = [Fit(), Fit(), Fit()]
        for (index, song) in Self.songs.enumerated() {
            let fit = try #require(fits[index])
            print("LIGHT \(song): kick \(fit[0].summary); snare \(fit[1].summary); hat \(fit[2].summary)")
            for (drum, fit) in fit.enumerated() {
                #expect(fit.recall >= 0.9 && fit.extra <= 1, "\(Drum.allCases[drum]) in \(song)")
                sums[drum] = sums[drum] + fit
            }
        }
        print("LIGHT all: kick \(sums[0].summary); snare \(sums[1].summary); hat \(sums[2].summary)")
        #expect(sums[0].recall >= 0.97 && sums[0].extraShare <= 0.03)
        #expect(sums[1].recall >= 0.95 && sums[1].extraShare <= 0.03)
        #expect(sums[2].recall >= 0.9 && sums[2].extraShare <= 0.03)
        for sum in sums { #expect(sum.share(within: 0.015) >= 0.99) }
    }

    @Test(arguments: ["tone", "noise", "pad", "glide"])
    func soundWithoutDrumsGivesNoKicks(kind: String) throws {
        var noise = Noise(), phase = 0.0
        let sound = Sound(seconds: 12) { time in
            switch kind {
            case "tone":
                return Float(0.3 * sin(2 * .pi * 80 * time) + 0.1 * sin(2 * .pi * 440 * time))
            case "noise":
                return 0.2 * noise.next()
            case "pad":
                let swell = 0.5 - 0.5 * cos(2 * .pi * time / 4)
                return Float(swell * (0.15 * sin(2 * .pi * 65.4 * time) + 0.1 * (sin(2 * .pi * 196 * time) + sin(2 * .pi * 261.6 * time))))
            default:
                // A voice that slides between 110 and 440 Hz, with overtones.
                phase += 220 * pow(2, sin(2 * .pi * time / 3)) / Sound.rate
                return Float((1...6).reduce(0) { $0 + 0.15 / Double($1) * sin(2 * .pi * phase * Double($1)) })
            }
        }
        let room = ListeningRoom()
        room.load(try sound.song())
        room.run(11.5)
        #expect(room.pictures.contains { $0.frame.level > 0.3 })
        #expect(room.jumps(\.kick).isEmpty)
        #expect(room.jumps(\.snare).isEmpty)
    }
}
