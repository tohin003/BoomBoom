import BoomAudio
import Foundation

/// The ten sliders' sound as dots of the parametric equaliser: the same five handles for every sound, and a few more where
/// those cannot follow the sliders.
enum WorkedOutPoints {
    /// The handles: Bass, Warmth, Voice, Clarity and Sparkle. Found by search, so that a dot lies close to the curve and its
    /// height is what is heard there.
    private static let handles: [(kind: EqualizerPoint.Kind, frequency: Double, q: Double)] = [
        (.lowShelf, 68, 0.77), (.bell, 130, 0.67), (.bell, 743, 0.42), (.bell, 4428, 0.54), (.highShelf, 9000, 0.77),
    ]
    private static let limit = 10
    /// Decibels the dots may be away from the sliders' curve before another one is put in.
    private static let tolerance = 0.6
    /// Where the two curves are compared, in hertz: eight places to the octave from 30 Hz to 16 kHz.
    private static let places: [Double] = (0...73).map { 30 * pow(16_000 / 30, Double($0) / 73) }

    static func points(for gains: [Float]) -> [EqualizerPoint] {
        var profile = SoundProfile()
        profile.isEnabled = true
        profile.bandGains = gains
        let wanted = profile.response(at: places)
        var shapes = handles
        while true {
            let points = fitted(shapes, to: wanted)
            let misses = zip(wanted, sum(points)).map { abs($0 - $1) }
            guard shapes.count < limit, let worst = misses.indices.max(by: { misses[$0] < misses[$1] }), misses[worst] > tolerance
            else { return points }
            shapes.append((.bell, places[worst].rounded(), 1.4))
        }
    }

    /// The gains that bring the dots closest to the curve, by least squares: a dot's effect is nearly in proportion to its
    /// decibels, so four rounds are enough.
    private static func fitted(
        _ shapes: [(kind: EqualizerPoint.Kind, frequency: Double, q: Double)], to wanted: [Double]
    ) -> [EqualizerPoint] {
        // The ids are the same for every sound: the audio glides from one sound to the next, and a chosen dot stays chosen.
        var points = shapes.enumerated().map { index, shape in
            EqualizerPoint(
                id: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, UInt8(index + 1))), kind: shape.kind,
                frequency: shape.frequency, q: Float(shape.q))
        }
        for _ in 0..<4 {
            let now = points.map(response)
            let missing = places.indices.map { place in wanted[place] - now.reduce(0) { $0 + $1[place] } }
            let slopes = zip(points, now).map { point, now in
                var more = point
                more.gain += point.gain < 17 ? 0.1 : -0.1
                let step = Double(more.gain - point.gain)
                return zip(response(more), now).map { ($0 - $1) / step }
            }
            var equations = slopes.indices.map { row in
                slopes.indices.map { dot(slopes[row], slopes[$0]) + (row == $0 ? 1e-6 : 0) } + [dot(slopes[row], missing)]
            }
            for (index, change) in solve(&equations).enumerated() { points[index].gain += Float(change) }
        }
        for index in points.indices { points[index].gain = (points[index].gain * 10).rounded() / 10 }
        return points
    }

    private static func dot(_ a: [Double], _ b: [Double]) -> Double { zip(a, b).reduce(0) { $0 + $1.0 * $1.1 } }

    /// Gauss-Jordan. The matrix is symmetric and positive, so the diagonal is never zero.
    private static func solve(_ rows: inout [[Double]]) -> [Double] {
        for pivot in rows.indices {
            for row in rows.indices where row != pivot {
                let factor = rows[row][pivot] / rows[pivot][pivot]
                for column in pivot..<rows[row].count { rows[row][column] -= factor * rows[pivot][column] }
            }
        }
        return rows.indices.map { rows[$0][rows.count] / rows[$0][$0] }
    }

    private static func sum(_ points: [EqualizerPoint]) -> [Double] {
        points.map(response).reduce(into: places.map { _ in 0 }) { total, one in for index in total.indices { total[index] += one[index] } }
    }

    private static func response(_ point: EqualizerPoint) -> [Double] {
        var profile = SoundProfile()
        profile.isEnabled = true
        profile.mode = .parametric
        profile.points = [point]
        return profile.response(at: places)
    }
}

extension SoundSettings {
    /// True when the points shape the sound and are not the ones worked out from the bands.
    public var hasOwnPoints: Bool { mode == .parametric && pointsFrom == nil }

    /// The points become what the ten bands sound like.
    mutating func workOutPoints() {
        points = WorkedOutPoints.points(for: gains)
        pointsFrom = gains
    }

    /// On the way to Parametric: works the points out when there are none, or when they are those of other gains. The
    /// listener's own stay.
    mutating func bringPointsUpToDate() {
        guard mode == .parametric, points.isEmpty || (pointsFrom != nil && pointsFrom != gains) else { return }
        workOutPoints()
    }
}
