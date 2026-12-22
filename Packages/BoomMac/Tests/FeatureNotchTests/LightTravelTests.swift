import Foundation
import Testing
@testable import FeatureNotch

/// The light on a 1512 pt screen with a notch, driven picture by picture as the window drives it.
private struct Show {
    static let halfWidth = 756.0, middle = 185.0
    private(set) var flow = LightFlow()
    private(set) var time = 0.0

    /// Glides to a loudness, with nothing else playing.
    init(level: Double, voice: Double = 0, isCalm: Bool = false) {
        for _ in 0..<600 { step(Self.frame(level: level, voice: voice), isCalm: isCalm) }
        time = 0
    }

    mutating func step(_ frame: LightFrame, isCalm: Bool = false, elapsed: Double = 1 / 60) {
        flow.follow(frame, hover: 0, isCalm: isCalm, elapsed: elapsed)
        time += elapsed
    }

    var samples: [LightProfile.Sample] {
        LightProfile(flow, halfWidth: Self.halfWidth, middle: Self.middle, notchHeight: 32, intensity: 1).samples
    }
    var light: [Double] { samples.map { $0.halo + $0.rim } }

    /// The drums are as `LightSignal` gives them: a jump at the hit, then a decay.
    static func frame(level: Double, voice: Double = 0, kicks: [Double] = [], snares: [Double] = [], at time: Double = 0) -> LightFrame {
        func pulse(_ hits: [Double], decay: Double) -> Double {
            hits.map { time >= $0 - 1e-9 ? exp(-(time - $0) / decay) : 0 }.max() ?? 0
        }
        var frame = LightFrame.dark
        (frame.presence, frame.level, frame.voice) = (1, level, voice)
        frame.kick = pulse(kicks, decay: 0.16)
        frame.snare = pulse(snares, decay: 0.12)
        frame.tones = frame.tones.map { _ in level }
        return frame
    }

    /// 0 the middle ... 1 the corner.
    static func way(_ index: Int) -> Double { LightProfile.distance(index, halfWidth: 1) }
}

struct LightTravelTests {
    /// Where a kick shows against the same music without one.
    private func crest(_ with: Show, _ without: Show) -> (index: Int, height: Double) {
        let lift = zip(with.light, without.light).map { $0 - $1 }, height = lift.max() ?? 0
        return (lift.firstIndex(of: height) ?? 0, height)
    }

