import CBoomAudio
import CTornVoice
import Foundation
import Testing

// "Speaker separation", heard with the ears of the dummy head whose recordings the spatial stage plays.

private struct Complex {
    var re = 0.0, im = 0.0
    var power: Double { re * re + im * im }
    static func + (a: Complex, b: Complex) -> Complex { Complex(re: a.re + b.re, im: a.im + b.im) }
    static func * (a: Complex, b: Complex) -> Complex { Complex(re: a.re * b.re - a.im * b.im, im: a.re * b.im + a.im * b.re) }
    static func / (a: Complex, b: Complex) -> Complex {
        Complex(re: (a.re * b.re + a.im * b.im) / b.power, im: (a.im * b.re - a.re * b.im) / b.power)
    }
    static func turned(_ size: Double, _ angle: Double) -> Complex { Complex(re: size * cos(angle), im: size * sin(angle)) }
}

private typealias Spectrum = [Complex]
private let hertz = (0..<900).map { 25.0 * Double($0 + 1) }

private func spectrum(_ samples: ArraySlice<Float>, rate: Double = 48_000) -> Spectrum {
    hertz.map { hertz in
        let step = Complex.turned(1, -2 * .pi * hertz / rate)
        var turn = Complex(re: 1), sum = Complex()
        for sample in samples {
            sum.re += Double(sample) * turn.re
            sum.im += Double(sample) * turn.im
            turn = turn * step
        }
        return sum
    }
}

private final class Processor {
    let pointer: OpaquePointer
    var latency: Int { Int(boom_dsp_latency(pointer)) }

    init(full: Bool = true, rate: Double = 48_000, _ change: (inout BoomSound) -> Void = { _ in }) {
        pointer = full ? boom_dsp_create_full(rate)! : boom_dsp_create(rate)!
        var sound = BoomSound()
        sound.params.width = 1
        change(&sound)
        if full { boom_dsp_set_sound(pointer, &sound) } else { boom_dsp_set_params(pointer, &sound.params) }
    }

    deinit { boom_dsp_destroy(pointer) }

    func separate(_ amount: Float, _ degrees: Double = 14) { boom_dsp_set_separation(pointer, amount, Float(degrees)) }

    func process(_ left: [Float], _ right: [Float], block: Int = 480) -> (left: [Float], right: [Float]) {
        var left = left, right = right
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                for start in stride(from: 0, to: l.count, by: block) {
                    _ = boom_dsp_process(
                        pointer, l.baseAddress! + start, r.baseAddress! + start, UInt32(min(block, l.count - start)), false)
                }
            }
        }
        return (left, right)
    }
}

private func impulse(_ count: Int = 4096) -> [Float] { [0.1] + [Float](repeating: 0, count: count - 1) }
private func silence(_ count: Int = 4096) -> [Float] { [Float](repeating: 0, count: count) }

private enum Head {
    /// A loudspeaker 0, 5 ... 50 degrees to the side, at the far ear and at the near one.
    static let recorded: [(far: Spectrum, near: Spectrum)] = (0...10).map { step in
        let processor = Processor(full: false) { $0.params.enabled = true; $0.params.spatial = 1 }
        boom_dsp_set_head_turn(processor.pointer, Float((Double(step) * 5 - 30) * .pi / 180))
        let out = processor.process(impulse(1024), silence(1024))
        return (spectrum(out.right[processor.latency...][..<(processor.latency + 200)]),
                spectrum(out.left[processor.latency...][..<(processor.latency + 200)]))
    }

    /// Between two recordings in size and delay, not sample by sample.
    private static func between(_ a: Spectrum, _ b: Spectrum, _ share: Double) -> Spectrum {
        var last = 0.0
        return zip(a, b).map { a, b in
            let ratio = b / a
            var angle = atan2(ratio.im, ratio.re)
            angle += 2 * .pi * ((last - angle) / (2 * .pi)).rounded()
            last = angle
            return a * .turned(pow(ratio.power, share / 2), angle * share)
        }
    }

