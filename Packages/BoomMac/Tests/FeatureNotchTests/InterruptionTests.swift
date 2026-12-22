import Foundation
import Testing
@testable import FeatureNotch

/// What happens to a playing song leaves no hit that is not in it, and never a dark gap longer than 0.3 s.
struct InterruptionTests {
    private static let made = MadeUpSong(bpm: 120, kickSlots: [0, 2, 4, 6], master: .level(-14)).make()

    private func fit(_ room: ListeningRoom, from: Double, to: Double, songStart: Double? = nil) -> Fit {
        let start = songStart ?? room.songStart
        let isInside = { (time: Double) in time > from + 0.03 && time < to - 0.03 }
        return Fit(room.jumps(\.kick).filter(isInside), to: Self.made.kicks.map { $0 + start }.filter(isInside))
    }

    /// The longest time without light among the pictures between two moments.
    private func longestGap(_ room: ListeningRoom, from: Double, to: Double) -> Double {
        var longest = 0.0, since = from
        for picture in room.pictures where picture.seen >= from && picture.seen <= to {
            if picture.frame.level > 0.02 { since = picture.seen }
            longest = max(longest, picture.seen - since)
        }
        return longest
    }

    private func check(_ fit: Fit, _ what: String) {
        print("LIGHT \(what): \(fit.summary)")
        #expect(fit.recall >= 0.95 && fit.extra == 0, "\(what): \(fit.summary)")
    }

    @Test func jump() throws {
        let room = ListeningRoom()
        room.load(try Self.made.sound.song())
        room.run(4)
        let before = fit(room, from: room.songStart, to: room.now), jumped = room.now
        // Into the middle of a kick's fall.
        room.seek(to: 12.3)
        room.run(5)
        check(before, "before a jump")
        check(fit(room, from: jumped + 0.05, to: room.now), "after a jump")
        #expect(longestGap(room, from: jumped - 1, to: room.now) <= 0.3)
    }

    @Test func gaplessChangeOfSong() throws {
        let room = ListeningRoom()
        // It ends in the middle of the music: the next one follows without a pause.
        var short = Self.made.sound
        short.left.removeSubrange(6 * 48_000..<short.left.count)
        short.right.removeSubrange(6 * 48_000..<short.right.count)
        room.load(try short.song())
        room.follow(with: try Self.made.sound.song())
        room.run(1)
        let first = room.songStart
        room.run(10)
        check(fit(room, from: first, to: first + 5.9, songStart: first), "before a gapless change")
        #expect(room.songStart > first + 5)
        check(fit(room, from: room.songStart + 0.1, to: room.now), "after a gapless change")
        #expect(longestGap(room, from: first + 1, to: room.now) <= 0.3)
    }

    @Test func pauseAndPlay() throws {
        let room = ListeningRoom()
        room.load(try Self.made.sound.song())
        room.run(3.1)
        let paused = room.now
        room.pause()
        room.run(1)
        #expect(room.jumps(\.kick).allSatisfy { $0 < paused + 0.05 })
        #expect(room.pictures.last?.frame.presence ?? 1 < 0.01, "so the model stops ticking")
        #expect(room.pictures.last?.frame.level ?? 1 < 0.01)
        let played = room.now
        room.play()
        room.run(4)
        check(fit(room, from: played + 0.05, to: room.now), "after a pause")
        #expect(longestGap(room, from: played, to: room.now) <= 0.3)
    }

    @Test func engineRestartAfterAChangeOfOutput() throws {
        let room = ListeningRoom()
        room.load(try Self.made.sound.song())
        room.run(3.2)
        let stopped = room.now, before = room.songStart
        room.isEngineRunning = false
        room.run(0.15)
        // The new output is a slow one.
        room.isEngineRunning = true
        room.latency = 0.06
        room.run(5)
        check(fit(room, from: before, to: stopped, songStart: before), "before a change of output")
        check(fit(room, from: stopped + 0.3, to: room.now), "after a change of output")
        #expect(longestGap(room, from: stopped - 1, to: room.now) <= 0.3)
    }

    /// Over Bluetooth the sound is heard 0.18 s after it has left.
    @Test func slowOutput() throws {
        let room = ListeningRoom()
        room.latency = 0.18
        room.load(try Self.made.sound.song())
        room.run(12)
        let found = fit(room, from: room.songStart, to: room.now)
        check(found, "0.18 s late")
        #expect(found.share(within: 0.015) == 1)
    }
}