    @Test(arguments: [0.3, 0.6, 0.95])
    func aKickRunsFromTheNotchToTheCorner(level: Double) {
        // Just after another kick, so that the light at rest is low in both.
        var plain = Show(level: level)
        for picture in 0..<54 { plain.step(Show.frame(level: level, kicks: [0], at: Double(picture) / 60)) }
        var kicked = plain
        var places: [Double] = [], first = 0.0
        for picture in 0...60 {
            let time = Double(picture) / 60
            plain.step(Show.frame(level: level))
            kicked.step(Show.frame(level: level, kicks: [0], at: time))
            let crest = crest(kicked, plain)
            if picture == 0 {
                first = crest.height
                #expect(crest.height > 0.3 * plain.light[0], "seen in the very picture it is heard in")
                #expect(Show.way(crest.index) * Show.halfWidth < Show.middle / 2, "at the notch")
            }
            if crest.height > 0.05 * first { places.append(Show.way(crest.index)) }
            if picture == 21 { #expect(places[21] >= 0.55) }
        }
        #expect(places.count > 30 && places.count < 58, "gone within a second")
        #expect(zip(places, places.dropFirst()).allSatisfy { $1 >= $0 }, "never back")
        #expect(zip(places, places.dropFirst(2)).prefix(32).allSatisfy { $1 > $0 }, "always on its way")
    }

    /// The eye needs the dark between two swells to see them move.
    @Test func twoKicksAreTwoCrestsWithATroughBetween() throws {
        for voice in [0.0, 0.5] {
            var show = Show(level: 0.95, voice: voice)
            for picture in 0...123 {
                let time = Double(picture) / 60
                show.step(Show.frame(level: 0.95, voice: voice, kicks: [0, 0.4, 0.8, 1.2, 1.6, 2], at: time))
            }
            let light = show.light
            // The far one, then the lowest place between it and the near one.
            let outer = try #require((40..<light.count - 1).filter { light[$0] > light[$0 - 1] && light[$0] >= light[$0 + 1] }.max { light[$0] < light[$1] })
            let trough = try #require(light[..<outer].min()), inner = try #require(light[..<40].max())
            #expect(Show.way(outer) > 0.55)
            #expect(trough < 0.65 * min(light[outer], inner), "voice \(voice): \(trough) between \(inner) and \(light[outer])")
        }
    }

    @Test func aSnareStartsAtTheNotchsSidesSmallerNarrowerAndQuicker() {
        let plain = Show(level: 0.6)
        func lift(kicks: [Double], snares: [Double], after: Double) -> [Double] {
            var one = plain, other = plain
            for picture in 0...Int(after * 60) {
                one.step(Show.frame(level: 0.6))
                other.step(Show.frame(level: 0.6, kicks: kicks, snares: snares, at: Double(picture) / 60))
            }
            return zip(other.light, one.light).map { $0 - $1 }
        }
        func place(_ lift: [Double]) -> Double { Show.way(lift.indices.max { lift[$0] < lift[$1] } ?? 0) * Show.halfWidth }
        func width(_ lift: [Double]) -> Double {
            let high = lift.indices.filter { lift[$0] > (lift.max() ?? 0) / 2 }
            return (Show.way(high.last ?? 0) - Show.way(high.first ?? 0)) * Show.halfWidth
        }
        let snare = lift(kicks: [], snares: [0], after: 0), kick = lift(kicks: [0], snares: [], after: 0)
        #expect(abs(place(snare) - Show.middle / 2) < 15)
        #expect((snare.max() ?? 0) < 0.8 * (kick.max() ?? 0))
        let snareLater = lift(kicks: [], snares: [0], after: 0.2), kickLater = lift(kicks: [0], snares: [], after: 0.2)
        #expect(place(snareLater) > 250, "on its way")
        #expect(place(snareLater) > place(kickLater) && width(snareLater) < width(kickLater))
    }

    /// The contour's depth, some way out, while somebody sings syllables, and while nobody does.
    @Test func theVoiceAloneMovesTheContourOutward() throws {
        func depths(voice: Bool) -> [[Double]] {
            var show = Show(level: 0.5)
            return (0..<180).map { picture in
                let time = Double(picture) / 60
                show.step(Show.frame(level: 0.5, voice: voice ? 0.5 + 0.5 * sin(time * 9) : 0))
                return show.samples.map(\.depth)
            }.suffix(90)
        }
        let sung = depths(voice: true), silent = depths(voice: false)
        let places = [40, 55]
        for place in places {
            let row = sung.map { $0[place] }, still = silent.map { $0[place] }
            #expect(try #require(row.max()) > 1.15 * (try #require(row.min())))
            #expect(try #require(still.max()) - (try #require(still.min())) < 0.05, "calm while nobody sings")
        }
        // The outer place does what the inner one did a little before.
        func likeness(_ late: Int) -> Double {
            zip(sung.dropFirst(late), sung).map { later, now in (later[55] - sung[0][55]) * (now[40] - sung[0][40]) }.reduce(0, +)
                / Double(sung.count - late)
        }
        let best = try #require((0..<36).max { likeness($0) < likeness($1) })
        #expect((4...30).contains(best), "\(best) pictures later")
    }

    /// A voice alone at medium loudness: from the notch to half way out, the contour's crests and the troughs behind them.
    @Test(arguments: [true, false]) func theVoicesWavesAreTall(isHeld: Bool) throws {
        var show = Show(level: 0.45)
        var rows: [[Double]] = []
        for picture in 0..<720 {
            let time = Double(picture) / 60
            show.step(Show.frame(level: 0.45, voice: isHeld ? 0.8 : 0.8 * (0.55 + 0.45 * sin(19 * time))))
            if picture >= 120 { rows.append(show.samples.map(\.depth)) }
        }
        for place in (0..<LightProfile.count).filter({ (Show.middle / 2 / Show.halfWidth...0.5).contains(Show.way($0)) }) {
            let row = rows.map { $0[place] }
            var ratios: [Double] = [], crest = row[0], trough = row[0], isFalling = true
            for depth in row.dropFirst() {
                if isFalling {
                    trough = min(trough, depth)
                    if depth > 1.1 * trough { ratios.append(trough / crest); (isFalling, crest) = (false, depth) }
                } else {
                    crest = max(crest, depth)
                    if depth < 0.9 * crest { (isFalling, trough) = (true, depth) }
                }
            }
            #expect(ratios.count > 3)
            #expect(ratios.dropFirst().allSatisfy { $0 < 0.6 }, "at sample \(place): \(ratios.dropFirst())")
        }
    }

    /// Loud music without drums gets the light they would have brought, and gives it back to them.
    @Test func withoutDrumsTheRestRises() {
        func play(perSecond: Int) -> [Double: LightProfile.Sample] {
            var show = Show(level: 0.95), seen: [Double: LightProfile.Sample] = [:]
            for step in 1...(7 * perSecond) {
                let time = Double(step) / Double(perSecond)
                show.step(Show.frame(level: 0.95, kicks: [0.5, 5, 5.5, 6, 6.5], at: time), elapsed: 1 / Double(perSecond))
                for moment in [1.9, 4.4, 5.5, 6.4] where abs(moment - time) < 1e-6 { seen[moment] = show.samples[45] }
            }
            return seen
        }
        let one = play(perSecond: 30), other = play(perSecond: 120)
        #expect(one.count == 4)
        for (moment, sample) in one {
            guard let same = other[moment] else { Issue.record("no picture at \(moment)"); continue }
            #expect(abs(sample.halo - same.halo) < 0.02 && abs(sample.depth - same.depth) < 0.3, "at \(moment)")
        }
        var calm = Show(level: 0.95, isCalm: true)
        calm.step(Show.frame(level: 0.95), isCalm: true)
        #expect((one[4.4]?.halo ?? 0) > 0.98 * calm.samples[45].halo, "as bright as the light that does not move")
        #expect((one[1.9]?.halo ?? 1) < 0.6 * calm.samples[45].halo, "still low 1.4 s after a kick")
        var flow = LightFlow()
        for _ in 0..<300 { flow.follow(Show.frame(level: 1), hover: 0, isCalm: false, elapsed: 1 / 60) }
        #expect(flow.lull == 1)
        for picture in 0..<30 { flow.follow(Show.frame(level: 1, kicks: [0], at: Double(picture) / 60), hover: 0, isCalm: false, elapsed: 1 / 60) }
        #expect(flow.lull <= 0, "half a second after the first hit")
    }

    @Test func reduceMotionMovesNothing() {
        var show = Show(level: 0.7, voice: 0.5, isCalm: true)
        let before = show.samples
        for picture in 0..<60 {
            show.step(Show.frame(level: 0.7, voice: 0.5, kicks: [0, 0.5], snares: [0.25], at: Double(picture) / 60), isCalm: true)
            #expect(zip(show.samples, before).allSatisfy { abs($0.halo - $1.halo) < 1e-3 && abs($0.depth - $1.depth) < 1e-2 && abs($0.rim - $1.rim) < 1e-3 })
        }
        #expect(show.flow.swells.isEmpty)
    }

    /// A full four seconds of drums and singing: between two pictures the light moves, it does not jump.
    @Test func nothingJumpsExceptWhereAHitStarts() throws {
        let kicks = stride(from: 0.1, to: 4, by: 0.5).map { $0 }, snares = kicks.map { $0 + 0.25 }
        var show = Show(level: 0.9), last = show.samples, start = 0.0, dive = 0.0, most = 0.0, deepest = 0.0, furthest = 0.0
        for picture in 1..<480 {
            let time = Double(picture) / 120
            show.step(Show.frame(level: 0.9, voice: 0.5 + 0.5 * sin(time * 15), kicks: kicks, snares: snares, at: time), elapsed: 1 / 120)
            let now = show.samples
            let step = try #require(zip(last, now).map { abs($1.halo + $1.rim - $0.halo - $0.rim) }.max())
            if kicks.contains(where: { abs($0 - time) < 1e-6 }) {
                start = max(start, step)
                dive = max(dive, try #require(zip(last, now).map { $1.depth - $0.depth }.max()))
            } else if !snares.contains(where: { abs($0 - time) < 1e-6 }) {
                most = max(most, step)
                for (one, next) in zip(last, now) {
                    deepest = max(deepest, abs(next.depth - one.depth))
                    furthest = max(furthest, abs(next.seen - one.seen))
                }
            }
            last = now
        }
        #expect(most < start / 2 && deepest < dive && furthest < 0.12)
    }

    @Test func theSamePictureAtAnyRate() {
        func show(perSecond: Int) -> [LightProfile.Sample] {
            var show = Show(level: 0.8, voice: 0.6)
            for step in 1...perSecond {
                let time = Double(step) / Double(perSecond)
                show.step(Show.frame(level: 0.8, voice: 0.6, kicks: [0.1, 0.5, 0.9], snares: [0.3, 0.7], at: time), elapsed: 1 / Double(perSecond))
            }
            return show.samples
        }
        let slow = show(perSecond: 30)
        for rate in [60, 120] {
            for (one, other) in zip(slow, show(perSecond: rate)) {
                #expect(abs(one.halo - other.halo) < 0.02 && abs(one.rim - other.rim) < 0.02 && abs(one.depth - other.depth) < 0.4)
            }
        }
    }

    /// The screen's own rate is for what travels: a hit until it has reached the corner, the voice until it has.
    @Test func onlyWhatTravelsNeedsEveryPicture() {
        var hit = Show(level: 0.8)
        #expect(!hit.flow.isTravelling)
        hit.step(Show.frame(level: 0.8, kicks: [0]), elapsed: 1 / 120)
        #expect(hit.flow.isTravelling)
        for picture in 1...120 { hit.step(Show.frame(level: 0.8, kicks: [0], at: Double(picture) / 120), elapsed: 1 / 120) }
        #expect(!hit.flow.isTravelling)

        var sung = Show(level: 0.8, voice: 0.6)
        #expect(sung.flow.isTravelling)
        for _ in 0..<240 { sung.step(Show.frame(level: 0.8), elapsed: 1 / 120) }
        #expect(!sung.flow.isTravelling)

        var calm = Show(level: 0.8, voice: 0.6, isCalm: true)
        calm.step(Show.frame(level: 0.8, voice: 0.6, kicks: [0]), isCalm: true, elapsed: 1 / 120)
        #expect(!calm.flow.isTravelling)
    }

    @Test func aHitStartsOneSwellAndTheOldestGoesFirst() {
        var flow = LightFlow()
        for picture in 0..<20 {
            flow.follow(Show.frame(level: 1, kicks: [0], at: Double(picture) / 60), hover: 0, isCalm: false, elapsed: 1 / 60)
            #expect(flow.swells.count == 1)
        }
        for hit in 0..<40 {
            var frame = Show.frame(level: 1)
            frame.hat = hit % 2 == 0 ? 1 : 0
            flow.follow(frame, hover: 0, isCalm: false, elapsed: 0.005)
        }
        #expect(flow.swells.count == LightFlow.mostSwells)
        #expect(zip(flow.swells, flow.swells.dropFirst()).allSatisfy { $0.age > $1.age })
        #expect(flow.swells.allSatisfy { $0.drum == .hat }, "the kick was the oldest")
    }
}
