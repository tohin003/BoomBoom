import BoomDesign
import BoomPlayer
import SwiftUI

/// Where frequencies and decibels land on the graph, and back.
struct GraphScale: Equatable {
    let size: CGSize
    /// The decibels shown above and below the zero line.
    var range: Double = 6

    static let ranges: [Double] = [6, 12, 18]
    static let frequencyRange = LevelMeter.spectrumRange
    /// 48 to the octave: enough for the narrowest notch.
    static let frequencies: [Double] = (0..<480).map {
        frequencyRange.lowerBound * pow(frequencyRange.upperBound / frequencyRange.lowerBound, Double($0) / 479)
    }

    /// The part the curve is drawn in: the decibels stand to its left, the frequencies under it.
    var plot: CGRect {
        CGRect(x: 34, y: 14, width: max(size.width - 34 - 14, 1), height: max(size.height - 14 - 26, 1))
    }

    func x(_ frequency: Double) -> CGFloat {
        let range = Self.frequencyRange
        return plot.minX + CGFloat(log(frequency / range.lowerBound) / log(range.upperBound / range.lowerBound)) * plot.width
    }

    func frequency(_ x: CGFloat) -> Double {
        let range = Self.frequencyRange
        let fraction = min(max(Double((x - plot.minX) / plot.width), 0), 1)
        return range.lowerBound * pow(range.upperBound / range.lowerBound, fraction)
    }

    var pointsPerDecibel: CGFloat { plot.height / 2 / CGFloat(range) }

    /// Just past the plot's edge at most, so what is beyond the scale runs along it.
    func y(_ decibels: Double) -> CGFloat {
        min(max(plot.midY - CGFloat(decibels) * pointsPerDecibel, plot.minY - 6), plot.maxY + 6)
    }

    func decibels(_ y: CGFloat) -> Double {
        min(max(Double((plot.midY - y) / pointsPerDecibel), -range), range)
    }

    /// The spectrum fills the whole height: its floor at the bottom, full scale at the top.
    func spectrumY(_ decibels: Float) -> CGFloat {
        let floor = Double(LevelMeter.spectrumFloor)
        let fraction = (min(max(Double(decibels), floor), 0) - floor) / -floor
        return plot.maxY - CGFloat(fraction) * plot.height
    }

    /// The smallest scale that holds the curve and its knobs. `isEndless`: a cut or a notch takes the curve down without
    /// end, so only what lies above zero and the knobs count.
    static func range(holding curve: [Double], knobs: [Double], isEndless: Bool = false) -> Double {
        let reach = max(
            curve.max() ?? 0, isEndless ? 0 : -(curve.min() ?? 0), knobs.reduce(0) { max($0, abs($1)) })
        // The curve swings a trace past its knobs: that alone is no reason for a larger scale.
        return ranges.first { reach <= $0 + 0.25 } ?? ranges[ranges.count - 1]
    }

    func band(at x: CGFloat) -> Int {
        EqualizerStore.bands.min { abs(self.x($0.frequency) - x) < abs(self.x($1.frequency) - x) }?.id ?? 0
    }

    /// Where a point's knob stands: at its own gain, or on the zero line when its kind has none.
    func place(of point: EqualizerPoint) -> CGPoint {
        CGPoint(x: x(point.frequency), y: y(point.kind.hasGain ? Double(point.gain) : 0))
    }

    /// The point under a press: the nearest one within reach.
    func point(at place: CGPoint, among points: [EqualizerPoint], reach: CGFloat) -> EqualizerPoint? {
        func distance(_ point: EqualizerPoint) -> CGFloat {
            let knob = self.place(of: point)
            return hypot(knob.x - place.x, knob.y - place.y)
        }
        return points.filter { distance($0) <= reach }.min { distance($0) < distance($1) }
    }
}

/// A list of numbers SwiftUI can animate between, so a preset glides into place.
struct AnimatableValues: VectorArithmetic {
    var values: [Double]

    init(_ values: [Double]) { self.values = values }

    static var zero: AnimatableValues { AnimatableValues([]) }

    static func + (lhs: AnimatableValues, rhs: AnimatableValues) -> AnimatableValues { combine(lhs, rhs, +) }
    static func - (lhs: AnimatableValues, rhs: AnimatableValues) -> AnimatableValues { combine(lhs, rhs, -) }

    mutating func scale(by rhs: Double) {
        for index in values.indices { values[index] *= rhs }
    }

    var magnitudeSquared: Double { values.reduce(0) { $0 + $1 * $1 } }

    private static func combine(
        _ lhs: AnimatableValues, _ rhs: AnimatableValues, _ operation: (Double, Double) -> Double
    ) -> AnimatableValues {
        let count = max(lhs.values.count, rhs.values.count)
        var result = [Double](repeating: 0, count: count)
        for index in 0..<count {
            let left = index < lhs.values.count ? lhs.values[index] : 0
            let right = index < rhs.values.count ? rhs.values[index] : 0
            result[index] = operation(left, right)
        }
        return AnimatableValues(result)
    }
}

