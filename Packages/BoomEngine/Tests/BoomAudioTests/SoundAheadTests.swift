import CBoomAudio
import Foundation
import Testing
@testable import BoomAudio

/// Looking at the sound before it is heard: the ring's peek, the render thread's marks, the bands and the voice.
struct SoundAheadTests {
    private func write(_ values: Range<Int>, to ring: OpaquePointer) {
        let samples = values.map(Float.init)
        let written = samples.withUnsafeBufferPointer { samples in
            [samples.baseAddress!].withUnsafeBufferPointer { boom_ring_write(ring, $0.baseAddress!, UInt32(samples.count)) }
        }
        #expect(Int(written) == values.count)
    }

    private func peek(_ ring: OpaquePointer, from: UInt64, count: Int) -> [Float]? {
        var samples = [Float](repeating: -1, count: count)
        let isThere = samples.withUnsafeMutableBufferPointer { samples in
            [samples.baseAddress!].withUnsafeBufferPointer { boom_ring_peek(ring, from, $0.baseAddress!, UInt32(count)) }
        }
        return isThere ? samples : nil
    }

    private func read(_ count: Int, from ring: OpaquePointer) -> [Float] {
        var samples = [Float](repeating: -1, count: count)
        let read = samples.withUnsafeMutableBufferPointer { samples in
            [samples.baseAddress!].withUnsafeBufferPointer { boom_ring_read(ring, $0.baseAddress!, UInt32(count)) }
        }
        return Array(samples.prefix(Int(read)))
    }

    @Test func peekSeesWhatIsNotReadYetAndLeavesItThere() throws {
        let ring = try #require(boom_ring_create(1024, 1))
        defer { boom_ring_destroy(ring) }
        write(0..<1000, to: ring)
        #expect(peek(ring, from: 300, count: 200) == (300..<500).map(Float.init))
        #expect(peek(ring, from: 900, count: 101) == nil, "not all written")
        #expect(read(600, from: ring) == (0..<600).map(Float.init), "the peek took nothing")
        #expect(peek(ring, from: 599, count: 10) == nil, "already read")
        // Across the ring's end.
        write(1000..<1500, to: ring)
        #expect(peek(ring, from: 900, count: 500) == (900..<1400).map(Float.init))
        #expect(peek(ring, from: UInt64.max - 5, count: 10) == nil)
    }

    @Test func noTwoRingsShareANumber() throws {
        let first = try #require(boom_ring_create(64, 1)), id = boom_ring_id(first)
        boom_ring_destroy(first)
        let second = try #require(boom_ring_create(64, 1))
        defer { boom_ring_destroy(second) }
        #expect(boom_ring_id(second) != id)
    }

    /// The marks say which frames went out when; nobody taking them costs nothing but the marks.
    @Test func marksFollowTheRenderCalls() throws {
        let renderer = try #require(boom_renderer_create()), ring = try #require(boom_ring_create(1 << 20, 2))
        defer { boom_renderer_destroy(renderer); boom_ring_destroy(ring) }
        let silence = [Float](repeating: 0, count: 1 << 20)
        silence.withUnsafeBufferPointer { silence in
            [silence.baseAddress!, silence.baseAddress!].withUnsafeBufferPointer {
                _ = boom_ring_write(ring, $0.baseAddress!, 1 << 20)
            }
        }
        _ = boom_renderer_swap_ring(renderer, ring)
        var left = [Float](repeating: 0, count: 256), right = left
        var marks = [BoomMark](repeating: BoomMark(), count: 2000)
        _ = boom_renderer_render_at(renderer, &left, &right, 256, 1)
        #expect(boom_renderer_take_marks(renderer, &marks, 2000) == 0, "nothing sounds before play")
        boom_renderer_set_playing(renderer, true)
        for call in 0..<3 { _ = boom_renderer_render_at(renderer, &left, &right, 256, Double(call)) }
        #expect(boom_renderer_take_marks(renderer, &marks, 2) == 2)
        #expect(marks[1].frame == 256 && marks[1].frames == 256 && marks[1].time == 1 && marks[1].ring == boom_ring_id(ring))
        #expect(boom_renderer_take_marks(renderer, &marks, 2000) == 1)
        for call in 0..<1500 { _ = boom_renderer_render_at(renderer, &left, &right, 256, Double(call)) }
        #expect(boom_renderer_take_marks(renderer, &marks, 2000) == 1024)
        #expect(marks[1023].time == 1023)
    }