    private static func ears(_ degrees: Double) -> (left: Spectrum, right: Spectrum) {
        let place = abs(degrees) / 5, first = Int(place), share = place - Double(first)
        let far = between(recorded[first].far, recorded[first + 1].far, share)
        let near = between(recorded[first].near, recorded[first + 1].near, share)
        return degrees < 0 ? (near, far) : (far, near)
    }

    /// Where the two loudspeakers are heard from. `aside` and `away` in cm.
    static func seated(_ degrees: Double, aside: Double = 0, away: Double = 0) -> [(left: Spectrum, right: Spectrum)] {
        let half = degrees < 13 ? 7.0 : degrees < 15.5 ? 14 : degrees < 18 ? 16 : 20
        let distance = half / tan(degrees * .pi / 180), usual = hypot(half, distance)
        return [-half - aside, half - aside].map { x in
            let way = hypot(x, distance + away), heard = ears(atan2(x, distance + away) * 180 / .pi)
            let travel = hertz.map { Complex.turned(usual / way, -2 * .pi * $0 * (way - usual) / 34_300) }
            return (zip(heard.left, travel).map { $0 * $1 }, zip(heard.right, travel).map { $0 * $1 })
        }
    }

    static func turned(_ left: Double, _ right: Double) -> [(left: Spectrum, right: Spectrum)] { [ears(-left), ears(right)] }
}

/// What the two loudspeakers play for a click on the left.
private struct Played {
    let left: Spectrum, right: Spectrum
    static let plain = Played(left: hertz.map { _ in Complex(re: 0.1) }, right: hertz.map { _ in Complex() })

    init(left: Spectrum, right: Spectrum) { (self.left, self.right) = (left, right) }

    init(separatedFor degrees: Double, rate: Double = 48_000) {
        let processor = Processor(rate: rate)
        processor.separate(1, degrees)
        let out = processor.process(impulse(), silence())
        left = spectrum(out.left[...], rate: rate)
        right = spectrum(out.right[...], rate: rate)
    }

    func heard(_ places: [(left: Spectrum, right: Spectrum)]) -> (near: Spectrum, far: Spectrum) {
        (hertz.indices.map { left[$0] * places[0].left[$0] + right[$0] * places[1].left[$0] },
         hertz.indices.map { left[$0] * places[0].right[$0] + right[$0] * places[1].right[$0] })
    }

    /// How much louder the near ear hears it, in decibels.
    func apart(_ places: [(left: Spectrum, right: Spectrum)], _ range: Range<Double>) -> Double {
        let ears = heard(places)
        return level(ears.near, range) - level(ears.far, range)
    }
}

private func level(_ spectrum: Spectrum, _ range: Range<Double>) -> Double {
    10 * log10(zip(hertz, spectrum).reduce(0) { range.contains($1.0) ? $0 + $1.1.power : $0 })
}

private func octave(_ middle: Double, upTo most: Double = 22_000) -> Range<Double> { middle / 2.0.squareRoot()..<min(middle * 2.0.squareRoot(), most) }

private func tone(_ frames: Int, _ hertz: Double, _ size: Float = 0.3) -> [Float] {
    (0..<frames).map { size * Float(sin(2 * .pi * hertz * Double($0) / 48_000)) }
}

private func noise(_ frames: Int, seed: UInt64) -> [Float] {
    var state = seed
    return (0..<frames).map { _ in
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Float(Int64(bitPattern: state) >> 40) / Float(1 << 23) * 0.4
    }
}

@Suite struct SpeakerSeparationTests {
    // MARK: What the ears hear

    @Test(arguments: [10.0, 11, 14, 15, 16, 19, 20]) func leftIsLeftAndRightIsRight(degrees: Double) {
        let played = Played(separatedFor: degrees), place = Head.seated(degrees)
        #expect(played.apart(place, 400..<3200) > 10)
        #expect(Played.plain.apart(place, 400..<3200) < 5)
        for middle in [125.0, 250, 500, 1000, 2000, 4000, 8000] {
            let range = octave(middle, upTo: 12_000)
            #expect(played.apart(place, range) > Played.plain.apart(place, range) - 0.1, "\(middle) Hz")
        }
    }

