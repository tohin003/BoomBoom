import BoomDesign
import BoomPlayer
import SwiftUI

// The groups under the graph, the same on both platforms: a section of a form on the iPhone, a box beside others on the
// Mac. Each takes plain values (not the store's whole settings), so moving one control redraws its own row and SwiftUI
// skips the rest.

/// A titled group. `footer` says on the iPhone what the controls do; on the Mac each one's tooltip does.
struct SoundGroup<Content: View>: View {
    let title: String
    var footer = ""
    @ViewBuilder let content: Content

    var body: some View {
        #if os(macOS)
        GroupBox {
            VStack(alignment: .leading, spacing: 9) { content }
                .padding(6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } label: {
            Text(title).font(.headline).padding(.bottom, 2)
        }
        #else
        Section {
            content
        } header: {
            Text(title)
        } footer: {
            if !footer.isEmpty { Text(footer) }
        }
        #endif
    }
}

/// A switch on one line.
struct SoundSwitch: View {
    let title: String
    let detail: String
    let identifier: String
    let isOn: Bool
    var isAvailable = true
    let onChange: (Bool) -> Void

    var body: some View {
        Toggle(isOn: Binding(get: { isOn }, set: { onChange($0) })) {
            #if os(macOS)
            Text(title).font(.callout)    // A mini switch would make its words mini too.
            #else
            Text(title)
            #endif
        }
            #if os(macOS)
            .toggleStyle(SwitchRowToggleStyle())
            .controlSize(.mini)
            #endif
            .tint(BoomColor.accent)
            .disabled(!isAvailable)
            .help(detail)
            .accessibilityHint(detail)
            .accessibilityIdentifier(identifier)
    }
}

/// The app's own sound: its words stand under it on both platforms, since the name alone says little.
struct SoundFullGroup: View {
    let isOn: Bool
    let equalizer: EqualizerStore

    private static let words = "Louder, with a fuller voice, and never distorted. It works with the equaliser off, too."

    var body: some View {
        #if os(macOS)
        GroupBox {
            VStack(alignment: .leading, spacing: 4) {
                fullSwitch
                Text(Self.words).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(6)
        }
        #else
        Section { fullSwitch } footer: { Text(Self.words) }
        #endif
    }

    private var fullSwitch: some View {
        SoundSwitch(title: DeviceText.title("Full sound"), detail: Self.words, identifier: "sound.full", isOn: isOn) {
            equalizer.setFullSoundEnabled($0)
        }
    }
}

/// Left and right kept apart on the device's own loudspeakers. It stays in sight while other outputs play, and says it rests.
struct SoundSeparationGroup: View {
    let isOn: Bool
    let isOnOwnSpeakers: Bool
    let equalizer: EqualizerStore

    private var words: String {
        guard isOnOwnSpeakers else { return "Rests while headphones or other speakers play." }
        #if os(macOS)
        return "Keeps left and right apart on this Mac's own speakers."
        #else
        return UIDevice.current.userInterfaceIdiom == .phone
            ? "Keeps left and right apart on this phone's own speakers. Hold it sideways."
            : "Keeps left and right apart on this iPad's own speakers. Hold it sideways."
        #endif
    }

    var body: some View {
        #if os(macOS)
        GroupBox {
            VStack(alignment: .leading, spacing: 4) {
                separationSwitch
                Text(words).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(6)
        }
        #else
        Section { separationSwitch } footer: { Text(words) }
        #endif
    }

    private var separationSwitch: some View {
        SoundSwitch(title: DeviceText.title("Speaker separation"), detail: words, identifier: "sound.separation", isOn: isOn) {
            equalizer.setSpeakerSeparationEnabled($0)
        }
    }
}

struct SoundAmplifierGroup: View {
    let boost: Float
    let preamp: Float
    let headroom: Float
    let isEnabled: Bool
    let isLimiterOn: Bool
    let isAutoHeadroomOn: Bool
    let equalizer: EqualizerStore

