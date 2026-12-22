import BoomDesign
import BoomPlayer
import SwiftUI

/// The sound screen's figures in words.
enum SoundText {
    /// "+3.5", "0.0", "−2.0": one decimal, a true minus sign.
    static func gain(_ value: Float) -> String {
        let rounded = (value * 10).rounded() / 10
        return rounded == 0 ? "0.0" : String(format: "%+.1f", rounded).replacingOccurrences(of: "-", with: "−")
    }

    static func decibels(_ value: Float) -> String { "\(gain(value)) dB" }

    static func spokenDecibels(_ value: Float) -> String {
        let rounded = (value * 10).rounded() / 10
        let size = String(format: abs(rounded).truncatingRemainder(dividingBy: 1) == 0 ? "%.0f" : "%.1f", abs(rounded))
        return (rounded > 0 ? "plus " : rounded < 0 ? "minus " : "") + size + (size == "1" ? " decibel" : " decibels")
    }

    /// "+6", "−12": the graph's own labels.
    static func whole(_ value: Double) -> String { (value > 0 ? "+" : "−") + "\(Int(abs(value)))" }

    /// Three digits, as an ear can tell frequencies apart: 1.23 kHz, 98 Hz.
    static func tidy(_ hertz: Double) -> Double {
        guard hertz > 0 else { return hertz }
        let step = pow(10, (log10(hertz)).rounded(.down) - 2)
        return (hertz / step).rounded() * step
    }

    static func hertz(_ value: Double) -> String {
        let tidy = tidy(value)
        return tidy < 1000 ? "\(Int(tidy.rounded())) Hz" : String(format: "%.3g kHz", tidy / 1000)
    }

    static func spokenHertz(_ value: Double) -> String {
        let tidy = tidy(value)
        return tidy < 1000 ? "\(Int(tidy.rounded())) hertz" : String(format: "%.3g kilohertz", tidy / 1000)
    }
}

extension EqualizerPoint.Kind {
    var name: String {
        switch self {
        case .bell: "Bell"
        case .lowShelf: DeviceText.title("Low shelf")
        case .highShelf: DeviceText.title("High shelf")
        case .lowCut: DeviceText.title("Low cut")
        case .highCut: DeviceText.title("High cut")
        case .notch: "Notch"
        }
    }
}

/// Every slider of the sound screen: its range, resting value, words and how it reaches the store. A row takes one of
/// these rather than closures, so SwiftUI can tell an unchanged row from a changed one and leave the others alone while
/// one moves.
enum SoundControl: String, CaseIterable {
    case preamp, bass, treble, boost, deepBass, air, width, balance, crossfeed

    var title: String {
        switch self {
        case .preamp: "Preamp"
        case .bass: "Bass"
        case .treble: "Treble"
        case .boost: "Boost"
        case .deepBass: DeviceText.title("Deep bass")
        case .air: "Air"
        case .width: "Width"
        case .balance: "Balance"
        case .crossfeed: "Crossfeed"
        }
    }

    /// What it does: the Mac's tooltip, VoiceOver's hint.
    var detail: String {
        switch self {
        case .preamp: "The level going into the equaliser. Lower it if a large boost of a band sounds strained."
        case .bass: "Everything below about 100 Hz."
        case .treble: "Everything above about 10 kHz."
        case .boost: "Louder than full volume. Quiet recordings gain nearly all of it, loud ones less."
        case .deepBass: "Adds harmonics of the lowest notes, so small speakers and earphones carry them."
        case .air: "Adds a little sparkle to the top octave."
        case .width: "From mono to wider than the recording."
        case .balance: "Towards the left or the right side."
        case .crossfeed: "For headphones: a little of each side reaches the other ear, as in front of loudspeakers."
        }
    }

    var range: ClosedRange<Float> {
        switch self {
        case .preamp: EqualizerStore.gainRange
        case .bass, .treble: EqualizerStore.toneRange
        case .boost: EqualizerStore.boostRange
        case .deepBass, .air, .crossfeed: EqualizerStore.amountRange
        case .width: EqualizerStore.widthRange
        case .balance: EqualizerStore.balanceRange
        }
    }

    /// Where a double tap puts it, and where its fill starts.
    var origin: Float { self == .width ? 1 : 0 }

    /// The finest step: a tenth of a decibel, or a percent.
    var step: Float {
        switch self {
        case .preamp, .bass, .treble, .boost: 0.1
        case .deepBass, .air, .crossfeed, .width, .balance: 0.01
        }
    }

    var identifier: String { "sound.\(rawValue)" }

    func value(in settings: SoundSettings) -> Float {
        switch self {
        case .preamp: settings.preamp
        case .bass: settings.bass
        case .treble: settings.treble
        case .boost: settings.boost
        case .deepBass: settings.deepBass
        case .air: settings.air
        case .width: settings.width
        case .balance: settings.balance
        case .crossfeed: settings.crossfeed
        }
    }

