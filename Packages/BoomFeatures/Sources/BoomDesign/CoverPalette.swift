import CoreGraphics
import Foundation

/// Two or three vivid colours taken from a cover, bright enough to read as light on black: the Mac's notch light and
/// the player screens use them. Grey, black, white or missing covers get the brand's yellows (`fallback`).
public struct CoverPalette: Hashable, Sendable {
    /// One colour, as sRGB components in 0...1.
    public struct Swatch: Hashable, Sendable {
        public var red: Double
        public var green: Double
        public var blue: Double

        public init(red: Double, green: Double, blue: Double) {
            self.red = red
            self.green = green
            self.blue = blue
        }

        public var cgColor: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: 1) }

        /// The hue in degrees, 0..<360 (0 for a grey).
        public var hue: Double { Self.hsv(red, green, blue).hue }

        static func hsv(_ red: Double, _ green: Double, _ blue: Double) -> (hue: Double, saturation: Double, value: Double) {
            let high = max(red, green, blue), low = min(red, green, blue), range = high - low
            guard range > 0 else { return (0, 0, high) }
            var hue: Double
            switch high {
            case red: hue = (green - blue) / range
            case green: hue = 2 + (blue - red) / range
            default: hue = 4 + (red - green) / range
            }
            hue *= 60
            if hue < 0 { hue += 360 }
            return (hue, range / high, high)
        }

        init(hue: Double, saturation: Double, value: Double) {
            let sector = (hue.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 60
            let index = Int(sector), fraction = sector - Double(index)
            let p = value * (1 - saturation), q = value * (1 - saturation * fraction)
            let t = value * (1 - saturation * (1 - fraction))
            switch index {
            case 0: self.init(red: value, green: t, blue: p)
            case 1: self.init(red: q, green: value, blue: p)
            case 2: self.init(red: p, green: value, blue: t)
            case 3: self.init(red: p, green: q, blue: value)
            case 4: self.init(red: t, green: p, blue: value)
            default: self.init(red: value, green: p, blue: q)
            }
        }

        /// Relative luminance (WCAG), 0 for black and 1 for white.
        var luminance: Double {
            func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }
    }

    /// The colours, the cover's most dominant first. Always two or three.
    public let colors: [Swatch]
    /// True when the cover had no vivid colour of its own and these are the brand's yellows.
    public let isFallback: Bool

    public init(colors: [Swatch], isFallback: Bool = false) {
        self.colors = colors
        self.isFallback = isFallback
    }

    /// The brand's yellows (`BoomColor.accent`, `accentDeep` and a warm amber), for grey or missing covers.
    public static let fallback = CoverPalette(
        colors: [
            Swatch(red: 1, green: 0xD6 / 255, blue: 0x0A / 255),
            Swatch(red: 1, green: 0xB8 / 255, blue: 0),
            Swatch(red: 1, green: 0x9F / 255, blue: 0x0A / 255),
        ],
        isFallback: true)

    /// The cover's dominant vivid hues, weighted by how saturated and bright each pixel is, at least 40° apart,
    /// lifted so each reads as light on black. Falls back to `fallback` when too little of the cover is vivid.
    public static func extract(from image: CGImage) -> CoverPalette {
        guard let pixels = sample(image) else { return fallback }
        var bins = [Bin](repeating: Bin(), count: binCount)
        var counted = 0
        for pixel in pixels where pixel.alpha >= 0.5 {
            counted += 1
            let (hue, saturation, value) = Swatch.hsv(pixel.red, pixel.green, pixel.blue)
            guard saturation >= 0.2, value >= 0.18 else { continue }
            let weight = pow(saturation, 1.5) * value
            bins[Int(hue / 360 * Double(binCount)) % binCount].add(hue: hue, saturation: saturation, value: value, weight: weight)
        }
        let total = bins.reduce(0) { $0 + $1.weight }
        guard counted > 0, total / Double(counted) >= 0.03 else { return fallback }

        // A bin's score includes half of each neighbour's, so a hue split across a bin edge still counts as one.
        let scores = bins.indices.map { index in
            bins[index].weight + 0.5 * (bins[(index + binCount - 1) % binCount].weight + bins[(index + 1) % binCount].weight)
        }
        let ranked = bins.indices.filter { bins[$0].weight > 0 }
            .sorted { scores[$0] != scores[$1] ? scores[$0] > scores[$1] : $0 < $1 }
        var picked: [Int] = []
        for index in ranked where picked.count < 3 {
            if let first = picked.first, scores[index] < 0.15 * scores[first] { break }
            let apart = picked.allSatisfy { other in
                let distance = abs(index - other)
                return min(distance, binCount - distance) >= minimumBinDistance
            }
            if apart { picked.append(index) }
        }
        var colors = picked.map { index in
            var merged = Bin()
            for offset in -1...1 { merged.merge(bins[(index + offset + binCount) % binCount]) }
            return lifted(hue: merged.hue, saturation: merged.saturation)
        }
        // One hue only: a neighbouring hue keeps the light moving.
        if colors.count == 1 { colors.append(lifted(hue: colors[0].hue + 28, saturation: 0.7)) }
        return CoverPalette(colors: colors)
    }

    // MARK: Inside

    private static let binCount = 36
    /// 40° between picked hues.
    private static let minimumBinDistance = 4

    private struct Pixel {
        var red, green, blue, alpha: Double
    }

    /// The pixels' hues are averaged as vectors, so reds either side of 0° meet at 0°, not at 180°.
    private struct Bin {
        var weight = 0.0
        var x = 0.0, y = 0.0, saturationSum = 0.0

        mutating func add(hue: Double, saturation: Double, value: Double, weight: Double) {
            self.weight += weight
            x += cos(hue * .pi / 180) * weight
            y += sin(hue * .pi / 180) * weight
            saturationSum += saturation * weight
        }

        mutating func merge(_ other: Bin) {
            weight += other.weight
            x += other.x
            y += other.y
            saturationSum += other.saturationSum
        }

        var hue: Double {
            let degrees = atan2(y, x) * 180 / .pi
            return degrees < 0 ? degrees + 360 : degrees
        }

        var saturation: Double { weight > 0 ? saturationSum / weight : 0 }
    }

    /// The colour at full brightness, as saturated as the cover's but within 0.5...0.9, then paler until it is bright
    /// enough to read as light on black (a pure blue is too dark to glow).
    private static func lifted(hue: Double, saturation: Double) -> Swatch {
        var saturation = min(max(saturation, 0.5), 0.9)
        var swatch = Swatch(hue: hue, saturation: saturation, value: 0.98)
        while swatch.luminance < 0.18, saturation > 0.3 {
            saturation -= 0.05
            swatch = Swatch(hue: hue, saturation: saturation, value: 0.98)
        }
        return swatch
    }

    /// The image drawn at 24 × 24 in sRGB: plenty to find its main colours, and quick for any size of image.
    private static func sample(_ image: CGImage) -> [Pixel]? {
        let side = 24
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        return stride(from: 0, to: bytes.count, by: 4).map { offset in
            let alpha = Double(bytes[offset + 3]) / 255
            let scale = alpha > 0 ? 1 / (255 * alpha) : 0
            return Pixel(
                red: min(1, Double(bytes[offset]) * scale), green: min(1, Double(bytes[offset + 1]) * scale),
                blue: min(1, Double(bytes[offset + 2]) * scale), alpha: alpha)
        }
    }
}
