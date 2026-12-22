import Foundation

/// One hit's light on its way along the edge, from the middle out to both corners alike.
struct Swell: Equatable {
    let drum: Drum
    /// 0...1, as hard as the drum was hit.
    let strength: Double
    /// Seconds since it was heard.
    var age = 0.0

    /// Seconds from the notch to the corner.
    var life: Double {
        switch drum {
        case .kick: 0.8
        case .snare: 0.65
        case .hat: 0.6
        }
    }

    /// 0 where it starts ... 1 at the corner: quick at first, then slowing down.
    var way: Double { 1 - pow(max(1 - age / life, 0), 1.6) }
}

/// The song as the light moves with it: the model's numbers, glided so that nothing in the light jumps, and what is under
/// way along the edge. Every step may be of any length: the same picture results.
struct LightFlow: Equatable {
    private(set) var presence = 0.0
    private(set) var level = 0.0
    private(set) var tilt = 0.0
    /// 0...1: the pointer is on the notch.
    private(set) var hover = 0.0
    /// Low to high, each evened out with its neighbours: they make one flowing line, not bars.
    private(set) var tones = [Double](repeating: 0, count: LightFrame.toneCount)
    /// The hits under way, oldest first.
    private(set) var swells: [Swell] = []
    /// How far the light stands in for drums that do not come, up to 1: it waits below 0 while they do.
    private(set) var lull = LightFlow.beating
    /// Reduce Motion: nothing travels.
    private(set) var isCalm = false
    /// Seconds the light has moved for: what runs along the edge without a hit goes by it.
    private(set) var clock = 0.0

    private var voice = 0.0
    /// 0...1: one note is held, rather than syllables sung.
    private var held = 0.0
    /// The voice as it was at the last whole `Self.tick`s of the clock, newest first: it runs outward, so a held note makes
    /// a long wave and syllables short ones.
    private var voices = [Double](repeating: 0, count: 60)
    /// The drums of the last picture: a hit is where one rises.
    private var heard = [Double](repeating: 0, count: Drum.allCases.count)

    static let mostSwells = 12
    private static let beating = -0.4
    private static let tick = 0.025
    /// Seconds the voice takes from the middle to the corners.
    private static let voiceTravel = 1.4

    /// Whether a hit or the voice is on its way along the edge.
    var isTravelling: Bool { !isCalm && (!swells.isEmpty || voices.contains { $0 > 0.02 }) }

    var lows: Double { tones.prefix(6).reduce(0, +) / 6 }
    var highs: Double { tones.suffix(8).reduce(0, +) / 8 }

    /// One step. `isCalm` (Reduce Motion) keeps loudness and voice only, over half a second. `elapsed` may be infinite:
    /// everything is then where it is going.
    mutating func follow(_ frame: LightFrame, hover wanted: Double, isCalm: Bool, elapsed: Double) {
        func glide(_ value: inout Double, to target: Double, rise: Double, fall: Double) {
            value = approach(value, target, rise: isCalm ? 0.5 : rise, fall: isCalm ? 0.5 : fall, elapsed: elapsed)
        }
        self.isCalm = isCalm
        presence = frame.presence
        hover = approach(hover, wanted, rise: 0.09, fall: 0.12, elapsed: elapsed)
        glide(&level, to: frame.level, rise: 0.05, fall: 0.18)
        glide(&tilt, to: isCalm ? 0 : frame.tilt, rise: 0.2, fall: 0.2)
        var even = isCalm ? tones.map { _ in frame.level } : frame.tones
        for _ in 0..<2 {
            even = even.indices.map { index in
                (even[max(index - 1, 0)] + 2 * even[index] + even[min(index + 1, even.count - 1)]) / 4
            }
        }
        for index in tones.indices { glide(&tones[index], to: even[index], rise: 0.04, fall: 0.16) }
        moveSwells(frame, elapsed: elapsed)
        let before = voice
        held = approach(held, abs(frame.voice - before) < 0.25 * frame.voice ? 1 : 0, rise: 0.5, fall: 0.05, elapsed: elapsed)
        glide(&voice, to: frame.voice, rise: 0.03, fall: 0.03)
        moveVoice(from: before, elapsed: elapsed)
    }

