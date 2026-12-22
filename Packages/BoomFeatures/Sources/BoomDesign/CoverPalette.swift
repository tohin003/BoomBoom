import CoreGraphics
import Foundation

/// The colours a cover is made of, each with the part of it that it fills, lifted just enough to read as light on black: the
/// Mac's notch light and the player screens use them. A black-and-white or grey cover gives whites with its own slight
/// tint; only a missing one gets the brand's yellows (`fallback`).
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

        /// A white or a grey, at most slightly tinted.
        var isNeutral: Bool { Self.hsv(red, green, blue).saturation < 0.18 }

        /// Relative luminance (WCAG), 0 for black and 1 for white.
        var luminance: Double {
            func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }
    }

    /// Two to five colours, the one that fills most of the cover first.
    public let colors: [Swatch]
    /// How much of the cover each of `colors` fills, in the same order, adding up to 1. What gives no light of its own
    /// (black, and greys beside real colours) is left out.
    public let shares: [Double]
    /// True when there was no cover to read and these are the brand's yellows.
    public let isFallback: Bool

    /// `shares` are made to add up to 1; without them every colour gets the same.
    public init(colors: [Swatch], shares: [Double]? = nil, isFallback: Bool = false) {
        let shares = shares ?? colors.map { _ in 1 }
        let total = shares.reduce(0, +)
        self.colors = colors
        self.shares = shares.map { $0 / total }
        self.isFallback = isFallback
    }

    /// The brand's yellows (`BoomColor.accent`, `accentDeep` and a warm amber), for missing covers.
    public static let fallback = CoverPalette(
        colors: [
            Swatch(red: 1, green: 0xD6 / 255, blue: 0x0A / 255),
            Swatch(red: 1, green: 0xB8 / 255, blue: 0),
            Swatch(red: 1, green: 0x9F / 255, blue: 0x0A / 255),
        ],
        isFallback: true)

    /// The hues that fill most of the cover, at least 40° apart, each as saturated as the cover has it. How much of the cover a
    /// colour fills counts, not how vivid it is: a small bright spot never outranks a large dark surface.
    public static func extract(from image: CGImage) -> CoverPalette {
        guard let pixels = sample(image)?.filter({ $0.alpha >= 0.5 }), !pixels.isEmpty else { return fallback }
        // Neutral pixels light up as white, as far as they are not black.
        var tint = Mean(), light = 0.0
        var bins = [Mean](repeating: Mean(), count: binCount)
        for pixel in pixels {
            let (hue, saturation, value) = Swatch.hsv(pixel.red, pixel.green, pixel.blue)
            // From a trace of colour to a clear one; a tint and what noise leaves in black stay out.
            let color = saturation < 0.18 ? 0 : min(max((saturation * value - 0.05) / 0.08, 0), 1)
            if color > 0 { bins[Int(hue / 360 * Double(binCount)) % binCount].add(hue, saturation, weight: color) }
            if color < 1, value >= 0.3 {
                light += 1 - color
                tint.add(hue, saturation, weight: 1 - color)
            }
        }
        let colored = bins.reduce(0) { $0 + $1.weight }
        guard colored >= 0.01 * Double(pixels.count), colored >= 0.05 * light else {
            let own = min(tint.saturation, 0.15)
            return CoverPalette(
                colors: [0.98, 0.8].map { Swatch(hue: tint.hue, saturation: own, value: $0) }, shares: [0.7, 0.3])
        }

        var found = clusters(bins).map { (color: lifted(hue: $0.hue, saturation: $0.saturation), weight: $0.weight) }
        // Beside real colours white counts only where it is most of what is seen.
        if light > 2.5 * colored {
            found.insert((Swatch(hue: tint.hue, saturation: min(tint.saturation, 0.15), value: 0.98), light), at: 0)
            found = Array(found.prefix(5))
        }
        if found.count == 1 {
            // One hue only: a lighter shade of it keeps the light moving.
            let (hue, saturation, _) = Swatch.hsv(found[0].color.red, found[0].color.green, found[0].color.blue)
            found.append((Swatch(hue: hue, saturation: saturation * 0.5, value: 1), found[0].weight / 3))
        }
        return CoverPalette(colors: found.map(\.color), shares: found.map(\.weight))
    }

    // MARK: Inside

    private static let binCount = 72

    private struct Pixel {
        var red, green, blue, alpha: Double
    }

    /// The hues are averaged as vectors, so reds either side of 0° meet at 0°, not at 180°.
    private struct Mean {
        var weight = 0.0
        var x = 0.0, y = 0.0, saturationSum = 0.0

        mutating func add(_ hue: Double, _ saturation: Double, weight: Double) {
            self.weight += weight
            x += cos(hue * .pi / 180) * saturation * weight
            y += sin(hue * .pi / 180) * saturation * weight
            saturationSum += saturation * weight
        }

        mutating func merge(_ other: Mean) {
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

    /// Up to five groups of hues around the fullest parts of the circle, the largest first. Every coloured pixel belongs to
    /// the nearest; a group under a twentieth of them joins its neighbours.
    private static func clusters(_ bins: [Mean]) -> [Mean] {
        func distance(_ a: Int, _ b: Int) -> Int { min(abs(a - b), binCount - abs(a - b)) }
        // 35° at a time, so that a hue spread over several bins is not split.
        let fullness = bins.indices.map { index in
            (-3...3).reduce(0) { $0 + bins[(index + $1 + binCount) % binCount].weight }
        }
        var peaks: [Int] = []
        for index in bins.indices.sorted(by: { (fullness[$0], $1) > (fullness[$1], $0) }) where peaks.count < 5 {
            if fullness[index] > 0, peaks.allSatisfy({ distance($0, index) >= 8 }) { peaks.append(index) }
        }
        let total = bins.reduce(0) { $0 + $1.weight }
        while true {
            var groups = [Mean](repeating: Mean(), count: peaks.count)
            for index in bins.indices {
                guard let nearest = peaks.indices.min(by: { distance(peaks[$0], index) < distance(peaks[$1], index) })
                else { continue }
                groups[nearest].merge(bins[index])
            }
            guard let smallest = groups.indices.min(by: { groups[$0].weight < groups[$1].weight }), groups.count > 1, groups[smallest].weight < 0.05 * total else {
                return groups.sorted { $0.weight > $1.weight }
            }
            peaks.remove(at: smallest)
        }
    }

    /// The colour at full brightness, as saturated as the cover's, then paler until it is bright enough to read as light on
    /// black (a pure blue is too dark to glow).
    private static func lifted(hue: Double, saturation: Double) -> Swatch {
        var saturation = min(saturation, 0.92)
        var swatch = Swatch(hue: hue, saturation: saturation, value: 0.98)
        while swatch.luminance < 0.18, saturation > 0.3 {
            saturation -= 0.05
            swatch = Swatch(hue: hue, saturation: saturation, value: 0.98)
        }
        return swatch
    }

    /// The image drawn at 48 × 48 in sRGB: plenty to find its main colours, and quick for any size of image.
    private static func sample(_ image: CGImage) -> [Pixel]? {
        let side = 48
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
