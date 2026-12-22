import BoomDesign
import BoomPlayer
import SwiftUI

/// The graph under the hand: the curve, the spectrum behind it, and the ten faders or the points that shape it.
///
/// *Faders*: a drag that starts upward or downward moves the band under it from where it is; one that starts sideways
/// draws a curve across the bands it passes; a double tap sets a band to zero. *Points*: a drag moves a point, a pinch or a scroll
/// makes it wider or narrower, a double tap on an empty place adds one and on a point sets its gain to zero.
struct SoundInstrument: View {
    let settings: SoundSettings
    let isComparing: Bool
    let equalizer: EqualizerStore
    @Binding var chosen: UUID?
    /// For the iPhone's sheet, which must not be pulled down by the same finger.
    @Binding var isTouched: Bool

    @State private var touch = Touch.idle
    @State private var lastTap: Tap?
    @State private var size = CGSize(width: 1, height: 1)
    @State private var range = GraphScale.ranges[0]
    #if os(macOS)
    @FocusState private var isFocused: Bool
    /// The fader the arrow keys move, and whether they are in use: only then is it marked.
    @State private var keyBand = 0
    @State private var usesKeys = false
    #endif

    /// A finger or the pointer on the graph. Changed only through `move(to:)`.
    private enum Touch: Equatable {
        case idle
        /// Down, and not yet moved far enough to be more than a tap. `target` nil: an empty place among the points.
        case pressed(target: Target?, start: CGPoint, time: TimeInterval)
        /// Moving one band: `gain` is where the hand has taken it, before it is rounded and held at zero.
        case adjusting(band: Int, y: CGFloat, gain: Double)
        /// Drawing a curve: each band the hand reaches takes the level under it.
        case drawing(band: Int, gain: Float)
        /// Moving a point: `frequency` and `gain` are where the hand has taken it, before they are rounded.
        case moving(point: UUID, at: CGPoint, frequency: Double, gain: Double)
    }

    private enum Target: Equatable {
        case band(Int)
        case point(UUID)
    }

    private struct Tap {
        let target: Target?
        let place: CGPoint
        let time: TimeInterval
    }

    private var scale: GraphScale { GraphScale(size: size, range: range) }
    /// Drawn as set even while it is off: grey then.
    private var shown: SoundSettings {
        var shown = settings
        shown.isEnabled = true
        return shown
    }
    private var bandLimit: Double { Double(EqualizerStore.gainRange.upperBound) }

    var body: some View {
        let shown = shown
        let curve = shown.response(at: GraphScale.frequencies)
        let isGraphic = settings.mode == .graphic
        // The bass and treble shelves lift the curve, and the knobs with it.
        let places = isGraphic
            ? shown.response(at: EqualizerStore.bands.map(\.frequency))
            : settings.points.map { $0.kind.hasGain ? Double($0.gain) : 0 }
        let needed = GraphScale.range(
            holding: curve, knobs: places, isEndless: !isGraphic && settings.points.contains { $0.isEnabled && !$0.kind.hasGain })
        ZStack {
            GraphRange(range: range) { range in
                ZStack {
                    GraphGrid(mode: settings.mode, range: range, target: self.range, activeBand: isGraphic ? activeBand : nil)
                    SpectrumLayer(meter: equalizer.meter)
                    CurveLayer(
                        curve: AnimatableValues(curve),
                        octaves: AnimatableValues(
                            (isGraphic ? EqualizerStore.bands.map(\.frequency) : settings.points.map(\.frequency)).map { log2($0 / 1000) }),
                        decibels: AnimatableValues(places), share: share, knobs: isGraphic ? faderKnobs : pointKnobs,
                        range: range, isLive: settings.isEnabled && !isComparing)
                        .id(settings.mode)
                }
            }
            TouchSurface(onSharpen: sharpen) { handle($0) }
            // For VoiceOver only: the surface under them gets every touch.
            elements.allowsHitTesting(false)
        }
        .onGeometryChange(for: CGSize.self, of: \.size) { size = $0 }
        .onChange(of: needed, initial: true) { old, now in
            if old == now { range = now } else { settleScale(needed: now) }
        }
        .onChange(of: touch == .idle) { settleScale(needed: needed) }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        #if os(macOS)
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled()
        .onKeyPress(phases: [.down, .repeat]) { press(key: $0) }
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Equaliser curve")
        .accessibilityValue(isComparing ? "Original" : settings.isEnabled ? "Equaliser on" : "Equaliser off")
        .accessibilityIdentifier("sound.graph")
    }