    private mutating func moveSwells(_ frame: LightFrame, elapsed: Double) {
        for index in swells.indices { swells[index].age += elapsed }
        swells.removeAll { isCalm || $0.age >= $0.life }
        let drums = [frame.kick, frame.snare, frame.hat]
        for drum in Drum.allCases where !isCalm && drums[drum.rawValue] > heard[drum.rawValue] + 0.03 {
            swells.append(Swell(drum: drum, strength: drums[drum.rawValue]))
        }
        swells.removeFirst(max(swells.count - Self.mostSwells, 0))
        heard = drums
        // 1.5 s after a kick or snare it passes 0 and 2 s later it is 1; the next one brings it back in a third of a second.
        // The hats only light the line on the edge: they do not count.
        let isBeating = swells.contains { $0.drum != .hat }
        lull = isBeating ? max(lull - 3 * elapsed, Self.beating) : min(lull + 0.5 * elapsed, 1)
    }

    private mutating func moveVoice(from before: Double, elapsed: Double) {
        guard !isCalm, elapsed.isFinite else {
            voices = voices.map { _ in voice }
            return
        }
        let start = clock
        clock += elapsed
        for tick in stride(from: (start / Self.tick).rounded(.down) + 1, through: (clock / Self.tick).rounded(.down), by: 1) {
            let time = tick * Self.tick, part = elapsed > 0 ? min(max((time - start) / elapsed, 0), 1) : 1
            voices.removeLast()
            voices.insert((before + (voice - before) * part) * roll(at: time), at: 0)
        }
    }

    /// A held note rolls slowly; syllables are waves by themselves.
    private func roll(at time: Double) -> Double { 1 - 0.4 * held * (1 - sin(2 * .pi * time / 2.2)) }

    /// How strongly the voice sang when what is now this far out (0 the middle ... 1 the corners) left the notch.
    func voice(at out: Double) -> Double {
        let part = (clock / Self.tick).truncatingRemainder(dividingBy: 1)
        let now = isCalm ? voice : voice * roll(at: clock)
        /// So many ticks ago; the last whole one was `part` of a tick ago.
        func sung(_ ago: Double) -> Double {
            let ago = max(ago, 0)
            if ago < part { return now + (voices[0] - now) * ago / part }
            let place = min(ago - part, Double(voices.count - 1)), index = min(Int(place), voices.count - 2)
            return voices[index] + (voices[index + 1] - voices[index]) * (place - Double(index))
        }
        // Rounded over a few ticks: the waves are soft, not pointed.
        let ago = out * Self.voiceTravel / Self.tick
        return (sung(ago - 1.5) + 2 * sung(ago) + sung(ago + 1.5)) / 4
    }
}

/// What the intensity setting (0...1) does: a dim light close to the edge at 0, about half the light at the default
/// 0.6, all of it at 1.
enum LightStrength {
    static func gain(_ intensity: Double) -> Double { 0.16 + 0.84 * pow(intensity, 1.4) }
    static func spread(_ intensity: Double) -> Double { 0.62 + 0.38 * intensity }
}

/// The light's shape at one moment, from the middle of the screen's edge out to a corner: alike on both sides. This is
/// where the song becomes light; the shader only draws it.
struct LightProfile {
    struct Sample: Equatable {
        /// How bright the halo is where it touches the edge.
        var halo: Double
        /// How deep it hangs, in points.
        var depth: Double
        /// How bright the fine line on the edge is.
        var rim: Double
        /// How much of the light that is seen lies nearer to the middle, 0...1: the colours go by this.
        var seen: Double
    }
    private(set) var samples: [Sample] = []

    static let count = 96
    /// How the halo runs from the notch's lower edge up to the screen's edge: over about this many points beside it.
    static let drapeWidth = 110.0
    static let drapePower = 1.7
    /// The samples lie closer together near the middle, where the light changes most.
    static func distance(_ index: Int, halfWidth: Double) -> Double {
        halfWidth * pow(Double(index) / Double(count - 1), 1.5)
    }

    /// The light between the swells. While they run it lies well under their crests, or nobody would see them move; without
    /// drums, and with Reduce Motion, it shows the loudness by itself.
    private struct Rest {
        /// Its brightness, that of the line on the edge, how far loudness takes it, how much the highs add, its depth.
        var body: Double, line: Double, reach: Double, highs: Double, deep: Double
        static let moving = Rest(body: 0.42, line: 0, reach: 0.2, highs: 0.3, deep: 5.5)
        static let still = Rest(body: 1.05, line: 0.75, reach: 0.55, highs: 1.1, deep: 12)

