import BoomDesign
import Foundation

/// The cover's colours in a row, each on a stretch as long as its share and blended softly into the next. The row goes
/// by the light that is seen (`LightProfile.Sample.seen`), from the middle out to both corners alike: the cover's
/// largest colour sits round the notch, and a small one in the faint far ends still gets its share of light.
enum LightStrip {
    static let count = 64
    /// How much of the light two neighbours blend over.
    static let blend = 0.2

    /// The drift, to and fro: what a colour gains on one side of the screen it gives up on the other.
    static func drift(at time: Double) -> Double {
        0.07 * sin(2 * .pi * (time / 46).truncatingRemainder(dividingBy: 1))
    }

    static func row(_ palette: CoverPalette) -> [SIMD4<Float>] {
        let colors = palette.colors.map(linear), samples = 15
        return (0..<count).map { index in
            var sum = SIMD4<Float>()
            for sample in 0..<samples {
                let offset = ((Double(sample) + 0.5) / Double(samples) - 0.5) * blend
                sum += colors[stretch(at: (Double(index) + 0.5) / Double(count) + offset, shares: palette.shares)]
            }
            return sum / Float(samples)
        }
    }

    /// Which colour's stretch holds `place` (0 the middle ... 1 the corners).
    private static func stretch(at place: Double, shares: [Double]) -> Int {
        var rest = place
        for (index, share) in shares.enumerated() {
            if rest < share { return index }
            rest -= share
        }
        return shares.count - 1
    }

    private static func linear(_ color: CoverPalette.Swatch) -> SIMD4<Float> {
        func one(_ c: Double) -> Float { Float(c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)) }
        return SIMD4(one(color.red), one(color.green), one(color.blue), 1)
    }
}