    @Test(arguments: [10.0, 11, 14, 15, 16, 19, 20]) func theColourStays(degrees: Double) {
        let played = Played(separatedFor: degrees), place = Head.seated(degrees)
        for middle in [63.0, 125, 250, 500, 1000, 2000, 4000, 8000, 16_000] {
            let change = level(played.heard(place).near, octave(middle)) - level(Played.plain.heard(place).near, octave(middle))
            #expect(change > -1 && change < 4, "\(middle) Hz: \(change) dB")
        }
    }

    @Test(arguments: [11.0, 14, 16, 19]) func itHoldsWhenTheHeadMoves(degrees: Double) {
        let played = Played(separatedFor: degrees)
        for (aside, away) in [(5.0, 0.0), (-5, 0), (0, 10), (0, -10)] {
            let place = Head.seated(degrees, aside: aside, away: away)
            let more = played.apart(place, 400..<1600) - Played.plain.apart(place, 400..<1600)
            #expect(more > 6, "\(aside) cm aside, \(away) cm away: \(more) dB")
        }
        for off in [-3.0, 3] {
            for place in [Head.turned(degrees + off, degrees + off), Head.turned(degrees + off, degrees - off)] {
                for middle in [125.0, 250, 500, 1000, 2000, 4000, 8000] {
                    let range = octave(middle, upTo: 12_000)
                    #expect(played.apart(place, range) > Played.plain.apart(place, range) - 0.15, "\(off) degrees off, \(middle) Hz")
                }
            }
        }
    }

    @Test func aHeadTurnedAwayStillHearsThemApart() {
        #expect(Played(separatedFor: 15).apart(Head.turned(10, 20), 400..<1600) > 6)
    }

    @Test(arguments: [44_100.0, 96_000]) func everyRateSoundsAlike(rate: Double) {
        let usual = Played(separatedFor: 14), other = Played(separatedFor: 14, rate: rate)
        for middle in [250.0, 500, 1000, 2000, 4000, 8000] {
            #expect(abs(level(usual.left, octave(middle)) - level(other.left, octave(middle))) < 0.1)
            #expect(abs(level(usual.right, octave(middle)) - level(other.right, octave(middle))) < 0.5)
        }
        #expect(Processor(rate: rate).latency > 0)
    }

    // MARK: What must not change

    @Test func offEverySampleLeavesAsItCameAndOnTheMiddleDoes() {
        let left = noise(24_000, seed: 1), right = noise(24_000, seed: 2)
        let off = Processor()
        let out = off.process(left, right, block: 471)
        #expect(Array(out.left[off.latency...]) == Array(left[..<(left.count - off.latency)]))
        #expect(Array(out.right[off.latency...]) == Array(right[..<(right.count - off.latency)]))

        let on = Processor()
        on.separate(1)
        #expect(on.latency == off.latency)
        let middle = on.process(left, left)
        #expect(Array(middle.left[on.latency...]) == Array(left[..<(left.count - on.latency)]) && middle.right == middle.left)
        // Where the sides differ, what they share is off by nothing but the last bit of a sample.
        let both = on.process(left.map { $0 / 4 }, right.map { $0 / 4 })
        var error = 0.0, whole = 0.0
        for n in (4096 + on.latency)..<left.count {
            let was = Double(left[n - on.latency] / 4) + Double(right[n - on.latency] / 4)
            error += pow(Double(both.left[n]) + Double(both.right[n]) - was, 2)
            whole += was * was
        }
        #expect(10 * log10(error / whole) < -130)
    }

    @Test func withTheOwnersSoundTheMiddleIsTheSameToTheBit() {
        let middle = noise(48_000, seed: 3)
        let results = [Float(0), 1].map { amount in
            let processor = Processor { $0 = torn_voice_owners_sound(false) }
            processor.separate(amount)
            return processor.process(middle, middle)
        }
        #expect(results[0].left == results[1].left && results[0].right == results[1].right)
    }