        /// From this (0) to the other (1), without a corner.
        func toward(_ other: Rest, _ part: Double) -> Rest {
            let part = min(max(part, 0), 1), smooth = part * part * (3 - 2 * part)
            func mix(_ value: KeyPath<Rest, Double>) -> Double { self[keyPath: value] + (other[keyPath: value] - self[keyPath: value]) * smooth }
            return Rest(body: mix(\.body), line: mix(\.line), reach: mix(\.reach), highs: mix(\.highs), deep: mix(\.deep))
        }
    }

    init(_ flow: LightFlow, halfWidth: Double, middle: Double, notchHeight: Double, intensity: Double) {
        let hasNotch = notchHeight > 0
        let gain = LightStrength.gain(intensity) * flow.presence, spread = LightStrength.spread(intensity)
        let rest = flow.isCalm ? Rest.still : .moving.toward(.still, flow.lull)
        // Without a notch there is no black shape for the light to stand out from: it hangs a little deeper.
        let hang = spread * (hasNotch ? 1 : 1.35)
        let body = 0.05 + rest.body * pow(flow.level, 1.15)
        let line = 0.34 + rest.line * flow.level
        let loud = 0.15 + 0.85 * flow.level
        let mean = flow.tones.reduce(0, +) / Double(flow.tones.count)
        let runs = flow.swells.map { Run($0, halfWidth: halfWidth, middle: middle) }
        var total = 0.0
        for index in 0..<Self.count {
            let x = Self.distance(index, halfWidth: halfWidth)
            // How far out, 0 at the middle part ... 1 at the corner, starting softly.
            let out = Self.soft(x - middle / 2) / Self.soft(halfWidth - middle / 2)
            let end = pow(max(1 - out * out * out, 0), 2.4)
            // The voice stretches the light along the edge as it passes, and hangs it deeper.
            let voice = flow.voice(at: out)
            let stretch = min(0.12 + rest.reach * flow.level * flow.level + 0.38 * voice, 1) * spread
            let fall = 7.5 * pow(1 - stretch, 1.6) + 0.4
            // How much this tone stands out from its fellows, not how loud it is: that is `level`.
            let wave = 1 + 0.55 * (Self.tone(flow.tones, at: out) - mean)
            // Swells that meet melt into one: together they never pass a full one.
            var unlit = 1.0, glint = 0.0, carried = 0.0
            for run in runs {
                let here = run.light(at: x)
                if run.drum == .hat { glint += here } else {
                    unlit *= 1 - here
                    carried = max(carried, run.color(at: x))
                }
            }
            let swell = (1 - unlit) * loud
            let shimmer = flow.isCalm ? 1 : 1 + 0.4 * sin(2 * .pi * (2.3 * out - 0.7 * flow.clock))
                + 0.25 * sin(2 * .pi * (3.7 * out - 1.3 * flow.clock))
            let near = flow.hover * exp(-14 * out) * LightStrength.gain(intensity)
            let calm = body * exp(-fall * out) * wave
            let slope = 0.26 + 0.74 * pow(1 - out, 2.2)
            let edge = exp(-0.8 * fall * out)
                * (line + flow.highs * (0.25 + rest.highs * min(1, 2.2 * out)) * shimmer)
            // The swells fade by themselves on their way; this only sees to the last few points.
            let far = pow(end, 0.6)
            var sample = Sample(
                halo: gain * (end * calm + far * 2 * swell) + 0.45 * near,
                depth: hang * (slope * (5 + rest.deep * (flow.level + flow.lows) / 2) * (0.85 + 0.15 * wave)
                    + hypot(flow.isCalm ? 0 : 28 * voice * (1 - 0.7 * out), 18 * swell * (1 - 0.6 * out))) + 3 * near,
                rim: gain * (end * edge + far * (1.5 * swell + 0.6 * glint * loud)) + 0.7 * near,
                seen: 0)
            let width = x - (index > 0 ? Self.distance(index - 1, halfWidth: halfWidth) : 0)
            // The colours lie by the light as it is over a second or two, not by the swell of this moment: a hit would
            // push them all outward at once.
            var usual = sample
            if !flow.isCalm {
                let passing = far * loud * 0.22 * exp(-1.2 * out)
                (usual.halo, usual.rim) = (gain * (end * calm + 2 * passing), gain * (end * edge + 1.5 * passing))
            }
            total += width * Self.light(usual, at: x, half: middle / 2, notchHeight: notchHeight)
            // A swell brings the colour it started with to those it passes.
            sample.seen = total * (1 - 0.4 * carried * (1 - out) * (1 - out))
            samples.append(sample)
        }
        if total > 0 { for index in samples.indices { samples[index].seen /= total } }
    }

