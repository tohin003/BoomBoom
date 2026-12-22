import BoomDesign
import CoreGraphics
import Foundation
import ImageIO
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
    /// Single colours, a skin tone and a navy among them: the first colour is the cover's own, the second a lighter shade of it.
    @Test(arguments: [
        (0.85, 0.05, 0.08), (0.10, 0.16, 0.40), (0.05, 0.45, 0.20), (0.96, 0.80, 0.10), (0.80, 0.60, 0.48), (0.36, 0.22, 0.16),
        (0.55, 0.15, 0.60), (0.05, 0.09, 0.22),
    ])
    func oneColourGivesItAndALighterShade(red: Double, green: Double, blue: Double) throws {
        let own = CoverPalette.Swatch(red: red, green: green, blue: blue)
        let palette = CoverPalette.extract(from: try #require(image([(red, green, blue, 1)])))
        #expect(!palette.isFallback)
        try #require(palette.colors.count == 2)
        #expect(hueDistance(palette.colors[0].hue, own.hue) < 5 && hueDistance(palette.colors[1].hue, own.hue) < 5)
        #expect(palette.shares[0] > palette.shares[1])
        let paler = palette.colors.map { min($0.red, $0.green, $0.blue) }
        #expect(paler[1] > paler[0] + 0.05)
    }

    @Test(arguments: [0.5, 0.6, 0.72, 0.85]) func twoColoursKeepTheirShares(red: Double) throws {
        let cover = try #require(image([(0.9, 0.1, 0.1, red), (0.1, 0.3, 0.9, 1 - red)], size: 200))
        let palette = CoverPalette.extract(from: cover)
        try #require(palette.colors.count == 2)
        #expect(abs(palette.shares.reduce(0, +) - 1) < 1e-9)
        let first = red > 0.5 ? 0 : hueDistance(palette.colors[0].hue, 0) < 12 ? 0 : 1
        #expect(hueDistance(palette.colors[first].hue, 0) < 5 && hueDistance(palette.colors[1 - first].hue, 225) < 5)
        #expect(abs(palette.shares[first] - red) <= 0.05)
        #expect(CoverPalette.extract(from: cover) == palette)
    }

    @Test func aLargeDarkColourComesBeforeASmallBrightOne() throws {
        let palette = CoverPalette.extract(from: try #require(image([(0.06, 0.24, 0.14, 0.88), (1, 0.15, 0.1, 0.12)], size: 200)))
        try #require(palette.colors.count == 2)
        #expect(hueDistance(palette.colors[0].hue, 147) < 8 && hueDistance(palette.colors[1].hue, 3) < 8)
        #expect(palette.shares[0] > 0.8)
    }

    @Test func fiveColoursAtMostTheLargestFirst() throws {
        let palette = CoverPalette.extract(from: try #require(image([
            (0.9, 0.1, 0.1, 0.3), (0.9, 0.9, 0.1, 0.2), (0.1, 0.8, 0.1, 0.16), (0.1, 0.8, 0.9, 0.14), (0.2, 0.2, 0.9, 0.12),
            (0.8, 0.1, 0.8, 0.08),
        ], size: 200)))
        #expect(palette.colors.count == 5 && palette.shares.count == 5)
        #expect(hueDistance(palette.colors[0].hue, 0) < 12)
        #expect(palette.shares == palette.shares.sorted(by: >))
    }

    @Test func everyColourIsBrightEnoughToGlow() throws {
        for color in try [(0.10, 0.16, 0.40), (0, 0, 0.5), (0.2, 0.1, 0.05)].flatMap({
            CoverPalette.extract(from: try #require(image([($0.0, $0.1, $0.2, 1)]))).colors
        }) {
            #expect(max(color.red, color.green, color.blue) > 0.95)
            #expect(0.2126 * color.red + 0.7152 * color.green + 0.0722 * color.blue > 0.3)
        }
    }

    /// Black-and-white covers give whites, with the tint of the cover if it has one.
    @Test(arguments: [(0.5, 0.0), (0.08, 0), (0.93, 0), (0.5, 0.06)])
    func aCoverWithoutColourGivesWhites(level: Double, warmth: Double) throws {
        let palette = CoverPalette.extract(from: try #require(image([(level, level, level - warmth, 0.7), (0, 0, 0, 0.3)])))
        #expect(!palette.isFallback && palette.colors.count == 2)
        for color in palette.colors {
            #expect(max(color.red, color.green, color.blue) - min(color.red, color.green, color.blue) <= 0.16)
            #expect(warmth == 0 ? color.red == color.blue : color.red > color.blue)
        }
        #expect(palette.colors[0].red > 0.95)
    }

    @Test func aFewVividPixelsOnGreyAreNotEnough() throws {
        let palette = CoverPalette.extract(from: try #require(image([(0.4, 0.4, 0.4, 0.98), (1, 0, 0, 0.02)])))
        #expect(palette.colors[0].red - palette.colors[0].blue < 0.16)
    }

    @Test func onlyAMissingCoverGivesTheYellows() throws {
        #expect(CoverPalette.extract(from: try #require(image([]))) == .fallback)
        #expect(CoverPalette.fallback.isFallback && CoverPalette.fallback.shares.count == CoverPalette.fallback.colors.count)
    }

    // MARK: Real pictures

    static let pictures: [URL] = {
        let folder = URL(filePath: "/System/Library/Desktop Pictures")
        let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        return all.filter { ["heic", "jpg", "png"].contains($0.pathExtension) }.sorted { $0.path < $1.path }
    }()

    /// The first colour of real pictures against the largest coloured cluster of a clustering made another way.
    @Test(.enabled(if: pictures.count >= 20)) func theFirstColourIsTheLargestOfARealPicture() throws {
        var right = 0, compared = 0, wrong: [String] = []
        for url in Self.pictures {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let picture = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 256,
                  ] as CFDictionary),
                  let expected = largestCluster(of: picture),
                  // A picture that is mostly white or grey says so first; its colours follow.
                  let first = CoverPalette.extract(from: picture).colors.first(where: {
                    let high = max($0.red, $0.green, $0.blue)
                    return high - min($0.red, $0.green, $0.blue) >= 0.18 * high
                  })
            else { continue }
            compared += 1
            if hueDistance(first.hue, expected) <= 25 { right += 1 } else { wrong.append(url.lastPathComponent) }
        }
        print("COVER the largest colour first in \(right) of \(compared) desktop pictures; not in \(wrong)")
        #expect(compared >= 20 && Double(right) >= 0.9 * Double(compared))
    }

    /// The hue of the largest coloured cluster: eight means in CIE Lab, those of nearly one hue taken together.
    private func largestCluster(of picture: CGImage) -> Double? {
        let side = 40
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.interpolationQuality = .high
            context?.draw(picture, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        let colors = stride(from: 0, to: bytes.count, by: 4).map { SIMD3(Double(bytes[$0]), Double(bytes[$0 + 1]), Double(bytes[$0 + 2])) / 255 }
        let points = colors.map(lab)
        var centers = (0..<8).map { points[$0 * points.count / 8 + 17] }, owners = points.map { _ in 0 }
        for _ in 0..<15 {
            for (index, point) in points.enumerated() {
                var best = Double.infinity
                for (center, place) in centers.enumerated() {
                    let away = point - place, distance = (away * away).sum()
                    if distance < best { (best, owners[index]) = (distance, center) }
                }
            }
            for center in centers.indices {
                let own = points.indices.filter { owners[$0] == center }
                if !own.isEmpty { centers[center] = own.reduce(SIMD3()) { $0 + points[$1] } / Double(own.count) }
            }
        }
        var groups: [(hue: Double, count: Int)] = []
        for center in centers.indices where (centers[center].y * centers[center].y + centers[center].z * centers[center].z).squareRoot() >= 12 {
            let own = colors.indices.filter { owners[$0] == center }
            guard !own.isEmpty else { continue }
            let mean = own.reduce(SIMD3()) { $0 + colors[$1] } / Double(own.count)
            let hue = CoverPalette.Swatch(red: mean.x, green: mean.y, blue: mean.z).hue
            if let same = groups.firstIndex(where: { hueDistance($0.hue, hue) < 25 }) {
                if own.count > groups[same].count { groups[same].hue = hue }
                groups[same].count += own.count
            } else {
                groups.append((hue, own.count))
            }
        }
        return groups.max { $0.count < $1.count }?.hue
    }

    private func lab(_ color: SIMD3<Double>) -> SIMD3<Double> {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        func root(_ t: Double) -> Double { t > 0.008856 ? cbrt(t) : 7.787 * t + 16 / 116 }
        let (r, g, b) = (linear(color.x), linear(color.y), linear(color.z))
        let x = root((0.4124 * r + 0.3576 * g + 0.1805 * b) / 0.9505), y = root(0.2126 * r + 0.7152 * g + 0.0722 * b)
        let z = root((0.0193 * r + 0.1192 * g + 0.9505 * b) / 1.089)
        return SIMD3(116 * y - 16, 500 * (x - y), 200 * (y - z))
    }
}