    @Test func itRestsBesideCrossfeedAndSpatial() {
        let left = noise(24_000, seed: 4), right = noise(24_000, seed: 5)
        for change in [{ $0.params.crossfeed = 0.5 }, { $0.params.spatial = 1 }] as [(inout BoomSound) -> Void] {
            let results = [Float(0), 1].map { amount in
                let processor = Processor { $0.params.enabled = true; $0.params.limiter = true; change(&$0) }
                processor.separate(amount)
                return processor.process(left, right)
            }
            #expect(results[0].left == results[1].left && results[0].right == results[1].right)
        }
    }

    // MARK: Switching

    @Test(arguments: [32, 480, 4096]) func switchingAndTurningNeverClicks(block: Int) {
        let processor = Processor()
        let steps: [(Float, Double)] = [(0, 14), (1, 14), (0, 14), (1, 14), (1, 30), (1, 8), (0, 8), (1, 19)]
        var out: [Float] = []
        let left = tone(steps.count * 8192, 440), right = [Float](repeating: 0, count: left.count)
        for (index, step) in steps.enumerated() {
            processor.separate(step.0, step.1)
            let range = index * 8192..<(index + 1) * 8192
            let part = processor.process(Array(left[range]), Array(right[range]), block: block)
            out += zip(part.left, part.right).map { $0 - $1 }
        }
        // The curve of a tone that glides stays the tone's own: a click would stand far over it.
        let largest = (4096..<(out.count - 1)).map { abs(out[$0 + 1] - 2 * out[$0] + out[$0 - 1]) }.max() ?? 0
        let own = 2 * 0.3 * Float(1 - cos(2 * Double.pi * 440 / 48_000))
        #expect(largest < own * 2 * 1.1, "\(largest) against \(own)")
    }

    @Test func buffersOfAnySizeGiveTheSameAndNoNumberDoesNotStay() {
        let left = noise(12_000, seed: 6), right = noise(12_000, seed: 7)
        let results = [1, 480, 4096].map { block in
            let processor = Processor()
            processor.separate(1)
            return processor.process(left, right, block: block)
        }
        // Not at the start: a glide goes by the call.
        for result in results.dropFirst() {
            #expect(zip(result.left, results[0].left).allSatisfy { abs($0 - $1) < 1e-5 })
        }
        let processor = Processor()
        processor.separate(.nan, .infinity)
        processor.separate(1, .nan)
        var broken = left
        broken[100] = .nan
        broken[200] = .infinity
        let out = processor.process(broken, right)
        #expect((out.left + out.right).allSatisfy { $0.isFinite && abs($0) < 1.5 })
        #expect(processor.process(silence(9600), silence(9600)).left[4800...].allSatisfy { $0 == 0 })
    }

    // MARK: Level

    @Test func aLoudSongKeepsItsLoudnessAndStaysUnderFullScale() {
        var left = [Float](repeating: 0, count: 8 * 48_000), right = left
        torn_voice_song(&left, &right, UInt32(left.count))
        // Pressed against the ceiling, with wide sides.
        let wide = (left: zip(left, noise(left.count, seed: 8)).map { max(-0.95, min(0.95, $0 + $1 * 0.5)) }, right: right)
        let results = [Float(0), 1].map { amount in
            let processor = Processor { $0 = torn_voice_owners_sound(false) }
            processor.separate(amount)
            let out = processor.process(wide.left, wide.right)
            #expect((out.left + out.right).allSatisfy { abs($0) <= 0.951 })
            return boom_dsp_loudness(processor.pointer).after
        }
        #expect(results[1] > results[0] - 0.1, "\(results)")
    }

    @Test func withEverythingElseOffTheRaisedSidesStayUnderFullScale() {
        let processor = Processor()
        processor.separate(1)
        let out = processor.process(tone(48_000, 500, 0.98), [Float](repeating: 0, count: 48_000))
        #expect((out.left + out.right).allSatisfy { abs($0) <= 0.951 })
        #expect(out.left.contains { abs($0) > 0.8 })
    }
}
