import BoomDesign
import CoreGraphics
import Testing

/// An image made of vertical stripes: each colour (sRGB 0...1) with its share of the width.
private func image(_ stripes: [(red: Double, green: Double, blue: Double, share: Double)], size: Int = 64) -> CGImage? {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    var x = 0.0
    for stripe in stripes {
        context.setFillColor(CGColor(srgbRed: stripe.red, green: stripe.green, blue: stripe.blue, alpha: 1))
        context.fill(CGRect(x: x, y: 0, width: stripe.share * Double(size), height: Double(size)))
        x += stripe.share * Double(size)
    }
    return context.makeImage()
}

/// How far apart two hues are, in degrees.
private func hueDistance(_ a: Double, _ b: Double) -> Double {
    let difference = abs(a - b).truncatingRemainder(dividingBy: 360)
    return min(difference, 360 - difference)
}

struct CoverPaletteTests {
    @Test func redCoverGivesRed() throws {
        let palette = CoverPalette.extract(from: try #require(image([(0.85, 0.05, 0.08, 1)])))
        #expect(!palette.isFallback)
        let first = try #require(palette.colors.first)
        #expect(hueDistance(first.hue, 0) < 12)
        #expect(first.red > 0.9 && first.red > first.green + 0.4 && first.red > first.blue + 0.4)
        #expect((2...3).contains(palette.colors.count))
    }

    @Test func twoColourCoverGivesBothInAStableOrder() throws {
        let cover = try #require(image([(0.9, 0.1, 0.1, 0.6), (0.1, 0.3, 0.9, 0.4)]))
        let palette = CoverPalette.extract(from: cover)
        #expect(palette.colors.count >= 2)
        #expect(hueDistance(palette.colors[0].hue, 0) < 12, "the larger red comes first")
        #expect(hueDistance(palette.colors[1].hue, 224) < 15, "then the blue")
        #expect(CoverPalette.extract(from: cover) == palette)

        let swapped = CoverPalette.extract(from: try #require(image([(0.1, 0.3, 0.9, 0.6), (0.9, 0.1, 0.1, 0.4)])))
        #expect(hueDistance(swapped.colors[0].hue, 224) < 15, "now the blue covers more")
        #expect(hueDistance(swapped.colors[1].hue, 0) < 12)
    }

    @Test func coloursAreBrightEnoughToGlow() throws {
        let navy = CoverPalette.extract(from: try #require(image([(0.10, 0.16, 0.40, 1)])))
        for color in navy.colors {
            #expect(max(color.red, color.green, color.blue) > 0.95)
            #expect(0.2126 * color.red + 0.7152 * color.green + 0.0722 * color.blue > 0.3)
        }
    }

    @Test(arguments: [0.5, 0.08, 0.93])
    func greyCoverGivesTheBrandYellows(level: Double) throws {
        let palette = CoverPalette.extract(from: try #require(image([(level, level, level, 1)])))
        #expect(palette == .fallback)
        #expect(palette.isFallback)
        #expect(hueDistance(palette.colors[0].hue, 50) < 6, "BoomColor.accent's hue")
    }

    @Test func aFewVividPixelsOnGreyAreNotEnough() throws {
        let palette = CoverPalette.extract(from: try #require(image([(0.4, 0.4, 0.4, 0.98), (1, 0, 0, 0.02)])))
        #expect(palette.isFallback)
    }
}