    /// Grows at once when the curve needs it; shrinks only once the hand is off, so nothing moves away under it.
    private func settleScale(needed: Double) {
        let next = touch == .idle ? needed : max(range, needed)
        if next != range { withAnimation(.smooth(duration: 0.3)) { range = next } }
    }

    // MARK: What is drawn

    private var activeBand: Int? {
        switch touch {
        case .pressed(.band(let band), _, _), .adjusting(let band, _, _), .drawing(let band, _): return band
        default: break
        }
        #if os(macOS)
        return isFocused && usesKeys ? keyBand : nil
        #else
        return nil
        #endif
    }

    private var faderKnobs: [CurveLayer.Knob] {
        EqualizerStore.bands.map { band in
            guard band.id == activeBand else { return CurveLayer.Knob() }
            return CurveLayer.Knob(look: .active, value: SoundText.gain(settings.gains[band.id]))
        }
    }

    private var pointKnobs: [CurveLayer.Knob] {
        settings.points.map { point in
            var knob = CurveLayer.Knob(look: point.isEnabled ? .plain : .disabled, name: SoundText.region(point.frequency))
            if point.id == chosen { knob.look = .active }
            if case .moving(point.id, _, _, _) = touch {
                knob.value = SoundText.hertz(point.frequency) + (point.kind.hasGain ? "  \(SoundText.decibels(point.gain))" : "")
            }
            return knob
        }
    }

    private var share: [Double]? {
        guard settings.mode == .parametric, settings.points.count > 1,
              let point = settings.points.first(where: { $0.id == chosen }), point.isEnabled else { return nil }
        var alone = SoundSettings()
        alone.isEnabled = true
        alone.mode = .parametric
        alone.points = [point]
        return alone.response(at: GraphScale.frequencies)
    }

    // MARK: The hand

    private func handle(_ event: FingerEvent) {
        switch (event, touch) {
        case (.began(let place), _):
            SoundHaptics.prepare()
            let target = target(at: place)
            switch target {
            case .band(let band):
                #if os(macOS)
                keyBand = band
                #endif
            case .point(let id): chosen = id
            case nil: break
            }
            #if os(macOS)
            isFocused = true
            usesKeys = false
            #endif
            move(to: .pressed(target: target, start: place, time: soundNow()))

        case (.moved(let place), .pressed(let target, let start, _)):
            let dx = place.x - start.x, dy = place.y - start.y
            guard hypot(dx, dy) >= 4 else { return }
            switch target {
            case .band(let band) where abs(dy) >= abs(dx):
                adjust(band, from: start.y, gain: Double(equalizer.settings.gains[band]), to: place.y)
            case .band(let band):
                let gain = level(under: start.y, band: band)
                set(gain, band: band)
                draw(from: band, gain: gain, to: place)
            case .point(let id):
                guard let point = point(id) else { return }
                move(point, from: start, frequency: point.frequency, gain: Double(point.gain), to: place)
            case nil: break
            }

        case (.moved(let place), .adjusting(let band, let y, let gain)):
            adjust(band, from: y, gain: gain, to: place.y)

        case (.moved(let place), .drawing(let band, let gain)):
            draw(from: band, gain: gain, to: place)

        case (.moved(let place), .moving(let id, let last, let frequency, let gain)):
            if let point = point(id) { move(point, from: last, frequency: frequency, gain: gain, to: place) }

        case (.ended(let place), .pressed(let target, _, let time)):
            if soundNow() - time < 0.35 { tapped(target, at: place) }
            move(to: .idle)

        case (.ended, _), (.cancelled, _):
            move(to: .idle)

        case (.moved, .idle):
            break
        }
    }

    private func move(to next: Touch) {
        guard touch != next else { return }
        touch = next
        if isTouched != (next != .idle) { isTouched = next != .idle }
    }

    private func target(at place: CGPoint) -> Target? {
        guard equalizer.settings.mode == .parametric else { return .band(scale.band(at: place.x)) }
        #if os(macOS)
        let reach: CGFloat = 16
        #else
        let reach: CGFloat = 26
        #endif
        return scale.point(at: place, among: equalizer.settings.points, reach: reach).map { .point($0.id) }
    }

