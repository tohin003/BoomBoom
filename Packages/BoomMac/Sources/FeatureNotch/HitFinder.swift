import BoomPlayer
import Foundation

/// The drums the light answers: a kick; a snare or a clap; a hi-hat or a cymbal.
enum Drum: Int, CaseIterable, Sendable {
    case kick, snare, hat
}

/// One drum hit: where in its stream it starts (in hops), and how hard it is among its neighbours, 0...1.
struct Hit: Equatable, Sendable {
    var drum: Drum
    var place: Double
    var strength: Double
}

/// Finds the drum hits in a run of measured sound. A hit begins with an attack: several bands jump up within a hop or
/// two, which a held note, a swell, a glide or two bass notes beating against each other never do. Which drums an attack
/// holds is weighed from what each band does there, against the seconds around it: the sound is read before it is heard,
/// so both sides are known.
struct HitFinder {
    /// The weights of `evidence(at:)` for each drum, and what must be reached. Fitted (a logistic regression) to the
    /// drum parts of GarageBand's Drummer loops, which carry their own notes, bare and under other instruments and a
    /// limiter, and to made-up songs; loops and tempos left out of the fit came out as well as those in it.
    private static let weights: [[Float]] = [
        [-9.8, 8.1, 7.7, -0.7, 0.7, 1.1, 0.9, -0.9, 2.4],
        [-0.3, 0.5, 0.7, 4.9, 0.5, -2.2, 1.2, 2.3, 0.7],
        [-1.4, -1.0, 0.2, -2.8, 3.1, 0.0, -0.2, 0.3, 3.3],
    ]
    private static let needed: [Float] = [9.2, 6.3, 5.9]

    /// Hops on either side that make up the surroundings a hop is measured against.
    static let surroundings = 200
    /// Hops that must follow a hop before anything can be said of it.
    static let least = 24
    /// Hops at the start of a run in which its own beginning, in the middle of the music, would look like an attack.
    private static let settling = 14
    /// An attack is the sharpest this many hops either way.
    private static let apart = 6

    private var low: Band
    private var body: Band
    private var crack: Band
    private var top: Band
    /// 73 to 173 Hz, between `low` and `body`: where a kick's tone starts its fall.
    private var thump: Band
    /// The next hop to judge.
    private var next: Int

    /// The powers of one band, hop by hop, with running sums so that any stretch's mean is one subtraction.
    private struct Band {
        var first: Int
        var powers: [Float] = []
        private var sums: [Double] = [0]

        init(first: Int) { self.first = first }

        var end: Int { first + powers.count }
        subscript(hop: Int) -> Float { powers[hop - first] }

        mutating func append(_ power: Float) {
            powers.append(power)
            sums.append(sums[sums.count - 1] + Double(power))
        }

        mutating func forget(before hop: Int) {
            let count = min(hop - first, powers.count)
            guard count > 0 else { return }
            powers.removeFirst(count)
            sums.removeFirst(count)
            first += count
        }

        /// The mean over the hops of `range` that are there.
        func mean(_ range: Range<Int>) -> Float {
            let from = max(range.lowerBound, first) - first, to = min(range.upperBound, end) - first
            return to > from ? Float((sums[to] - sums[from]) / Double(to - from)) : 0
        }

        /// The usual power around a hop.
        func usual(_ hop: Int) -> Float { mean(hop - surroundings..<hop + surroundings) }
        /// How much power a hop brings that was not there just before.
        func gain(_ hop: Int) -> Float { max(0, mean(hop..<hop + 8) - mean(hop - 6..<hop - 1)) }

        /// `gain(hop)` against the largest of the last two seconds and the next one, 0...1.
        func share(_ hop: Int) -> Float {
            var largest: Float = 1e-9
            for other in max(first + settling, hop - 2 * surroundings)..<min(hop + surroundings, end - 8) {
                largest = max(largest, gain(other))
            }
            return min(1, gain(hop) / largest)
        }
    }

    /// For a run whose first hop has this number.
    init(first: Int) {
        low = Band(first: first)
        body = Band(first: first)
        crack = Band(first: first)
        top = Band(first: first)
        thump = Band(first: first)
        next = first + Self.settling
    }

