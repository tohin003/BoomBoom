@testable import BoomPlayer
import CoreGraphics
import Foundation
@testable import FeaturePlayer
import Testing

/// Where things stand on the equaliser's graph, and what a press there means.
struct SoundGraphTests {
    private let sizes = [CGSize(width: 860, height: 270), CGSize(width: 343, height: 170)]

    @Test func aFrequencyComesBackFromItsPlace() {
        for size in sizes {
            let scale = GraphScale(size: size)
            for frequency in [20, 32, 440, 1000, 16_000, 20_000.0] {
                #expect(abs(scale.frequency(scale.x(frequency)) / frequency - 1) < 1e-6)
            }
            #expect(scale.x(20) == scale.plot.minX)
            #expect(abs(scale.x(20_000) - scale.plot.maxX) < 0.001)
            #expect(scale.frequency(-50) == 20)
            #expect(abs(scale.frequency(size.width + 50) - 20_000) < 0.001)
        }
    }

    @Test func aGainComesBackFromItsPlaceOnEveryScale() {
        for size in sizes {
            for range in GraphScale.ranges {
                let scale = GraphScale(size: size, range: range)
                for gain in [-range, -2.5, 0, 1, range] { #expect(abs(scale.decibels(scale.y(gain)) - gain) < 1e-6) }
                #expect(scale.y(range) < scale.y(-range))
                #expect(abs(scale.y(range) - scale.plot.minY) < 0.001)
                #expect(scale.y(100) >= 0)
                #expect(scale.y(-.infinity) <= size.height)
            }
        }
    }

    @Test func theScaleIsTheSmallestThatHoldsTheCurve() {
        #expect(GraphScale.range(holding: [0, 0], knobs: [0]) == 6)
        #expect(GraphScale.range(holding: [6.1, -3], knobs: [6]) == 6)
        #expect(GraphScale.range(holding: [2, -7], knobs: [0]) == 12)
        #expect(GraphScale.range(holding: [3, 1], knobs: [-9]) == 12)
        #expect(GraphScale.range(holding: [12.5], knobs: []) == 18)
        #expect(GraphScale.range(holding: [24], knobs: []) == 18)
        // A notch goes down without end; the scale stays with the rest.
        #expect(GraphScale.range(holding: [2, -90], knobs: [0, 2], isEndless: true) == 6)
    }

    @Test func aPressFindsTheNearestPointWithinReach() {
        let scale = GraphScale(size: sizes[0])
        let points = [
            EqualizerPoint(frequency: 1000, gain: 3), EqualizerPoint(frequency: 1100, gain: 3),
            EqualizerPoint(kind: .lowCut, frequency: 40, gain: 5),
        ]
        let second = scale.place(of: points[1])
        #expect(scale.point(at: CGPoint(x: second.x + 6, y: second.y), among: points, reach: 26)?.id == points[1].id)
        #expect(scale.point(at: CGPoint(x: second.x - 9, y: second.y), among: points, reach: 26)?.id == points[0].id)
        #expect(scale.point(at: CGPoint(x: second.x, y: second.y + 40), among: points, reach: 26) == nil)
        // A cut has no gain: its knob stands on the zero line.
        #expect(scale.place(of: points[2]).y == scale.y(0))
    }

    @Test func aPressBetweenTheFadersTakesTheNearerOne() {
        let scale = GraphScale(size: sizes[1])
        for band in EqualizerStore.bands {
            #expect(scale.band(at: scale.x(band.frequency) + 5) == band.id)
            #expect(scale.band(at: scale.x(band.frequency) - 5) == band.id)
        }
        #expect(scale.band(at: -20) == 0)
        #expect(scale.band(at: 999) == 9)
    }

    /// The curve is drawn from `frequencies`; the knobs stand at their bands' own gains. The two must meet.
    @Test func theCurvePassesThroughEveryKnob() throws {
        var settings = SoundSettings()
        settings.isEnabled = true
        settings.gains = [6, -4, 3, 0, -8, 12, -12, 5, 1, -3]
        let scale = GraphScale(size: sizes[0], range: 12)
        let curve = settings.response(at: GraphScale.frequencies)
        for band in EqualizerStore.bands {
            let after = try #require(GraphScale.frequencies.firstIndex { $0 >= band.frequency })
            let (left, right) = (GraphScale.frequencies[after - 1], GraphScale.frequencies[after])
            let part = log(band.frequency / left) / log(right / left)
            let drawn = curve[after - 1] + (curve[after] - curve[after - 1]) * part
            #expect(abs(scale.y(drawn) - scale.y(Double(settings.gains[band.id]))) < 1)
        }
    }

    @Test func figuresReadAsAListenerWouldSayThem() {
        #expect(SoundText.hertz(1234) == "1.23 kHz")
        #expect(SoundText.hertz(999.7) == "1 kHz")
        #expect(SoundText.hertz(98.44) == "98 Hz")
        #expect(SoundText.hertz(16_000) == "16 kHz")
        #expect(SoundText.gain(-2) == "−2.0")
        #expect(SoundText.gain(-0.04) == "0.0")
        #expect(SoundText.spokenDecibels(3) == "plus 3 decibels")
        #expect(LoudnessReading.words(gain: 5.24) == "The amplifier adds 5.2 dB")
        #expect(LoudnessReading.words(gain: -0.02) == "The amplifier adds nothing")
        #expect(LoudnessReading.words(gain: -0.31) == "0.3 dB taken off to stay clean")
    }

    @Test func aDotIsNamedByWhereItIs() {
        #expect([30, 68, 130, 743, 4428, 9000].map { SoundText.region($0).lowercased() }
            == ["deep bass", "bass", "warmth", "voice", "clarity", "sparkle"])
    }

    /// Every built-in sound on the window's graph and on the smallest iPhone's: no name on another, on a dot, on the figures
    /// or past the edge, and the five handles always have theirs.
    @Test func namesKeepClearOfEachOther() {
        var settings = SoundSettings()
        settings.isEnabled = true
        settings.mode = .parametric
        for size in sizes {
            for preset in EqualizerStore.builtInPresets {
                settings.gains = preset.gains
                settings.workOutPoints()
                let points = settings.points, curve = settings.response(at: GraphScale.frequencies)
                let scale = GraphScale(size: size, range: GraphScale.range(holding: curve, knobs: points.map { Double($0.gain) }))
                let dots = points.map { scale.place(of: $0) }, names = points.map { _ in CGSize(width: 40, height: 13) }
                let bounds = CGRect(x: scale.plot.minX, y: 0, width: scale.plot.width + 10, height: scale.plot.maxY + 6)
                let figure = CGRect(x: dots[2].x - 50, y: dots[2].y - 32, width: 100, height: 18)
                let places = DotNames.places(dots: dots, sizes: names, radius: 10, first: 2, within: bounds, taken: [figure]) { x in
                    scale.y(curve[min(max(Int((x - scale.plot.minX) / scale.plot.width * 479), 0), 479)])
                }
                let frames = places.compactMap { $0.map { CGRect(x: $0.x - 20, y: $0.y - 6.5, width: 40, height: 13) } }
                #expect(places.prefix(5).allSatisfy { $0 != nil }, "\(preset.name) \(size)")
                for (index, frame) in frames.enumerated() {
                    #expect(bounds.contains(frame) && !frame.intersects(figure))
                    #expect(!dots.contains { frame.intersects(CGRect(x: $0.x - 9, y: $0.y - 9, width: 18, height: 18)) })
                    #expect(!frames.dropFirst(index + 1).contains { $0.intersects(frame) }, "\(preset.name) \(size)")
                }
            }
        }
    }
}