    /// A gap in the middle of a song must not tap; a song's own last frame is played as it is, and a pause fades as ever.
    @Test(arguments: [0, 1, 100, 400], [128, 512])
    func runningDryFadesOutAndTheEndOfASongDoesNot(over: Int, frames: Int) throws {
        let left = min(over, frames - 1)
        for isTheEnd in [false, true] {
            let renderer = try #require(boom_renderer_create()), ring = try #require(boom_ring_create(4096, 2))
            defer { boom_renderer_destroy(renderer); boom_ring_destroy(ring) }
            let sound = [Float](repeating: 0.5, count: 2 * frames + left)
            sound.withUnsafeBufferPointer { sound in
                [sound.baseAddress!, sound.baseAddress!].withUnsafeBufferPointer {
                    _ = boom_ring_write(ring, $0.baseAddress!, UInt32(sound.count))
                }
            }
            boom_ring_set_finished(ring, isTheEnd)
            _ = boom_renderer_swap_ring(renderer, ring)
            boom_renderer_set_playing(renderer, true)
            var out: [Float] = [], silent: [Bool] = []
            for _ in 0..<4 {
                var l = [Float](repeating: 0, count: frames), r = l
                silent.append(boom_renderer_render(renderer, &l, &r, UInt32(frames)))
                #expect(l == r)
                out += l
            }
            let after = out[(2 * frames - 1)...]
            if isTheEnd {
                #expect(after.prefix(left + 1).allSatisfy { $0 == 0.5 } && after.dropFirst(left + 1).allSatisfy { $0 == 0 })
            } else {
                let steps = zip(after, after.dropFirst()).map { abs($1 - $0) }
                #expect(steps.max()! <= 0.5 / Float(min(frames, 256)) + 1e-6)
            }
            #expect(out[(3 * frames)...].allSatisfy { $0 == 0 })
            #expect(silent == [false, false, left == 0 && isTheEnd, true])
        }
    }

    @Test func eachToneIsLoudestAtItsOwnPitch() {
        for tone in stride(from: 0, to: SoundHop.toneCount, by: 4) {
            let hertz = 40 * pow(350, Double(tone) / Double(SoundHop.toneCount - 1))
            let samples = (0..<48_000).map { Float(sin(2 * .pi * hertz * Double($0) / 48_000)) }
            let hops = samples.withUnsafeBufferPointer { SoundBands().measure(left: $0, right: $0) }
            #expect(hops.count == 200)
            let last = hops[190].tones
            #expect(last.indices.max { last[$0] < last[$1] } == tone)
            #expect(tone < 3 || last[tone] > 100 * last[tone - 3])
        }
    }

    /// The ear's weighting.
    @Test func loudnessWeighsLikeTheStandard() {
        // BS.1770: a 997 Hz sine at full scale in one channel reads -3.01, which its constant of -0.691 is part of.
        let samples = (0..<48_000).map { Float(sin(2 * .pi * 997 * Double($0) / 48_000)) }
        let hops = samples.withUnsafeBufferPointer { SoundBands().measure(left: $0, right: $0) }
        let power = hops.dropFirst(20).reduce(0) { $0 + $1.left } / Float(hops.count - 20)
        #expect(abs(10 * log10(power) - 0.691 + 3.01) < 0.05)
    }

    @Test func whatLastsIsHeldAndAHitIsNot() {
        var powers = [Float](repeating: 0.001, count: 100)
        for hop in 30..<38 { powers[hop] = 1 }
        for hop in 60..<100 { powers[hop] = 0.1 }
        let held = VoiceFinder.held(powers)
        #expect(held[25..<45].allSatisfy { $0 < 0.05 })
        #expect(held[80] > 0.09)
    }
}
