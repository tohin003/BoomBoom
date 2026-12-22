import BoomDesign
import CoreGraphics
@testable import FeaturePlayer
import Foundation
import Testing

/// The player's text over the cover's colours: at least 4.5:1, whatever the cover.
@MainActor
struct CoverBackdropTests {
    @Test(arguments: ["white", "black", "red", "yellow", "busy"])
    func textReadsOnEveryCover(name: String) throws {
        let covers: [String: [(Double, Double, Double)]] = [
            "white": [(1, 1, 1)], "black": [(0, 0, 0)], "red": [(0.9, 0.05, 0.1)], "yellow": [(1, 0.85, 0)],
            "busy": [(1, 0.2, 0.6), (0.1, 0.9, 0.9), (1, 0.9, 0.1), (0.2, 0.3, 1), (0.3, 1, 0.3)],
        ]
        let tones = CoverBackdrop.tones(.extract(from: try cover(try #require(covers[name]))))
        #expect(tones.count == 9)
        for (index, tone) in tones.enumerated() {
            #expect(contrast(ofWhiteAt: 0.7, on: tone) >= 4.5, "\(name), grey text on colour \(index)")
            // The iPhone's lists, whose lines are softer, stand behind a fifth of black.
            let behindList = CoverPalette.Swatch(red: tone.red * 0.8, green: tone.green * 0.8, blue: tone.blue * 0.8)
            #expect(contrast(ofWhiteAt: 0.6, on: behindList) >= 4.5, "\(name), soft line on colour \(index)")
        }
    }

    @Test func missingCoverIsGrey() {
        for tone in CoverBackdrop.tones(.fallback) { #expect(abs(tone.red - tone.blue) < 0.05) }
    }

    private func cover(_ stripes: [(Double, Double, Double)]) throws -> CGImage {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(
            data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let width = 100 / Double(stripes.count)
        for (index, color) in stripes.enumerated() {
            context.setFillColor(CGColor(srgbRed: color.0, green: color.1, blue: color.2, alpha: 1))
            context.fill(CGRect(x: Double(index) * width, y: 0, width: width, height: 100))
        }
        return try #require(context.makeImage())
    }

    private func contrast(ofWhiteAt opacity: Double, on ground: CoverPalette.Swatch) -> Double {
        func light(_ red: Double, _ green: Double, _ blue: Double) -> Double {
            func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }
        func text(_ c: Double) -> Double { opacity + (1 - opacity) * c }
        return (light(text(ground.red), text(ground.green), text(ground.blue)) + 0.05)
            / (light(ground.red, ground.green, ground.blue) + 0.05)
    }
}
