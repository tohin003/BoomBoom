import BoomDesign
import BoomPlayer
import SwiftUI

/// The equaliser and amplifier: the graph, which is the equaliser itself, and under it the rest of the sound in groups.
/// Every change applies to the sound at once. The iPhone shows it as a sheet whose graph stays while the groups scroll,
/// the Mac in a window that holds all of it.
///
/// Only the spectrum and the meters read the store's live levels, so the rest redraws only when a setting changes.
public struct EqualizerScreen: View {
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: UUID?
    @State private var isGraphTouched = false
    @State private var prompt: SoundPrompt?
    #if os(macOS)
    @Environment(\.isOnScreen) private var isOnScreen
    @State private var isDropTarget = false
    #else
    @State private var height: CGFloat = 800
    #endif

    public init() {}

    private var equalizer: EqualizerStore { services.equalizer }

    public var body: some View {
        frame
            .modifier(SoundPrompts(prompt: $prompt, equalizer: equalizer) { take(file: $0) })
            .onChange(of: equalizer.settings.points.map(\.id)) { _, ids in
                if let chosen, !ids.contains(chosen) { self.chosen = nil }
            }
    }

    // MARK: The Mac's window

    #if os(macOS)
    private var frame: some View {
        let settings = equalizer.settings
        return VStack(spacing: 14) {
            graph(settings)
                .frame(maxHeight: .infinity)
            if settings.mode == .parametric {
                SoundPointRow(points: settings.points, equalizer: equalizer, chosen: $chosen)
                    .padding(.horizontal, 6)
            }
            HStack(alignment: .top, spacing: 12) {
                VStack(spacing: 12) {
                    fullSound(settings)
                    amplifier(settings)
                }
                VStack(spacing: 12) {
                    tone(settings)
                    enhance(settings)
                }
                VStack(spacing: 12) {
                    separation
                    stereo(settings)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            output(settings)
        }
        .controlSize(.small)
        .font(.callout)
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 20)
        .toolbar {
            ToolbarItem(placement: .principal) { modePicker(settings).fixedSize() }
            ToolbarItem(placement: .primaryAction) { menu }
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ToolbarItem(placement: .primaryAction) { compare(settings) }
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ToolbarItem(placement: .primaryAction) { master(settings).controlSize(.small).padding(.trailing, 6) }
                .sharedBackgroundVisibility(.hidden)
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            take(file: url)
            return true
        } isTargeted: { isDropTarget = $0 }
        .overlay {
            if isDropTarget {
                RoundedRectangle(cornerRadius: 12).strokeBorder(BoomColor.accent, lineWidth: 3).padding(6).allowsHitTesting(false)
            }
        }
        .onPasteCommand(of: [.plainText, .fileURL]) { _ in paste() }
        // The meters run while the window can be seen (its scene `watchesOnScreen`): not while it is closed,
        // minimised, covered whole, on another Space or hidden with the app. The task ends, and lets go of the
        // meter, as soon as that changes or the screen goes.
        .task(id: isOnScreen) {
            guard isOnScreen else { return }
            equalizer.startMetering()
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
            equalizer.stopMetering()
        }
        .onDisappear { equalizer.setComparing(false) }
    }
    #else

    // MARK: The iPhone's sheet

    private var frame: some View {
        let settings = equalizer.settings
        return NavigationStack {
            // Over the list and not a bar in it: rows sliding by behind the curve would be read as part of it.
            VStack(spacing: 0) {
                VStack(spacing: 10) {
                    HStack {
                        menu.buttonStyle(.plain).glassEffect(.regular.interactive(), in: .capsule)
                        Spacer()
                        compare(settings).glassEffect(.regular.interactive(), in: .capsule)
                    }
                    // Any larger and the sound's name is cut off; the form below grows all the way.
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    graph(settings)
                        .frame(height: min(max(height * 0.3, 170), 270))
                        .padding(.horizontal, -8)
                    modePicker(settings)
                    if settings.mode == .parametric {
                        SoundPointRow(points: settings.points, equalizer: equalizer, chosen: $chosen)
                    }
                }
                .padding(.horizontal, BoomMetrics.margin)
                .padding(.bottom, 10)
                Form {
                    fullSound(settings)
                    separation
                    amplifier(settings)
                    tone(settings)
                    enhance(settings)
                    stereo(settings)
                    output(settings)
                }
                .contentMargins(.top, 6, for: .scrollContent)
                .scrollEdgeEffectStyle(.soft, for: .top)
                .accessibilityIdentifier("sound.scroll")
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Equaliser")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", role: .close) { dismiss() }
                        .tint(.primary)
                        .accessibilityIdentifier("sound.done")
                }
                ToolbarItem(placement: .primaryAction) { master(settings) }
                    .sharedBackgroundVisibility(.hidden)
            }
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
        .interactiveDismissDisabled(isGraphTouched)
        .onAppear { equalizer.startMetering() }
        .onDisappear {
            equalizer.setComparing(false)
            equalizer.stopMetering()
        }
    }
    #endif

