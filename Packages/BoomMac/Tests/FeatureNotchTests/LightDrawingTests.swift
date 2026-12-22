import BoomDesign
import CoreGraphics
import Foundation
import Testing
@testable import FeatureNotch

private func frame(
    level: Double, voice: Double = 0, kick: Double = 0, snare: Double = 0, hat: Double = 0, tones: Double? = nil
) -> LightFrame {
    var frame = LightFrame.dark
    (frame.presence, frame.level, frame.voice, frame.kick, frame.snare, frame.hat) = (1, level, voice, kick, snare, hat)
    frame.tones = Array(repeating: tones ?? level, count: LightFrame.toneCount)
    return frame
}

/// The light once everything has glided to `frame`, and a hit in it has bloomed.
private func light(_ frame: LightFrame, isCalm: Bool = false, width: Double = 1512, hasNotch: Bool = true) -> [LightProfile.Sample] {
    var flow = LightFlow()
    flow.follow(frame, hover: 0, isCalm: isCalm, elapsed: .infinity)
    if frame.kick + frame.snare + frame.hat > 0 { flow.follow(frame, hover: 0, isCalm: isCalm, elapsed: 0.05) }
    return LightProfile(flow, halfWidth: width / 2, middle: 185, notchHeight: hasNotch ? 32 : 0, intensity: 1).samples
}

struct LightProfileTests {
    @Test(arguments: [1024.0, 1512, 3840], [true, false])
    func fallsToNothingAtTheCorner(width: Double, hasNotch: Bool) throws {
        for (level, voice) in [(0.0, 0.0), (0.3, 0), (0.45, 0.9), (1, 1)] {
            let samples = light(frame(level: level, voice: voice, snare: 0), width: width, hasNotch: hasNotch)
            #expect(zip(samples, samples.dropFirst()).allSatisfy { $1.halo <= $0.halo && $1.depth <= $0.depth })
            let peak = try #require(samples.map { $0.halo + $0.rim }.max())
            for (index, sample) in samples.enumerated()
                where LightProfile.distance(index, halfWidth: width / 2) > width / 2 - 20 {
                #expect(sample.halo + sample.rim < 0.01 * peak)
            }
        }
    }

    /// Each part of the music moves its own thing.
    @Test func eachPartOfTheMusicShows() {
        let plain = light(frame(level: 0.5)), outer = LightProfile.count * 7 / 10
        #expect(light(frame(level: 0.8))[0].halo > 1.4 * plain[0].halo)
        #expect(light(frame(level: 0.5, voice: 1))[outer].halo > 1.8 * plain[outer].halo, "a voice stretches it")
        #expect(abs(light(frame(level: 0.5, voice: 1))[0].halo - plain[0].halo) < 0.01, "and makes it no brighter")
        #expect(light(frame(level: 0.5, kick: 1))[0].depth > 1.2 * plain[0].depth)
        #expect(zip(light(frame(level: 0.5, hat: 1)), plain).contains { $0.rim > 1.1 * $1.rim && $0.halo == $1.halo })
        var bass = frame(level: 0.5), treble = bass
        for index in bass.tones.indices {
            bass.tones[index] = index < 8 ? 1 : 0.2
            treble.tones[index] = index > 15 ? 1 : 0.2
        }
        #expect(light(bass)[20].halo > light(treble)[20].halo)
        #expect(light(bass)[outer + 10].halo < light(treble)[outer + 10].halo)
    }

    /// A swell, not a flash: it lifts one place of a light that is there all the time, and two at once are no brighter than
    /// a full one.
    @Test func drumsAreBoundedAndBrighterThanTheLightAtRest() {
        let plain = light(frame(level: 0.9)), kick = light(frame(level: 0.9, kick: 1)), all = light(frame(level: 0.9, kick: 1, snare: 1))
        #expect(kick[0].halo > 1.5 * plain[0].halo)
        #expect(all.allSatisfy { $0.halo <= 3.2 && $0.depth <= 45 })
        #expect(plain[0].rim > 0.3)
    }

    @Test func silenceKeepsAThinRim() {
        let samples = light(frame(level: 0))
        #expect(samples[0].rim > 0.2 && samples[0].halo < 0.1)
        #expect(light(LightFrame.dark)[0].rim == 0, "and nothing while no music plays")
    }

    @Test func reduceMotionLeavesTheDrumsOut() {
        #expect(light(frame(level: 0.6, kick: 1, snare: 1, hat: 1), isCalm: true) == light(frame(level: 0.6), isCalm: true))
    }
}

struct LightStripTests {
    private let cover = CoverPalette(
        colors: [.init(red: 1, green: 0, blue: 0), .init(red: 0, green: 1, blue: 0), .init(red: 0, green: 0, blue: 1)],
        shares: [0.7, 0.2, 0.1])

    /// Counted by the strongest colour at each place.
    @Test func eachColourHoldsItsShareTheLargestInTheMiddle() {
        let row = LightStrip.row(cover)
        #expect(row.count == LightStrip.count)
        #expect(row[0] == SIMD4(1, 0, 0, 1))
        for (channel, share) in cover.shares.enumerated() {
            let held = row.filter { color in (0..<3).allSatisfy { color[channel] >= color[$0] } }.count
            #expect(abs(Double(held) / Double(row.count) - share) < 0.03)
        }
    }

    @Test func noColourEndsHard() {
        let row = LightStrip.row(cover)
        for (one, next) in zip(row, row.dropFirst()) {
            #expect((0..<3).allSatisfy { abs(one[$0] - next[$0]) < 0.25 })
        }
    }
}

struct LightDrawingTests {
    /// The shader is compiled from source when the app runs, so nothing else would notice a mistake in it.
    @Test func theShaderBuilds() throws {
        #expect(try LightShader() != nil)
    }

    @Test func theSliderBrightensAllTheWay() {
        let steps = stride(from: 0.0, through: 1, by: 0.05).map { $0 }
        #expect(zip(steps, steps.dropFirst()).allSatisfy { LightStrength.gain($1) > LightStrength.gain($0) })
        #expect(LightStrength.gain(0) > 0.1 && LightStrength.gain(1) == 1)
    }
}

struct LightPlaceTests {
    private let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)

    @Test func spansTheScreensTopEdgeRoundTheNotch() throws {
        let notch = try #require(NotchGeometry(
            screenFrame: screen, safeAreaTop: 32, auxiliaryTopLeft: CGRect(x: 0, y: 950, width: 663.5, height: 32),
            auxiliaryTopRight: CGRect(x: 848.5, y: 950, width: 663.5, height: 32)))
        let place = LightPlace(screen: screen, notch: notch)
        #expect(place.lightFrame.minX == 0 && place.lightFrame.width == 1512 && place.lightFrame.maxY == 982)
        #expect(place.lightFrame.minY < notch.notch.minY)
        #expect(place.middle == CGRect(x: 663.5, y: 0, width: 185, height: 32))
    }

    @Test func hangsFromTheMiddleWithoutANotch() {
        let place = LightPlace(screen: CGRect(x: -2560, y: 200, width: 2560, height: 1440), notch: nil)
        #expect(place.lightFrame.minX == -2560 && place.lightFrame.width == 2560 && place.lightFrame.maxY == 1640)
        #expect(place.middle.midX == 1280 && place.middle.height == 0)
    }
}