    private func tapped(_ target: Target?, at place: CGPoint) {
        let now = soundNow()
        guard let lastTap, lastTap.target == target, now - lastTap.time < 0.4,
              hypot(lastTap.place.x - place.x, lastTap.place.y - place.y) < 24
        else {
            lastTap = Tap(target: target, place: place, time: now)
            if target == nil { chosen = nil }
            return
        }
        self.lastTap = nil
        switch target {
        case .band(let band):
            guard equalizer.settings.gains[band] != 0 else { return }
            equalizer.setGain(0, band: band)
            SoundHaptics.detent()
        case .point(let id):
            guard var point = point(id), point.gain != 0 else { return }
            point.gain = 0
            equalizer.setPoint(point)
            SoundHaptics.detent()
        case nil:
            let point = EqualizerPoint(
                frequency: SoundText.tidy(scale.frequency(place.x)), gain: Self.snapped(scale.decibels(place.y), limit: 18))
            if let added = equalizer.addPoint(point) {
                chosen = added.id
                SoundHaptics.tick()
            }
        }
    }

    // MARK: Faders

    private func adjust(_ band: Int, from last: CGFloat, gain: Double, to y: CGFloat) {
        let next = min(max(gain + Double((last - y) / scale.pointsPerDecibel), -bandLimit), bandLimit)
        set(Self.snapped(next, limit: bandLimit), band: band)
        move(to: .adjusting(band: band, y: y, gain: next))
    }

    private func draw(from last: Int, gain lastGain: Float, to place: CGPoint) {
        let band = scale.band(at: place.x)
        let target = level(under: place.y, band: band)
        // A fast hand skips tracks: fill them in so the stroke draws a continuous curve.
        if abs(band - last) > 1 {
            let step = band > last ? 1 : -1
            for skipped in stride(from: last + step, to: band, by: step) {
                let fraction = Double(skipped - last) / Double(band - last)
                set(Self.snapped(Double(lastGain) + (Double(target) - Double(lastGain)) * fraction, limit: bandLimit), band: skipped)
            }
        }
        if band != last { SoundHaptics.tick() }
        set(target, band: band)
        move(to: .drawing(band: band, gain: target))
    }

    /// The gain that brings the band's knob under the hand: what bass and treble add there is not the band's.
    private func level(under y: CGFloat, band: Int) -> Float {
        var tone = equalizer.settings
        tone.isEnabled = true
        tone.mode = .graphic
        tone.gains = tone.gains.map { _ in 0 }
        let added = tone.response(at: [EqualizerStore.bands[band].frequency]).first ?? 0
        return Self.snapped(scale.decibels(y) - added, limit: bandLimit)
    }

    private func set(_ gain: Float, band: Int) {
        let old = equalizer.settings.gains[band]
        guard gain != old else { return }
        equalizer.setGain(gain, band: band)
        SliderMark.crossed(from: old, to: gain, detents: [0], in: EqualizerStore.gainRange)?.play()
    }

    /// Steps of 0.1 dB, with a gentle pull to 0.
    static func snapped(_ gain: Double, limit: Double) -> Float {
        let clamped = min(max(gain, -limit), limit)
        if abs(clamped) < 0.25 { return 0 }
        return Float((clamped * 10).rounded() / 10)
    }

    // MARK: Points

    private func point(_ id: UUID) -> EqualizerPoint? { equalizer.settings.points.first { $0.id == id } }

    private func move(_ point: EqualizerPoint, from last: CGPoint, frequency: Double, gain: Double, to place: CGPoint) {
        var next = point
        let moved = scale.frequency(scale.x(frequency) + place.x - last.x)
        next.frequency = SoundText.tidy(moved)
        let limit = Double(EqualizerPoint.gainRange.upperBound)
        let raw = min(max(gain + Double((last.y - place.y) / scale.pointsPerDecibel), -limit), limit)
        if point.kind.hasGain { next.gain = Self.snapped(raw, limit: limit) }
        equalizer.setPoint(next)
        if point.kind.hasGain {
            SliderMark.crossed(from: point.gain, to: next.gain, detents: [0], in: EqualizerPoint.gainRange)?.play()
        }
        move(to: .moving(point: point.id, at: place, frequency: moved, gain: raw))
    }

    /// A pinch, or a scroll over the graph: the chosen point becomes narrower (above 1) or wider.
    private func sharpen(by factor: Double) {
        guard settings.mode == .parametric, let chosen, var point = point(chosen) else { return }
        point.q *= Float(factor)
        if point.q != self.point(chosen)?.q { equalizer.setPoint(point) }
    }