    mutating func append(_ hops: [SoundHop]) {
        for hop in hops {
            low.append(hop.low)
            body.append(hop.body)
            crack.append(hop.crack)
            top.append(hop.top)
            thump.append(hop.bars[1])
        }
    }

    /// The hits among the hops not judged yet. A hop is judged once all its surroundings are there, or, with less, when it
    /// comes before `urgent`: it is about to be heard.
    mutating func judge(urgent: Int) -> [Hit] {
        let limit = min(max(low.end - Self.surroundings - 8, urgent), low.end - Self.least)
        var hits: [Hit] = []
        while next < limit {
            if isAttack(next) { hits += drums(at: next) }
            next += 1
        }
        let old = next - 2 * Self.surroundings - 2 * Self.settling
        // Now and then, as it moves everything kept.
        if old > low.first + 200 {
            low.forget(before: old)
            body.forget(before: old)
            crack.forget(before: old)
            top.forget(before: old)
            thump.forget(before: old)
        }
        return hits
    }

    /// How far the bands together jump up at a hop, in powers of ten.
    private func attack(_ hop: Int) -> Float {
        func jump(_ band: Band, _ now: Float) -> Float {
            let little = 0.02 * band.usual(hop) + 1e-8
            return max(0, log10((now + little) / (band.mean(hop - 5..<hop - 1) + little)))
        }
        return jump(low, max(low[hop], low.mean(hop..<hop + 4))) + jump(body, body[hop]) + jump(crack, crack[hop])
            + jump(top, top[hop])
    }

    private func isAttack(_ hop: Int) -> Bool {
        let here = attack(hop)
        guard here > 0.25 else { return false }
        return (1...Self.apart).allSatisfy { attack(hop - $0) < here && attack(hop + $0) <= here }
    }

    /// What the bands say about an attack, each a power of ten held within a range.
    func evidence(at hop: Int) -> [Float] {
        func log(_ value: Float, _ range: ClosedRange<Float>) -> Float {
            min(max(log10(value), range.lowerBound), range.upperBound)
        }
        func little(_ band: Band) -> Float { 0.02 * band.usual(hop) + 1e-8 }
        func level(_ band: Band, _ power: Float) -> Float {
            log((power + little(band)) / (band.usual(hop) + 1e-8), -1.5...0.8)
        }
        let before = low.mean(hop - 6..<hop - 1) + little(low)
        // What follows belongs to this attack only until a sharper one.
        let here = attack(hop)
        let next = (hop + Self.apart + 1..<hop + 20).first { attack($0) > here } ?? hop + 20
        // A kick's tone may first cancel out a bass note it lands on: its loudest moment counts too.
        let bloom = (hop..<min(hop + 14, next)).map { low.mean($0..<min($0 + 6, next)) }.max() ?? 0
        let thumping = (hop..<min(hop + 8, next)).map { thump.mean($0..<min($0 + 4, next)) }.max() ?? 0
        return [
            log((low.mean(hop..<min(hop + 8, next)) + little(low)) / before, -0.3...1),
            log((bloom + little(low)) / before, -0.3...1),
            level(thump, thumping),
            level(crack, crack.mean(hop..<hop + 8)),
            level(top, top.mean(hop..<hop + 8)),
            log(low.share(hop) + 0.001, -2...0),
            log(body.share(hop) + 0.001, -2...0),
            log(top.share(hop) + 0.001, -2...0),
            min(3, here),
        ]
    }

    private func drums(at hop: Int) -> [Hit] {
        let evidence = evidence(at: hop)
        return Drum.allCases.compactMap { drum in
            let sum = zip(Self.weights[drum.rawValue], evidence).reduce(0) { $0 + $1.0 * $1.1 }
            let certainty = sum - Self.needed[drum.rawValue]
            guard certainty > 0 else { return nil }
            let share = switch drum {
            case .kick: max(low.share(hop), body.share(hop))
            case .snare: max(body.share(hop), crack.share(hop))
            case .hat: top.share(hop)
            }
            // The hardest hits around give 1, soft or doubtful ones less.
            let strength = (0.4 + 0.6 * share.squareRoot()) * min(1, 0.6 + 0.2 * certainty)
            // The jump shows in the hop after the one it starts in as often as not.
            return Hit(drum: drum, place: Double(hop) - 0.5, strength: Double(strength))
        }
    }
}