    // MARK: The parts, the same on both

    private func graph(_ settings: SoundSettings) -> some View {
        SoundInstrument(
            settings: settings, isComparing: equalizer.isComparing, equalizer: equalizer, chosen: $chosen, isTouched: $isGraphTouched)
    }

    private var menu: some View {
        SoundMenu(
            presets: equalizer.presets, favoriteIDs: equalizer.favoritePresetIDs, selectedID: equalizer.selectedPresetID,
            hasPoints: !equalizer.settings.points.isEmpty, hasOwnPoints: equalizer.settings.hasOwnPoints, equalizer: equalizer, prompt: $prompt, onPaste: paste)
    }

    private func modePicker(_ settings: SoundSettings) -> some View {
        Picker("Equaliser", selection: Binding(
            get: { settings.mode }, set: { mode in withAnimation(.snappy(duration: 0.3)) { equalizer.setMode(mode) } })
        ) {
            Text("Graphic").tag(EqualizerMode.graphic)
            Text("Parametric").tag(EqualizerMode.parametric)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityIdentifier("sound.mode")
    }

    private func compare(_ settings: SoundSettings) -> some View {
        CompareButton(isComparing: equalizer.isComparing, isEnabled: settings.isEnabled || settings.isFullSoundEnabled, equalizer: equalizer)
    }

    private func master(_ settings: SoundSettings) -> some View {
        Toggle("Equaliser", isOn: Binding(get: { settings.isEnabled }, set: { equalizer.setEnabled($0) }))
            .toggleStyle(.switch)
            .labelsHidden()
            .tint(BoomColor.accent)
            .help("Turns the whole sound processing on and off")
            .sensoryFeedback(.impact(weight: .medium), trigger: settings.isEnabled)
            .accessibilityIdentifier("sound.master")
    }

    private func fullSound(_ settings: SoundSettings) -> some View {
        SoundFullGroup(isOn: settings.isFullSoundEnabled, equalizer: equalizer)
    }

    private var separation: some View {
        SoundSeparationGroup(
            isOn: equalizer.isSpeakerSeparationEnabled, isOnOwnSpeakers: equalizer.isOnOwnSpeakers, equalizer: equalizer)
    }

    private func amplifier(_ settings: SoundSettings) -> some View {
        SoundAmplifierGroup(
            boost: settings.boost, preamp: settings.preamp, headroom: settings.headroom, isEnabled: settings.isEnabled,
            isLimiterOn: settings.isLimiterEnabled, isAutoHeadroomOn: settings.isAutoHeadroomEnabled, equalizer: equalizer)
    }

    private func tone(_ settings: SoundSettings) -> some View {
        SoundToneGroup(bass: settings.bass, treble: settings.treble, isEnabled: settings.isEnabled, equalizer: equalizer)
    }

    private func enhance(_ settings: SoundSettings) -> some View {
        SoundEnhanceGroup(deepBass: settings.deepBass, air: settings.air, isEnabled: settings.isEnabled, equalizer: equalizer)
    }

    private func stereo(_ settings: SoundSettings) -> some View {
        SoundStereoGroup(
            width: settings.width, balance: settings.balance, crossfeed: settings.crossfeed, isSpatial: settings.isSpatialEnabled,
            isHeadTracking: settings.isHeadTrackingEnabled, isHeadTrackingAvailable: equalizer.isHeadTrackingAvailable,
            isEnabled: settings.isEnabled, equalizer: equalizer)
    }

    private func output(_ settings: SoundSettings) -> some View {
        SoundOutputGroup(
            outputName: equalizer.output?.name, keepsSoundPerOutput: equalizer.keepsSoundPerOutput,
            isNormalising: settings.isLoudnessNormalizationEnabled, equalizer: equalizer)
    }

    // MARK: Import

    private func take(file: URL) {
        let isScoped = file.startAccessingSecurityScopedResource()
        defer { if isScoped { file.stopAccessingSecurityScopedResource() } }
        do {
            take(try Data(contentsOf: file, options: .mappedIfSafe), named: file.lastPathComponent)
        } catch {
            prompt = .notice(title: "The file could not be opened", message: error.localizedDescription)
        }
    }

    private func paste() {
        // Also empty when the listener does not allow the paste.
        guard let text = SoundClipboard.text, !text.isEmpty else {
            prompt = .notice(title: "Nothing to paste", message: "Copy the text of a ParametricEq file first.")
            return
        }
        take(Data(text.utf8), named: nil)
    }

    private func take(_ data: Data, named name: String?) {
        do {
            let taken = try withAnimation(.snappy(duration: 0.35)) { try equalizer.importPreset(from: data, named: name) }
            chosen = nil
            if let note = taken.note { prompt = .notice(title: "Imported “\(taken.preset.name)”", message: note) }
        } catch {
            prompt = .notice(title: "This could not be imported", message: error.localizedDescription)
        }
    }
}
