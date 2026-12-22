import Foundation

/// Two sides of sound at 48 kHz.
struct Sound {
    static let rate = 48_000.0
    var left: [Float]
    var right: [Float]

    init(seconds: Double) {
        left = Array(repeating: 0, count: Int(seconds * Self.rate))
        right = left
    }

    init(seconds: Double, _ sample: (Double) -> Float) {
        self.init(seconds: seconds)
        for frame in left.indices { left[frame] = sample(Double(frame) / Self.rate) }
        right = left
    }

    var seconds: Double { Double(left.count) / Self.rate }

    /// The mean power of both sides, in dB, from `start` for `length` seconds.
    func loudness(from start: Double, for length: Double) -> Double {
        let range = Int(start * Self.rate)..<min(Int((start + length) * Self.rate), left.count)
        let power = range.reduce(0.0) { $0 + Double(left[$1] * left[$1] + right[$1] * right[$1]) }
        return 10 * log10(power / Double(2 * range.count) + 1e-12)
    }

    mutating func scale(_ gain: (Double) -> Float) {
        for frame in left.indices {
            let gain = gain(Double(frame) / Self.rate)
            left[frame] *= gain
            right[frame] *= gain
        }
    }

    /// Brings the whole to `level` dB, cutting off what does not fit.
    mutating func bring(to level: Double) {
        let gain = Float(pow(10, (level - loudness(from: 0, for: seconds)) / 20))
        for frame in left.indices {
            left[frame] = min(max(left[frame] * gain, -1), 1)
            right[frame] = min(max(right[frame] * gain, -1), 1)
        }
    }

    /// As a loud master is made: 8 dB into a limiter at full scale that looks 1 ms ahead and lets go over 80 ms.
    mutating func limitHeavily() {
        bring(to: -14)
        let boost = Float(pow(10, 8.0 / 20)), release = Float(1 - exp(-1 / (0.08 * Self.rate)))
        scale { _ in boost }
        let before = self
        var gain: Float = 1
        for frame in left.indices {
            let ahead = min(frame + 48, left.count - 1)
            let peak = max(abs(before.left[ahead]), abs(before.right[ahead]))
            let wanted = peak > 0.98 ? 0.98 / peak : 1
            gain += (wanted - gain) * (wanted < gain ? 0.1 : release)
            left[frame] = min(max(before.left[frame] * gain, -0.98), 0.98)
            right[frame] = min(max(before.right[frame] * gain, -0.98), 0.98)
        }
    }
}

/// The same noise on every run.
struct Noise {
    private var state: UInt64 = 88_172_645_463_325_252

    mutating func next() -> Float {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return Float(Int64(bitPattern: state) >> 40) / Float(1 << 23)
    }
}

/// A song whose drums are known to the sample: a bass line and swelling pads, and over them a kick in the eighths of the
/// bar that `kicks` names, a snare on two and four and a hat on every eighth.
struct MadeUpSong: CustomStringConvertible, Sendable {
    enum Master: Sendable {
        case level(Double)
        case limited
    }

    var bpm: Double
    var kickSlots: [Int]
    var master: Master
    var seconds = 20.0
    var hasDrums = true
    /// The bass and the pads.
    var hasMusic = true

    var description: String { "\(Int(bpm)) bpm, kicks in \(kickSlots), \(master)" }

    struct Made {
        var sound: Sound
        /// The moment of every hit, in seconds.
        var kicks: [Double] = []
        var snares: [Double] = []
        var hats: [Double] = []
    }

    func make() -> Made {
        var made = Made(sound: Sound(seconds: seconds))
        let eighth = 30 / bpm
        if hasMusic { addBassAndPads(to: &made.sound, bar: 8 * eighth) }
        var noise = Noise(), slot = 0
        while hasDrums {
            let time = 0.25 + Double(slot) * eighth
            guard time + 0.5 < seconds else { break }
            if kickSlots.contains(slot % 8) {
                made.kicks.append(time)
                addKick(to: &made.sound, at: time, &noise)
            }
            if slot % 4 == 2 {
                made.snares.append(time)
                addSnare(to: &made.sound, at: time, &noise)
            }
            made.hats.append(time)
            addHat(to: &made.sound, at: time, &noise)
            slot += 1
        }
        switch master {
        case .level(let level): made.sound.bring(to: level)
        case .limited: made.sound.limitHeavily()
        }
        return made
    }

    private func addBassAndPads(to sound: inout Sound, bar: Double) {
        let roots: [Double] = [55, 65.4, 49, 73.4]
        // The bass and two overtones; a chord of three notes, each doubled slightly out of tune, with one overtone.
        let parts: [(times: Double, loud: Double, swells: Bool)] = [(1, 0.22, false), (2, 0.08, false), (3, 0.04, false)]
            + [4.0, 5, 6].flatMap { [($0, 0.03, true), ($0 * 1.004, 0.03, true), ($0 * 2, 0.012, true)] }
        var phases = parts.map { _ in 0.0 }
        for frame in sound.left.indices {
            let time = Double(frame) / Sound.rate, root = roots[Int(time / bar / 2) % 4]
            let swell = 1 + 0.3 * sin(2 * .pi * time / 3.1)
            var sum = 0.0
            for (index, part) in parts.enumerated() {
                phases[index] += root * part.times / Sound.rate
                sum += part.loud * (part.swells ? swell : 1) * sin(2 * .pi * phases[index])
            }
            sound.left[frame] = Float(sum)
            sound.right[frame] = Float(sum)
        }
    }

    private func addKick(to sound: inout Sound, at time: Double, _ noise: inout Noise) {
        var phase = 0.0
        add(to: &sound, at: time, for: 0.25) { since in
            phase += (50 + 110 * exp(-since / 0.025)) / Sound.rate
            let body = 0.62 * exp(-since / 0.09) * min(1, since / 0.001) * sin(2 * .pi * phase)
            return Float(body + 0.15 * exp(-since / 0.003) * Double(noise.next()))
        }
    }

    private func addSnare(to sound: inout Sound, at time: Double, _ noise: inout Noise) {
        var high: Float = 0, last: Float = 0
        add(to: &sound, at: time, for: 0.25) { since in
            let new = noise.next()
            high = 0.8 * (high + new - last)
            last = new
            return Float(0.22 * exp(-since / 0.05) * sin(2 * .pi * 195 * since)) + Float(0.3 * exp(-since / 0.07)) * high
        }
    }

    private func addHat(to sound: inout Sound, at time: Double, _ noise: inout Noise) {
        var once: Float = 0, twice: Float = 0, last: Float = 0
        add(to: &sound, at: time, for: 0.1, leftGain: 1.2, rightGain: 0.8) { since in
            let new = noise.next(), before = once
            once = 0.45 * (once + new - last)
            twice = 0.45 * (twice + once - before)
            last = new
            return Float(0.35 * exp(-since / 0.025)) * twice
        }
    }

    private func add(
        to sound: inout Sound, at time: Double, for length: Double, leftGain: Float = 1, rightGain: Float = 1,
        _ sample: (Double) -> Float
    ) {
        let start = Int(time * Sound.rate)
        for offset in 0..<Int(length * Sound.rate) where start + offset < sound.left.count {
            let value = sample(Double(offset) / Sound.rate)
            sound.left[start + offset] += value * leftGain
            sound.right[start + offset] += value * rightGain
        }
    }
}