    @MainActor
    func apply(_ value: Float, to equalizer: EqualizerStore) {
        // Moving a control means wanting to hear it: with the switch off nothing would change.
        if !equalizer.settings.isEnabled { equalizer.setEnabled(true) }
        switch self {
        case .preamp: equalizer.setPreamp(value)
        case .bass: equalizer.setBass(value)
        case .treble: equalizer.setTreble(value)
        case .boost: equalizer.setBoost(value)
        case .deepBass: equalizer.setDeepBass(value)
        case .air: equalizer.setAir(value)
        case .width: equalizer.setWidth(value)
        case .balance: equalizer.setBalance(value)
        case .crossfeed: equalizer.setCrossfeed(value)
        }
    }

    func readout(_ value: Float) -> String {
        switch self {
        case .preamp, .bass, .treble, .boost: SoundText.decibels(value)
        case .deepBass, .air, .crossfeed: value < 0.005 ? "Off" : "\(Int((value * 100).rounded()))%"
        case .width: value < 0.005 ? "Mono" : "\(Int((value * 100).rounded()))%"
        case .balance:
            abs(value) < 0.005 ? "Centre" : "\(value < 0 ? "L" : "R") \(Int((abs(value) * 100).rounded()))%"
        }
    }
}

/// One control on one line: name, slider, value. With very large text the slider moves under the two.
struct SoundSlider: View {
    let control: SoundControl
    let value: Float
    /// False: the sound is off, and the slider is grey.
    let isLive: Bool
    let equalizer: EqualizerStore

    @Environment(\.dynamicTypeSize) private var typeSize
    #if os(macOS)
    private let nameWidth: CGFloat = 66, valueWidth: CGFloat = 58
    #else
    @ScaledMetric(relativeTo: .body) private var nameWidth: CGFloat = 88
    @ScaledMetric(relativeTo: .body) private var valueWidth: CGFloat = 76
    #endif

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        name
                        Spacer(minLength: 8)
                        figure
                    }
                    slider
                }
            } else {
                HStack(spacing: 8) {
                    name.frame(width: nameWidth, alignment: .leading)
                    slider
                    figure.frame(width: valueWidth, alignment: .trailing)
                }
            }
        }
        .help(control.detail)
    }

    private var name: some View { Text(control.title).lineLimit(1).accessibilityHidden(true) }

    private var figure: some View {
        Text(control.readout(value)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).accessibilityHidden(true)
    }

    private var slider: some View {
        RestingSlider(
            title: control.title,
            value: Binding(
                get: { value },
                set: { control.apply(($0 / control.step).rounded() * control.step, to: equalizer) }),
            range: control.range, rest: control.origin, isLive: isLive)
            .accessibilityValue(control.readout(value))
            .accessibilityHint(control.detail)
            .accessibilityIdentifier(control.identifier)
    }
}

/// The system's slider with a resting value: it holds there lightly, taps the hand as it passes, and a double tap brings it
/// back.
struct RestingSlider: View {
    let title: String
    @Binding var value: Float
    let range: ClosedRange<Float>
    let rest: Float
    var isLive = true

    /// When the slider was last let go without having moved: a second time soon after is a double tap.
    @State private var lastTap: TimeInterval = 0
    @State private var hasMoved = false

    var body: some View {
        Slider(value: held, in: range, neutralValue: rest) {
            Text(title)
        } onEditingChanged: { isEditing in
            if isEditing {
                hasMoved = false
                SoundHaptics.prepare()
            } else if !hasMoved {
                let now = soundNow()
                if now - lastTap < 0.45 { putBack() }
                lastTap = now
            }
        }
        .labelsHidden()
        .tint(isLive ? BoomColor.accent : Color(white: 0.5))
        #if os(iOS)
        // The phone's slider says nothing about a touch that did not move it.
        .simultaneousGesture(TapGesture(count: 2).onEnded { putBack() })
        #endif
        .accessibilityAction(named: "Reset") { putBack() }
    }

    private var held: Binding<Float> {
        Binding(get: { value }, set: { raw in
            let old = value
            let next = abs(raw - rest) < (range.upperBound - range.lowerBound) * 0.015 ? rest : raw
            guard next != old else { return }
            hasMoved = true
            value = next
            SliderMark.crossed(from: old, to: next, detents: [rest], in: range)?.play()
        })
    }

    private func putBack() {
        guard value != rest else { return }
        value = rest
        SoundHaptics.detent()
    }
}

/// What a moving slider just met: its resting value, or the end of its range.
enum SliderMark {
    case detent, limit

    /// A fast hand jumps over a mark between two events, so passing counts like landing. Leaving a mark does not:
    /// one crossing is felt once.
    static func crossed<Value: BinaryFloatingPoint>(
        from old: Value, to next: Value, detents: [Value] = [], in range: ClosedRange<Value>
    ) -> SliderMark? {
        guard old != next else { return nil }
        if next <= range.lowerBound { return old > range.lowerBound ? .limit : nil }
        if next >= range.upperBound { return old < range.upperBound ? .limit : nil }
        return detents.contains { old != $0 && ($0 - old) * ($0 - next) <= 0 } ? .detent : nil
    }

    @MainActor func play() {
        switch self {
        case .detent: SoundHaptics.detent()
        case .limit: SoundHaptics.limit()
        }
    }
}