    /// A swell as it lies on the edge at one moment, in points.
    private struct Run {
        let drum: Drum
        private let hit: Double, crest: Double, width: Double, behind: Double, strength: Double

        init(_ swell: Swell, halfWidth: Double, middle: Double) {
            drum = swell.drum
            hit = swell.strength
            // The kick starts under the notch, the snare at its sides, the hat a little way out.
            let (start, narrow, wider, most) = switch swell.drum {
            case .kick: (0.0, 80.0, 0.17, 1.0)
            case .snare: (middle / 2, 42, 0.1, 0.6)
            case .hat: (middle / 2 + 0.12 * halfWidth, 60, 0.1, 0.6)
            }
            crest = start + (halfWidth - start) * swell.way
            width = narrow + wider * crest
            // Just after it has left, the light under the notch is still full: no hole opens there.
            behind = width * (1.3 + 0.8 * exp(-pow(crest / 250, 2)))
            // Half of it at once, all of it three pictures later: it blooms, it does not flash.
            strength = most * swell.strength * (1 - pow(swell.way, 5)) * (0.5 + 0.5 * min(swell.age / 0.05, 1))
        }

        func light(at x: Double) -> Double { strength * shape(at: x) }
        /// How far its own colour goes over what it passes, 0...1.
        func color(at x: Double) -> Double { hit * shape(at: x) }

        /// 1 at the crest; steeper ahead of it than behind.
        private func shape(at x: Double) -> Double {
            let away = (x - crest) / (x > crest ? width : behind)
            return exp(-away * away)
        }
    }

    /// A ramp from 0 that begins without a corner, about `x` once it is past a few points.
    private static func soft(_ x: Double) -> Double {
        let width = 16.0
        return width * log(1 + exp(x / width))
    }

    /// Bass next to the middle, treble toward the corners, where the light is too faint for more.
    private static func tone(_ tones: [Double], at out: Double) -> Double {
        let place = min(out / 0.8, 1) * Double(tones.count - 1), index = min(Int(place), tones.count - 2)
        let part = place - Double(index), smooth = part * part * (3 - 2 * part)
        return tones[index] + (tones[index + 1] - tones[index]) * smooth
    }

    /// About how much light one column of the picture holds, `x` points from the middle: as the shader draws it, summed
    /// down, for a colour of middling brightness. Where it is solid, more of it only makes the solid part deeper.
    private static func light(_ sample: Sample, at x: Double, half: Double, notchHeight: Double) -> Double {
        func solid(_ light: Double) -> Double { log(1 + 1.6 * light) }
        let beside = max(x - half, 0), drape = exp(-pow(beside / drapeWidth, drapePower))
        // How much of the column has the light's full strength, and how much keeps to what the titles bear.
        let inside = x - half + 8, along = 0.5 * (inside - (inside * inside + 700).squareRoot())
        let full = notchHeight > 0 && beside == 0 ? min(exp(5.8 - 1.1 * max(along + 52, 0).squareRoot()), 1) : 0
        let strength = 8 * sample.rim + 2 * sample.halo, core = 1.5 * strength / (1 + 0.4 * strength).squareRoot()
        let most = 0.8 * LightPainter.titleLight / 0.35
        let spared = 1.31 * sample.depth * most * asinh(sample.halo / most)
            + (beside > 0 ? notchHeight * drape * sample.halo / hypot(1, sample.halo / most) : 0)
            + (notchHeight > 0 ? 0.8 : 2.8) * solid(core * (0.25 + 0.4 * drape))
        return full * ((2.4 + 4 * sample.depth / (sample.depth + 15)) * solid(core) + 1.31 * sample.depth * solid(2.4 * sample.halo))
            + (1 - full) * spared
    }
}
