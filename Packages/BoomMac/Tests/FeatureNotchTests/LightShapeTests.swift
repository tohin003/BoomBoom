import BoomDesign
import Foundation
import Testing
@testable import FeatureNotch

/// One moment of music without a hit under way: with drums that have just rested, and without any.
private struct Moment: CustomTestStringConvertible {
    var level: Double, voice: Double, hasDrums: Bool
    var testDescription: String { "level \(level), voice \(voice), \(hasDrums ? "between drums" : "no drums")" }

    static let all = [0.3, 0.6, 0.95].flatMap { level in
        [0.0, 1].flatMap { voice in [true, false].map { Moment(level: level, voice: voice, hasDrums: $0) } }
    }

    func frame(kick: Double = 0) -> LightFrame {
        var frame = LightFrame.dark
        (frame.presence, frame.level, frame.voice, frame.kick) = (1, level, voice, kick)
        frame.tones = frame.tones.map { _ in level }
        return frame
    }

    var flow: LightFlow {
        var flow = LightFlow()
        guard hasDrums else {
            flow.follow(frame(), hover: 0, isCalm: false, elapsed: .infinity)
            return flow
        }
        for picture in 0..<300 {
            flow.follow(frame(kick: picture < 200 && picture % 60 == 0 ? 1 : 0), hover: 0, isCalm: false, elapsed: 1 / 120)
        }
        return flow
    }

    /// The same music, this many seconds after a kick as hard as they come.
    func flow(afterAKick age: Double) -> LightFlow {
        var flow = flow
        flow.follow(frame(kick: 1), hover: 0, isCalm: false, elapsed: 1 / 120)
        for _ in 0..<Int((age * 120).rounded()) { flow.follow(frame(kick: 0.9), hover: 0, isCalm: false, elapsed: 1 / 120) }
        return flow
    }
}

/// The light's shape in the picture the shader draws, for a white cover: the brightest there is.
struct LightShapeTests {
    /// Solid at the notch's edge, nothing at the window's end, and one slope between them: no line, no step, no second hump.
    @Test(arguments: Moment.all) private func isSolidAtTheEdgeAndThinsOutInOneGradient(moment: Moment) throws {
        let picture = try LightPicture(moment.flow)
        let down = stride(from: 0.25, to: 86, by: 0.5).map { picture.opacity(0, 32 + $0) }
        #expect(down[0] >= 0.95)
        #expect(try #require(down.last) < 0.02)
        let losses = zip(down, down.dropFirst()).map { $0 - $1 }
        // The grain is up to a step of the screen's either way.
        #expect(losses.allSatisfy { $0 > -2.0 / 255 })
        for index in losses.indices {
            let near = losses[max(index - 12, 0)...min(index + 12, losses.count - 1)]
            #expect(losses[index] <= max(3 * near.reduce(0, +) / Double(near.count), 0) + 3.0 / 255, "\(Double(index) / 2) pt down")
        }
    }

    /// Straight out from the notch's edge, from the middle of the lower edge round the corner and up its side: the light only
    /// gets thinner.
    @Test(arguments: Moment.all) private func hasNoEars(moment: Moment) throws {
        try expectNoEars(LightPicture(moment.flow), from: 0)
    }

    /// Nor while a strong hit is on its way: its crest leaves the middle, but from the corner on the light only gets thinner.
    @Test(arguments: [0.0, 0.03, 0.06, 0.09, 0.12, 0.2, 0.4]) func aHitPassesTheCornerRound(age: Double) throws {
        try expectNoEars(LightPicture(Moment(level: 0.95, voice: 0.5, hasDrums: true).flow(afterAKick: age)), from: 72)
    }