/// The graph's scale on its way from one range to the next, apart from the curve: a curve that follows a finger must
/// not wait for it.
struct GraphRange<Content: View>: View, @MainActor Animatable {
    var range: Double
    @ViewBuilder let content: (Double) -> Content

    var animatableData: Double {
        get { range }
        set { range = newValue }
    }

    var body: some View { content(range) }
}

/// The lines behind the curve and the words on the two axes.
struct GraphGrid: View {
    let mode: EqualizerMode
    /// The scale's end while it changes, and where it is going (which says what lines there are).
    let range: Double
    let target: Double
    let activeBand: Int?

    private static let frequencies: [(Double, String)] = [
        (20, "20"), (50, "50"), (100, "100"), (200, "200"), (500, "500"), (1000, "1K"), (2000, "2K"), (5000, "5K"),
        (10_000, "10K"), (20_000, "20K"),
    ]

    var body: some View {
        Canvas { context, size in
            let scale = GraphScale(size: size, range: range), plot = scale.plot
            let step = target == 6 ? 3.0 : 6.0
            for decibels in stride(from: -target, through: target, by: step) {
                let y = scale.y(decibels)
                var line = Path()
                line.move(to: CGPoint(x: plot.minX, y: y))
                line.addLine(to: CGPoint(x: plot.maxX, y: y))
                context.stroke(line, with: .color(.white.opacity(decibels == 0 ? 0.22 : 0.07)), lineWidth: 1)
                context.draw(
                    label(decibels == 0 ? "0" : SoundText.whole(decibels)), at: CGPoint(x: plot.minX - 8, y: y), anchor: .trailing)
            }
            switch mode {
            case .graphic:
                for band in EqualizerStore.bands {
                    let track = CGRect(x: scale.x(band.frequency) - 1.5, y: plot.minY, width: 3, height: plot.height)
                    context.fill(Path(roundedRect: track, cornerRadius: 1.5), with: .color(.white.opacity(0.09)))
                    context.draw(
                        label(band.label, isStrong: band.id == activeBand),
                        at: CGPoint(x: track.midX, y: plot.maxY + 16))
                }
            case .parametric:
                for (frequency, name) in Self.frequencies {
                    let x = scale.x(frequency)
                    var line = Path()
                    line.move(to: CGPoint(x: x, y: plot.minY))
                    line.addLine(to: CGPoint(x: x, y: plot.maxY))
                    context.stroke(line, with: .color(.white.opacity(0.07)), lineWidth: 1)
                    context.draw(label(name), at: CGPoint(x: x, y: plot.maxY + 16))
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func label(_ text: String, isStrong: Bool = false) -> Text {
        Text(text).font(.caption2.monospacedDigit().weight(isStrong ? .semibold : .regular))
            .foregroundStyle(isStrong ? BoomColor.textPrimary : BoomColor.textSecondary)
    }
}

/// The live spectrum. The only part of the graph that reads the meter, so only it redraws thirty times a second.
struct SpectrumLayer: View {
    let meter: LevelMeter

    private static let frequencies: [Double] = (0..<LevelMeter.spectrumBands).map {
        let range = LevelMeter.spectrumRange
        return range.lowerBound * pow(range.upperBound / range.lowerBound, (Double($0) + 0.5) / Double(LevelMeter.spectrumBands))
    }

    var body: some View {
        let bars = meter.spectrum
        Canvas { context, size in
            guard bars.count == Self.frequencies.count, bars.contains(where: { $0 > LevelMeter.spectrumFloor + 1 }) else { return }
            let scale = GraphScale(size: size), plot = scale.plot
            let points = zip(Self.frequencies, bars).map { CGPoint(x: scale.x($0), y: scale.spectrumY($1)) }
            var area = Path()
            area.move(to: CGPoint(x: plot.minX, y: plot.maxY))
            area.addLine(to: CGPoint(x: plot.minX, y: points[0].y))
            // Through the midpoints between bars, with each bar as the control point: a smooth line, no overshoot.
            for index in 1..<points.count {
                let middle = CGPoint(x: (points[index - 1].x + points[index].x) / 2, y: (points[index - 1].y + points[index].y) / 2)
                area.addQuadCurve(to: middle, control: points[index - 1])
            }
            area.addLine(to: points[points.count - 1])
            area.addLine(to: CGPoint(x: plot.maxX, y: points[points.count - 1].y))
            area.addLine(to: CGPoint(x: plot.maxX, y: plot.maxY))
            area.closeSubpath()
            context.fill(
                area,
                with: .linearGradient(
                    Gradient(colors: [.white.opacity(0.22), .white.opacity(0.05)]),
                    startPoint: CGPoint(x: 0, y: plot.minY), endPoint: CGPoint(x: 0, y: plot.maxY)))
        }
        .accessibilityHidden(true)
    }
}

extension SoundText {
    /// What a listener hears around that frequency.
    static func region(_ hertz: Double) -> String {
        switch hertz {
        case ..<45: DeviceText.title("Deep bass")
        case ..<110: "Bass"
        case ..<350: "Warmth"
        case ..<1800: "Voice"
        case ..<6000: "Clarity"
        default: "Sparkle"
        }
    }
}

/// Where the dots' names stand: beside their dot, clear of the other dots, the other names, the figures and the edge, and
/// off the curve where there is room.
enum DotNames {
    /// The middle of each name, nil for one that fits nowhere. `first` chooses before the others do.
    static func places(
        dots: [CGPoint], sizes: [CGSize], radius: CGFloat, first: Int?, within bounds: CGRect, taken: [CGRect] = [],
        curve: (CGFloat) -> CGFloat
    ) -> [CGPoint?] {
        var taken = taken + dots.map { CGRect(x: $0.x - radius, y: $0.y - radius, width: radius * 2, height: radius * 2) }
        var places = [CGPoint?](repeating: nil, count: dots.count)
        for index in dots.indices.sorted(by: { ($0 == first ? 0 : 1, dots[$0].x) < ($1 == first ? 0 : 1, dots[$1].x) }) {
            let dot = dots[index], size = sizes[index]
            let up = radius + 2 + size.height / 2, aside = radius + 4 + size.width / 2
            let offsets: [(CGFloat, CGFloat)] = [
                (0, -up), (0, up), (aside, 0), (-aside, 0), (aside * 0.7, -up), (-aside * 0.7, -up), (aside * 0.7, up), (-aside * 0.7, up),
                (0, -up - size.height), (0, up + size.height), (0, -up - size.height * 2), (0, up + size.height * 2),
            ]
            var best: (cost: Int, frame: CGRect)?
            for (order, offset) in offsets.enumerated() {
                var frame = CGRect(
                    x: dot.x + offset.0 - size.width / 2, y: dot.y + offset.1 - size.height / 2, width: size.width, height: size.height)
                // At the edge a name slides along it.
                frame.origin.x = min(max(frame.minX, bounds.minX), bounds.maxX - size.width)
                guard bounds.contains(frame), !taken.contains(where: { $0.intersects(frame) }) else { continue }
                let isCrossed = stride(from: frame.minX, through: frame.maxX, by: 4).contains { frame.minY - 1 < curve($0) && curve($0) < frame.maxY + 1 }
                let cost = order + (isCrossed ? 12 : 0)
                if cost < best?.cost ?? .max { best = (cost, frame) }
            }
            guard let best else { continue }
            taken.append(best.frame.insetBy(dx: -3, dy: 0))
            places[index] = CGPoint(x: best.frame.midX, y: best.frame.midY)
        }
        return places
    }
}

/// The curve with its knobs: the ten faders' on their tracks, or the points with their names.
struct CurveLayer: View, @MainActor Animatable {
    /// What a knob says and how it looks; where it stands is animated, so that is kept apart.
    struct Knob: Equatable {
        enum Look { case plain, active, disabled }
        var look = Look.plain
        /// A point's name. A fader's knob has none.
        var name: String?
        /// What is shown over the knob while it moves.
        var value: String?
    }

    /// The response at `GraphScale.frequencies`.
    var curve: AnimatableValues
    /// Each knob's place: octaves from 1 kHz, and decibels.
    var octaves: AnimatableValues
    var decibels: AnimatableValues
    /// The chosen point's own part of the curve.
    let share: [Double]?
    let knobs: [Knob]
    let range: Double
    /// False: the sound passes as it was made, and all of this is grey.
    let isLive: Bool

    var animatableData: AnimatablePair<AnimatableValues, AnimatablePair<AnimatableValues, AnimatableValues>> {
        get { AnimatablePair(curve, AnimatablePair(octaves, decibels)) }
        set {
            curve = newValue.first
            octaves = newValue.second.first
            decibels = newValue.second.second
        }
    }

    var body: some View {
        Canvas { context, size in
            let scale = GraphScale(size: size, range: range), plot = scale.plot
            let tint = isLive ? BoomColor.accent : Color(white: 0.55)
            let band = CGRect(x: plot.minX, y: plot.minY - 8, width: plot.width, height: plot.height + 16)
            context.drawLayer { layer in
                layer.clip(to: Path(band))
                if let share, let line = line(share, on: scale) {
                    layer.fill(closed(line, on: scale), with: .color(tint.opacity(0.16)))
                    layer.stroke(line, with: .color(.white.opacity(0.45)), lineWidth: 1)
                }
                if let line = line(curve.values, on: scale) {
                    layer.fill(closed(line, on: scale), with: .color(tint.opacity(0.14)))
                    layer.stroke(line, with: .color(tint), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                }
            }
            let count = min(knobs.count, octaves.values.count, decibels.values.count)
            let places = (0..<count).map { CGPoint(x: scale.x(1000 * pow(2, octaves.values[$0])), y: scale.y(decibels.values[$0])) }
            // The active one last, over its neighbours.
            var figures: [CGRect] = []
            for index in (0..<count).filter({ knobs[$0].look != .active }) + (0..<count).filter({ knobs[$0].look == .active }) {
                if let figure = draw(knobs[index], at: places[index], in: &context) { figures.append(figure) }
            }
            drawNames(of: Array(knobs.prefix(count)), at: places, clearOf: figures, on: scale, in: context)
        }
        .accessibilityHidden(true)
    }

    private func line(_ values: [Double], on scale: GraphScale) -> Path? {
        guard values.count == GraphScale.frequencies.count else { return nil }
        var line = Path()
        line.addLines(zip(GraphScale.frequencies, values).map { CGPoint(x: scale.x($0), y: scale.y($1)) })
        return line
    }

    private func closed(_ line: Path, on scale: GraphScale) -> Path {
        var area = line
        area.addLine(to: CGPoint(x: scale.plot.maxX, y: scale.plot.midY))
        area.addLine(to: CGPoint(x: scale.plot.minX, y: scale.plot.midY))
        area.closeSubpath()
        return area
    }

    private static let dotRadius: CGFloat = 9

    private func drawNames(
        of knobs: [Knob], at places: [CGPoint], clearOf figures: [CGRect], on scale: GraphScale, in context: GraphicsContext
    ) {
        guard knobs.contains(where: { $0.name != nil }) else { return }
        let words = knobs.map { knob in
            context.resolve(
                Text(knob.name ?? "").font(.caption2.weight(knob.look == .active ? .bold : .medium))
                    .foregroundStyle(.white.opacity(knob.look == .active ? 1 : knob.look == .plain ? 0.85 : 0.5)))
        }
        let sizes = words.map { $0.measure(in: CGSize(width: 200, height: 40)) }
        let plot = scale.plot, curve = curve.values
        let middles = DotNames.places(
            dots: places, sizes: sizes, radius: Self.dotRadius + 1, first: knobs.firstIndex { $0.look == .active },
            within: CGRect(x: plot.minX + 2, y: 0, width: plot.width + 8, height: plot.maxY + 6), taken: figures
        ) { x in
            guard !curve.isEmpty else { return plot.midY }
            let share = min(max((x - plot.minX) / plot.width, 0), 1)
            return scale.y(curve[Int(share * CGFloat(curve.count - 1))])
        }
        var context = context
        context.addFilter(.shadow(color: .black.opacity(0.8), radius: 2))
        for (word, middle) in zip(words, middles) { if let middle { context.draw(word, at: middle) } }
    }

    /// The place its figures take, if it shows any.
    private func draw(_ knob: Knob, at center: CGPoint, in context: inout GraphicsContext) -> CGRect? {
        let radius: CGFloat = knob.name == nil ? (knob.look == .active ? 10 : 8) : Self.dotRadius
        let circle = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        if knob.name != nil {
            let isActive = knob.look == .active
            let tint = isLive && knob.look != .disabled ? BoomColor.accent : Color(white: 0.55)
            context.fill(circle, with: .color(isActive ? tint : Color(white: 0.13)))
            context.stroke(circle, with: .color(isActive ? .white : tint), lineWidth: isActive ? 2 : 1.5)
        } else {
            context.drawLayer { layer in
                layer.addFilter(.shadow(color: .black.opacity(0.45), radius: 2, y: 1))
                layer.fill(circle, with: .color(isLive ? .white : Color(white: 0.7)))
            }
        }
        guard let value = knob.value else { return nil }
        // Over the knob, or under it when it stands at the top.
        let above = center.y - radius - 12
        let text = context.resolve(
            Text(value).font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(.white))
        let size = text.measure(in: CGSize(width: 200, height: 40))
        let bounds = context.clipBoundingRect
        let x = min(max(center.x, bounds.minX + size.width / 2 + 6), bounds.maxX - size.width / 2 - 6)
        let place = CGPoint(x: x, y: above - size.height / 2 < 0 ? center.y + radius + 12 : above)
        let plate = CGRect(
            x: place.x - size.width / 2 - 6, y: place.y - size.height / 2 - 2, width: size.width + 12, height: size.height + 4)
        context.fill(Path(roundedRect: plate, cornerRadius: 6), with: .color(Color(white: 0.2)))
        context.draw(text, at: place)
        return plate
    }
}