    var body: some View {
        SoundGroup(
            title: "Amplifier",
            footer: "Boost goes beyond full volume; quiet recordings gain nearly all of it, loud ones less. Limiter on: "
                + "peaks are turned down just in time, the smoothest. Off: they are rounded off softly, which keeps more punch. Auto headroom lowers the level by the curve's highest boost."
        ) {
            SoundSlider(control: .boost, value: boost, isLive: isEnabled, equalizer: equalizer)
            SoundSlider(control: .preamp, value: preamp, isLive: isEnabled, equalizer: equalizer)
            SoundSwitch(
                title: "Limiter",
                detail: "On: peaks are turned down just in time, the smoothest. Off: they are rounded off softly, which keeps more punch.",
                identifier: "sound.limiter", isOn: isLimiterOn) { equalizer.setLimiterEnabled($0) }
            SoundSwitch(
                title: DeviceText.title("Auto headroom") + (headroom > 0 ? String(format: "  −%.1f dB", headroom) : ""),
                detail: "Lowers the level by the curve's highest boost, so the curve alone never works the limiter.",
                identifier: "sound.autoHeadroom", isOn: isAutoHeadroomOn) { equalizer.setAutoHeadroomEnabled($0) }
            VStack(alignment: .leading, spacing: 5) {
                LoudnessReading(meter: equalizer.meter)
                LimiterReading(meter: equalizer.meter)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }
}

struct SoundToneGroup: View {
    let bass: Float
    let treble: Float
    let isEnabled: Bool
    let equalizer: EqualizerStore

    var body: some View {
        SoundGroup(title: "Tone") {
            SoundSlider(control: .bass, value: bass, isLive: isEnabled, equalizer: equalizer)
            SoundSlider(control: .treble, value: treble, isLive: isEnabled, equalizer: equalizer)
        }
    }
}

struct SoundEnhanceGroup: View {
    let deepBass: Float
    let air: Float
    let isEnabled: Bool
    let equalizer: EqualizerStore

    var body: some View {
        SoundGroup(
            title: "Enhance",
            footer: "Deep bass adds harmonics of the lowest notes, so small speakers and earphones carry them. Air adds a "
                + "little sparkle to the top octave."
        ) {
            SoundSlider(control: .deepBass, value: deepBass, isLive: isEnabled, equalizer: equalizer)
            SoundSlider(control: .air, value: air, isLive: isEnabled, equalizer: equalizer)
        }
    }
}

struct SoundStereoGroup: View {
    let width: Float
    let balance: Float
    let crossfeed: Float
    let isSpatial: Bool
    let isHeadTracking: Bool
    let isHeadTrackingAvailable: Bool
    let isEnabled: Bool
    let equalizer: EqualizerStore

    var body: some View {
        SoundGroup(
            title: "Stereo",
            footer: "Spatial and Crossfeed are for headphones. Spatial places two loudspeakers in front of you; Crossfeed lets a "
                + "little of each side reach the other ear, and has nothing to add while Spatial is on."
                + (isSpatial && !isHeadTrackingAvailable
                    ? " Following your head needs AirPods that report its movement (AirPods Pro, AirPods Max, AirPods 3 or later)." : "")
        ) {
            SoundSlider(control: .width, value: width, isLive: isEnabled, equalizer: equalizer)
            SoundSlider(control: .balance, value: balance, isLive: isEnabled, equalizer: equalizer)
            SoundSlider(control: .crossfeed, value: crossfeed, isLive: isEnabled && !isSpatial, equalizer: equalizer)
                .disabled(isSpatial)
            SoundSwitch(
                title: "Spatial", detail: "For headphones: two loudspeakers in front of you, each reaching both ears as in a room.",
                identifier: "sound.spatial", isOn: isSpatial
            ) { isOn in
                // Like the sliders: turning it on means wanting to hear it.
                if isOn, !equalizer.settings.isEnabled { equalizer.setEnabled(true) }
                withAnimation(.snappy(duration: 0.3)) { equalizer.setSpatialEnabled(isOn) }
            }
            if showsHeadTracking {
                SoundSwitch(
                    title: DeviceText.title("Follow head movement"),
                    detail: isHeadTrackingAvailable
                        ? "The loudspeakers stay where they are while you turn your head."
                        : "Needs Spatial, and AirPods that report head movement (AirPods Pro, AirPods Max, AirPods 3 or later).",
                    identifier: "sound.headTracking", isOn: isHeadTracking && isHeadTrackingAvailable && isSpatial,
                    isAvailable: isHeadTrackingAvailable && isSpatial) { equalizer.setHeadTrackingEnabled($0) }
            }
        }
    }

    /// The Mac's box keeps its height; the iPhone's list shows the row when it means something.
    private var showsHeadTracking: Bool {
        #if os(macOS)
        true
        #else
        isSpatial
        #endif
    }
}

struct SoundOutputGroup: View {
    let outputName: String?
    let keepsSoundPerOutput: Bool
    let isNormalising: Bool
    let equalizer: EqualizerStore

    var body: some View {
        #if os(macOS)
        GroupBox {
            HStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Output").font(.headline)
                    Text(outputName ?? "This Mac").foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: 150, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
                SoundOutputMeters(meter: equalizer.meter)
                VStack(spacing: 6) { switches }
                    .fixedSize()
            }
            .padding(6)
        }
        #else
        SoundGroup(
            title: "Output",
            footer: "With a sound for each output, the speaker and every pair of headphones keep their own. Normalising plays every song "
                + "at a similar level, also while the equaliser is off."
        ) {
            if let outputName { LabeledContent("Playing on", value: outputName) }
            SoundOutputMeters(meter: equalizer.meter)
            switches
        }
        #endif
    }

    @ViewBuilder private var switches: some View {
        SoundSwitch(
            title: DeviceText.title("Keep a sound for each output"),
            detail: "The speakers and every pair of headphones get a sound of their own, which comes back with them.",
            identifier: "sound.perOutput", isOn: keepsSoundPerOutput) { equalizer.setKeepsSoundPerOutput($0) }
        SoundSwitch(
            title: DeviceText.title("Normalise loudness"),
            detail: "Plays every song at a similar level, also while the equaliser is off.",
            identifier: "sound.normalise", isOn: isNormalising) { equalizer.setLoudnessNormalizationEnabled($0) }
    }
}

// MARK: The chosen point

/// One row under the graph for the chosen point: its name, kind, frequency, gain, width, whether it is on, and delete. With
/// no point chosen it says what to do with them. On the iPhone the figures take a second line.
struct SoundPointRow: View {
    let points: [EqualizerPoint]
    let equalizer: EqualizerStore
    @Binding var chosen: UUID?