    private func expectNoEars(_ picture: LightPicture, from first: Double) throws {
        let inner = LightPicture.half - LightPicture.corner, center = 32 - LightPicture.corner
        var places = stride(from: first, to: inner, by: 4).map { (x: $0, y: 32.0, away: (0.0, 1.0)) }
        for angle in stride(from: 0, through: 90, by: 6) {
            let away = (sin(Double(angle) * .pi / 180), cos(Double(angle) * .pi / 180))
            places.append((inner + LightPicture.corner * away.0, center + LightPicture.corner * away.1, away))
        }
        places += stride(from: center, through: 8, by: -4).map { (LightPicture.half, $0, (1, 0)) }
        let lines = places.map { place in
            stride(from: 0.25, to: 84, by: 0.25).map { picture.luminance(place.x + $0 * place.away.0, place.y + $0 * place.away.1) }
        }
        let strongest = try #require(lines.joined().max())
        for level in [0.2, 0.35, 0.5, 0.7, 0.9] where level * strongest > LightPainter.titleLight {
            // As far out as the light is that strong anywhere on the line, so that nothing may come back farther out.
            let thickness = lines.map { line in Double((line.lastIndex { $0 >= level * strongest } ?? -1) + 1) / 4 }
            var least = thickness[0]
            for (index, one) in thickness.enumerated() {
                #expect(one <= least + 0.5, "\(level): \(one) pt after \(least), at \(places[index])")
                least = min(least, one)
            }
        }
    }

    /// Along lines below the notch, from the middle outward: never brighter, and the fall is spread round the corner, less
    /// so close to the edge, where the solid part ends.
    @Test(arguments: Moment.all) private func thinsOutEvenlyToTheSides(moment: Moment) throws {
        let picture = try LightPicture(moment.flow), step = 1.0 / 255
        for below in [2.0, 6, 12, 20] {
            /// Over two points each way, so that the grain does not count.
            func light(_ x: Double) -> Double {
                stride(from: -1.0, through: 1, by: 0.5).map { picture.brightness(x + $0, 32 + below) }.reduce(0, +) / 5
            }
            let line = stride(from: 0.0, through: 200, by: 1).map(light)
            #expect(zip(line, line.dropFirst()).allSatisfy { $1 <= $0 + 1.5 * step }, "\(below) pt below")
            let start = Int(LightPicture.half) - 40, whole = line[start] - line[start + 80]
            for x in start...(start + 75) {
                #expect(line[x] - line[x + 5] <= (below < 12 ? 3.5 : 2.5) * whole * 5 / 80 + step, "\(below) pt below, \(x) pt out")
            }
        }
    }

    /// Beside the notch, below the first points of the screen: titles and icons stay readable, also in the strongest hit.
    @Test(arguments: [0.0, 0.05, 0.1, 0.2, 0.4]) func sparesTheTitles(afterTheKick age: Double) throws {
        let flow = Moment(level: 1, voice: 1, hasDrums: true).flow(afterAKick: age)
        for (picture, y) in [(try LightPicture(flow), 4.5), (try LightPicture(flow, headroom: 3), 4.5), (try LightPicture(flow, hasNotch: false), 7.5)] {
            let first = picture.notchHeight > 0 ? LightPicture.half + 4.5 : 0
            for x in stride(from: first, to: 750, by: 1) {
                for y in stride(from: y, to: 32, by: 1) {
                    #expect(picture.opacity(x, y) <= 0.12)
                    #expect(picture.luminance(x, y) <= LightPainter.titleLight + 0.004)
                    // White on black, and black on white, where the light lies over both alike.
                    #expect((picture.luminance(x, y, over: 1) + 0.05) / (picture.luminance(x, y) + 0.05) >= 4.5)
                }
            }
        }
    }

    /// The light there was before it became one body, under the notch and in the whole picture, on a screen that shows
    /// white at most and on one that shows three times that: measured from its shader at 08bdc42, in the order of
    /// `Moment.all` and of `ages`. It must never look weaker than that.
    private static let before: [(under: Double, whole: Double, brightUnder: Double, brightWhole: Double)] = [
        (0.258, 0.930, 0.262, 0.941),
        (0.457, 1.456, 0.469, 1.481),
        (0.792, 2.443, 0.804, 2.468),
        (1.158, 4.664, 1.189, 4.735),
        (0.421, 1.372, 0.432, 1.393),
        (0.847, 2.519, 0.885, 2.588),
        (1.072, 3.292, 1.098, 3.343),
        (1.604, 6.551, 1.685, 6.722),
        (0.625, 1.943, 0.646, 1.983),
        (1.295, 4.008, 1.383, 4.174),
        (1.335, 4.198, 1.383, 4.289),
        (1.982, 8.267, 2.138, 8.599),
        (1.654, 3.915, 1.780, 4.078),
        (2.154, 4.920, 2.417, 5.277),
        (2.235, 5.569, 2.529, 6.036),
        (2.018, 5.878, 2.238, 6.313),
        (1.839, 5.951, 2.005, 6.329),
        (1.413, 5.697, 1.487, 5.911),
        (1.160, 5.194, 1.201, 5.318),
    ]
    private static let ages = [0.0, 0.03, 0.06, 0.09, 0.12, 0.2, 0.4]