    /// One step of the arrow keys or of VoiceOver.
    private func nudge(_ point: EqualizerPoint, gain: Float = 0, octaves: Double = 0) {
        var next = point
        if point.kind.hasGain { next.gain = ((point.gain + gain) * 2).rounded() / 2 }
        next.frequency = SoundText.tidy(point.frequency * pow(2, octaves))
        equalizer.setPoint(next)
    }

    private func nudge(band: Int, by step: Float) {
        equalizer.setGain(((equalizer.settings.gains[band] + step) * 2).rounded() / 2, band: band)
    }

    // MARK: The keyboard

    #if os(macOS)
    /// Faders: left and right choose one, up and down move it. Points: the arrows move the chosen one, with Option the left and
    /// right arrows choose another, Return adds one and Delete removes it.
    private func press(key press: KeyPress) -> KeyPress.Result {
        let isGraphic = settings.mode == .graphic
        usesKeys = true
        switch press.key {
        case .upArrow, .downArrow:
            let step: Float = press.key == .upArrow ? 0.5 : -0.5
            if isGraphic { nudge(band: keyBand, by: step) } else if let chosen, let point = point(chosen) { nudge(point, gain: step) }
        case .leftArrow, .rightArrow:
            let step = press.key == .rightArrow ? 1 : -1
            if isGraphic {
                keyBand = min(max(keyBand + step, 0), EqualizerStore.bands.count - 1)
            } else if press.modifiers.contains(.option) || chosen == nil {
                guard !settings.points.isEmpty else { return .ignored }
                let now = settings.points.firstIndex { $0.id == chosen } ?? (step > 0 ? -1 : settings.points.count)
                chosen = settings.points[min(max(now + step, 0), settings.points.count - 1)].id
            } else if let chosen, let point = point(chosen) {
                nudge(point, octaves: Double(step) / 12)
            }
        case .delete, .deleteForward:
            guard !isGraphic, let chosen else { return .ignored }
            equalizer.removePoint(id: chosen)
            self.chosen = nil
        case .return:
            guard !isGraphic, let added = equalizer.addPoint() else { return .ignored }
            chosen = added.id
        default:
            return .ignored
        }
        return .handled
    }
    #endif

    // MARK: VoiceOver

    @ViewBuilder private var elements: some View {
        let scale = scale
        ZStack(alignment: .topLeading) {
            Color.clear
            switch settings.mode {
            case .graphic:
                ForEach(EqualizerStore.bands) { band in
                    let gain = settings.gains[band.id]
                    Color.clear
                        .frame(width: max(scale.x(2000) - scale.x(1000), 1), height: scale.plot.height)
                        .accessibilityElement()
                        .accessibilityLabel(SoundText.spokenHertz(band.frequency))
                        .accessibilityValue(SoundText.decibels(gain))
                        .accessibilityIdentifier("sound.band.\(band.id)")
                        .accessibilityAdjustableAction { nudge(band: band.id, by: $0 == .increment ? 0.5 : -0.5) }
                        .accessibilityAction(named: "Set to 0 dB") { equalizer.setGain(0, band: band.id) }
                        .position(x: scale.x(band.frequency), y: scale.plot.midY)
                }
            case .parametric:
                ForEach(Array(settings.points.enumerated()), id: \.element.id) { index, point in
                    Color.clear
                        .frame(width: 32, height: 32)
                        .accessibilityElement()
                        .accessibilityLabel(
                            "\(SoundText.region(point.frequency)), \(point.kind.name.lowercased()), \(SoundText.spokenHertz(point.frequency))")
                        .accessibilityValue(
                            (point.kind.hasGain ? SoundText.spokenDecibels(point.gain) : "") + (point.isEnabled ? "" : ", off"))
                        .accessibilityAddTraits(point.id == chosen ? .isSelected : [])
                        .accessibilityIdentifier("sound.point.\(index + 1)")
                        .accessibilityAction { chosen = point.id }
                        .accessibilityAdjustableAction { nudge(point, gain: $0 == .increment ? 0.5 : -0.5) }
                        .accessibilityAction(named: "Higher frequency") { nudge(point, octaves: 1.0 / 6) }
                        .accessibilityAction(named: "Lower frequency") { nudge(point, octaves: -1.0 / 6) }
                        .accessibilityAction(named: "Delete") { equalizer.removePoint(id: point.id) }
                        .position(scale.place(of: point))
                }
            }
        }
    }
}