    private var index: Int? { points.firstIndex { $0.id == chosen } }

    var body: some View {
        #if os(macOS)
        HStack(spacing: 14) {
            if let index {
                let point = points[index]
                name(point).frame(width: 74, alignment: .leading)
                kindMenu(point).fixedSize()
                figures(point)
                breadth(point)
                onSwitch(point)
                deleteButton(point)
            } else {
                hint
            }
            addButton
        }
        .frame(height: 28)
        #else
        VStack(spacing: 6) {
            HStack(spacing: 12) {
                if let index {
                    let point = points[index]
                    name(point).minimumScaleFactor(0.75)
                    kindMenu(point).fixedSize()
                    Spacer(minLength: 0)
                    onSwitch(point)
                    deleteButton(point)
                } else {
                    hint
                }
                addButton
            }
            .frame(minHeight: 36)
            if let index {
                let point = points[index]
                HStack(spacing: 10) {
                    figures(point)
                    breadth(point)
                }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        #endif
    }

    private var hint: some View {
        Text("Drag a dot up for more, down for less, sideways to move it")
            .fixedSize(horizontal: false, vertical: true)
            #if os(iOS)
            .font(.subheadline)
            #endif
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func name(_ point: EqualizerPoint) -> some View {
        Text(SoundText.region(point.frequency))
            .font(.headline)
            .foregroundStyle(point.isEnabled ? BoomColor.accent : Color(white: 0.55))
            .lineLimit(1)
            .accessibilityIdentifier("sound.point.name")
    }

    private func kindMenu(_ point: EqualizerPoint) -> some View {
        Picker("Kind", selection: value(point, \.kind)) {
            ForEach(EqualizerPoint.Kind.allCases, id: \.self) { Text($0.name).tag($0) }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .tint(.primary)
        .accessibilityIdentifier("sound.point.kind")
    }

    @ViewBuilder private func figures(_ point: EqualizerPoint) -> some View {
        figure(
            "Frequency", value: value(point, \.frequency), format: .number.precision(.fractionLength(0...1)).grouping(.never),
            unit: "Hz", width: 60)
        figure(
            "Gain", value: value(point, \.gain),
            format: .number.precision(.fractionLength(1)).sign(strategy: .always(includingZero: false)), unit: "dB", width: 56)
            .disabled(!point.kind.hasGain)
            .opacity(point.kind.hasGain ? 1 : 0.4)
    }

    private func figure<Value: BinaryFloatingPoint>(
        _ name: String, value: Binding<Value>, format: FloatingPointFormatStyle<Value>, unit: String, width: CGFloat
    ) -> some View {
        HStack(spacing: 4) {
            TextField(name, value: value, format: format)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                #if os(iOS)
                .keyboardType(.numbersAndPunctuation)
                .font(.subheadline)
                .padding(.horizontal, 6)
                .frame(width: width, height: 32)
                .background(.white.opacity(0.1), in: .rect(cornerRadius: 8))
                #else
                .textFieldStyle(.roundedBorder)
                .frame(width: width)
                #endif
            Text(unit).foregroundStyle(.secondary).font(.callout)
        }
        .fixedSize()
    }

    /// To the right is wider: a low Q.
    private func breadth(_ point: EqualizerPoint) -> some View {
        HStack(spacing: 6) {
            Text("Width").foregroundStyle(.secondary).font(.callout)
            RestingSlider(
                title: "Width",
                value: Binding(get: { -log2(point.q) }, set: { set(point, \.q, to: (pow(2, -$0) * 100).rounded() / 100) }),
                range: -log2(EqualizerPoint.qRange.upperBound)...(-log2(EqualizerPoint.qRange.lowerBound)), rest: 0,
                isLive: point.isEnabled)
                .help("From narrow to wide. The figure is the Q other equalisers show: small is wide.")
                .accessibilityValue(String(format: "%@, Q %.2f", point.q > 2 ? "Narrow" : point.q < 0.6 ? "Wide" : "Medium", point.q))
                .accessibilityIdentifier("sound.point.q")
            Text(String(format: point.q < 9.95 ? "%.2f" : "%.1f", point.q))
                .monospacedDigit().foregroundStyle(.secondary).font(.caption2)
                .frame(width: 28, alignment: .trailing)
        }
    }

    private func onSwitch(_ point: EqualizerPoint) -> some View {
        Toggle("Point on", isOn: value(point, \.isEnabled))
            .toggleStyle(.switch)
            .labelsHidden()
            .tint(BoomColor.accent)
            .help("Turns this point off and on, to hear what it does")
            .accessibilityIdentifier("sound.point.on")
    }

    private func deleteButton(_ point: EqualizerPoint) -> some View {
        Button("Delete point", systemImage: "trash") {
            equalizer.removePoint(id: point.id)
            chosen = nil
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .tint(.primary)
        .help("Deletes this point")
        .accessibilityIdentifier("sound.point.delete")
    }

    private var addButton: some View {
        Button("Add point", systemImage: "plus") {
            // In the widest gap between the points there are, so a new one never hides another.
            let places = ([20] + points.map(\.frequency).sorted() + [20_000]).map { log2($0) }
            let gap = zip(places, places.dropFirst()).max { $0.1 - $0.0 < $1.1 - $1.0 }
            let place = points.isEmpty ? 1000 : pow(2, gap.map { ($0.0 + $0.1) / 2 } ?? 10)
            if let added = equalizer.addPoint(EqualizerPoint(frequency: SoundText.tidy(place))) { chosen = added.id }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .tint(.primary)
        .disabled(points.count >= EqualizerPoint.limit)
        .help(points.count >= EqualizerPoint.limit ? "There can be \(EqualizerPoint.limit) points" : "Adds a point")
        .accessibilityIdentifier("sound.point.add")
    }

    private func value<Value: Equatable>(_ point: EqualizerPoint, _ path: WritableKeyPath<EqualizerPoint, Value>) -> Binding<Value> {
        Binding(get: { point[keyPath: path] }, set: { set(point, path, to: $0) })
    }

    /// Only a real change: a field that loses the keyboard writes its value again, which must not turn the sound on.
    private func set<Value: Equatable>(_ point: EqualizerPoint, _ path: WritableKeyPath<EqualizerPoint, Value>, to value: Value) {
        guard var next = equalizer.settings.points.first(where: { $0.id == point.id }) else { return }
        let old = next
        next[keyPath: path] = value
        if next != old { equalizer.setPoint(next) }
    }
}