    @Test func isNeverWeakerThanItWas() throws {
        let flows = Moment.all.map(\.flow) + Self.ages.map(Moment(level: 0.95, voice: 0.5, hasDrums: true).flow(afterAKick:))
        #expect(flows.count == Self.before.count)
        for (index, (flow, before)) in zip(flows, Self.before).enumerated() {
            for (headroom, least) in [(Float(1), (before.under, before.whole)), (3, (before.brightUnder, before.brightWhole))] {
                let picture = try LightPicture(flow, headroom: headroom)
                var under = 0.0, whole = 0.0
                for y in stride(from: 0.5, to: 118, by: 1) {
                    for x in stride(from: 0.5, to: 756, by: 2) where x > LightPicture.half || y > 32 {
                        let light = picture.brightness(x, y) / 1000
                        whole += light
                        if x < LightPicture.half { under += light }
                    }
                }
                #expect(under >= least.0, "moment \(index), headroom \(headroom)")
                #expect(whole >= least.1, "moment \(index), headroom \(headroom)")
            }
        }
    }

    /// A strong hit is lighter right at the edge only: from a few points down the light has the cover's own colour.
    @Test(arguments: ages) func aHitKeepsTheCoversColour(age: Double) throws {
        let blue = CoverPalette(colors: [.init(red: 0.08, green: 0.16, blue: 0.78)], shares: [1])
        let picture = try LightPicture(Moment(level: 0.95, voice: 0.5, hasDrums: true).flow(afterAKick: age), cover: blue)
        let pale = stride(from: 0.5, to: 40, by: 0.5).map { Double(picture(0, 32 + $0).x / picture(0, 32 + $0).z) }
        #expect(pale[15...].allSatisfy { $0 <= 0.2 })
        #expect(zip(pale, pale.dropFirst()).allSatisfy { $1 <= $0 + 0.02 })
    }

    /// The cover's colours are laid out by how much of the light lies nearer to the middle: a number everywhere, and all of
    /// it by the end.
    @Test func theColoursShareOutAllOfTheLight() throws {
        let flows = Moment.all.map(\.flow) + Self.ages.map(Moment(level: 0.95, voice: 0.5, hasDrums: true).flow(afterAKick:))
        for flow in flows {
            for notchHeight in [32.0, 0] {
                let seen = LightProfile(flow, halfWidth: 756, middle: 2 * LightPicture.half, notchHeight: notchHeight, intensity: 0.5)
                    .samples.map(\.seen)
                #expect(seen.allSatisfy { $0.isFinite && (0...1).contains($0) })
                #expect(abs(try #require(seen.last) - 1) < 1e-9)
            }
        }
    }

    /// Below the menu bar it goes over into a dark, a grey and a white desktop without an upright side.
    @Test(arguments: ages) func isOneBodyOnEveryDesktop(age: Double) throws {
        let flow = Moment(level: 0.95, voice: 0.5, hasDrums: true).flow(afterAKick: age)
        let blue = CoverPalette(colors: [.init(red: 0.08, green: 0.16, blue: 0.78)], shares: [1])
        for picture in [try LightPicture(flow), try LightPicture(flow, cover: blue)] {
            for desktop in [Float(0), 0.5, 1] {
                for below in [32.0, 44, 56] {
                    let line = stride(from: 0.0, to: 400, by: 1).map {
                        LightPicture.encoded(picture.luminance($0, 32 + below, over: desktop))
                    }
                    for (x, pair) in zip(line, line.dropFirst(5)).enumerated() {
                        #expect(abs(pair.0 - pair.1) <= (desktop == 0 ? 0.065 : 0.05), "\(below) pt below, \(x) pt out, over \(desktop)")
                    }
                }
            }
        }
    }
}
