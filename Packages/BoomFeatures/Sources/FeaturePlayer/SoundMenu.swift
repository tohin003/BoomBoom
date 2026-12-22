import BoomDesign
import BoomPlayer
import SwiftUI
import UniformTypeIdentifiers

/// What the equaliser's screen asks or tells the listener. One thing at a time.
enum SoundPrompt: Equatable {
    case naming
    case renaming(id: String, name: String)
    case resetting
    case choosingFile
    case exporting
    /// What came of an import that was not taken as it was.
    case notice(title: String, message: String)
}

/// The name of the sound that plays, as a menu: the starred sounds, the built-in ones, the listener's own, and what can be
/// done with them.
struct SoundMenu: View {
    let presets: [EqualizerPreset]
    let favoriteIDs: [String]
    let selectedID: String?
    let hasPoints: Bool
    /// In Parametric, with dots the listener made: these can be given up for the sliders' sound.
    let hasOwnPoints: Bool
    let equalizer: EqualizerStore
    @Binding var prompt: SoundPrompt?
    let onPaste: () -> Void

    private var selected: EqualizerPreset? { presets.first { $0.id == selectedID } }

    var body: some View {
        let own = presets.filter { !$0.isBuiltIn }
        Menu {
            section("Favourites", presets.filter { favoriteIDs.contains($0.id) })
            section(DeviceText.title("Built in"), presets.filter { $0.isBuiltIn && !favoriteIDs.contains($0.id) })
            section(DeviceText.title("My sounds"), own.filter { !favoriteIDs.contains($0.id) })
            Section {
                if let selected { starButton(selected) }
                Button(DeviceText.title("Save as…"), systemImage: "plus") { prompt = .naming }
                    .accessibilityIdentifier("sound.preset.save")
                if !own.isEmpty {
                    Menu(DeviceText.title("Edit my sounds"), systemImage: "pencil") {
                        ForEach(own) { preset in
                            Menu(preset.name) {
                                starButton(preset)
                                Button("Rename…", systemImage: "pencil") { prompt = .renaming(id: preset.id, name: preset.name) }
                                Button(DeviceText.title("Replace with the current sound"), systemImage: "square.and.arrow.down") {
                                    equalizer.overwritePreset(id: preset.id)
                                }
                                Button("Delete", systemImage: "trash", role: .destructive) { equalizer.deletePreset(id: preset.id) }
                            }
                        }
                    }
                }
            }
            Section {
                Menu("Import", systemImage: "square.and.arrow.down") {
                    Button(DeviceText.title("From a file…"), systemImage: "doc") { prompt = .choosingFile }
                    Button("Paste", systemImage: "doc.on.clipboard", action: onPaste)
                    if let source = URL(string: "https://autoeq.app") {
                        Section("Equalizer APO ParametricEq files") {
                            Link(DeviceText.title("Find your headphones at autoeq.app"), destination: source)
                        }
                    }
                }
                Menu("Export", systemImage: "square.and.arrow.up") {
                    Button(DeviceText.title("To a file…"), systemImage: "doc") { prompt = .exporting }
                    Button("Copy", systemImage: "doc.on.doc") { SoundClipboard.text = equalizer.pointsAsText }
                }
                .disabled(!hasPoints)
            }
            Section {
                if hasOwnPoints {
                    Button(DeviceText.title("Start again from the sliders"), systemImage: "slider.vertical.3") {
                        withAnimation(.snappy(duration: 0.35)) { equalizer.startAgainFromBands() }
                    }
                    .accessibilityIdentifier("sound.startAgain")
                }
                Button("Reset…", systemImage: "arrow.counterclockwise") { prompt = .resetting }
                    .accessibilityIdentifier("sound.reset")
            }
        } label: {
            #if os(macOS)
            Text(selected?.name ?? "Custom")
            #else
            HStack(spacing: 6) {
                Text(selected?.name ?? "Custom").lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: BoomMetrics.minimumTarget)
            .contentShape(.capsule)
            #endif
        }
        .menuOrder(.fixed)
        .tint(.primary)
        .help("Chooses, saves, imports and exports sounds")
        .accessibilityLabel("Sound")
        .accessibilityValue(selected?.name ?? "Custom")
        .accessibilityIdentifier("sound.presets")
    }

    @ViewBuilder private func section(_ title: String, _ presets: [EqualizerPreset]) -> some View {
        if !presets.isEmpty {
            Section(title) {
                ForEach(presets) { preset in
                    Toggle(preset.name, isOn: Binding(get: { preset.id == selectedID }, set: { _ in
                        withAnimation(.snappy(duration: 0.35)) { equalizer.select(preset) }
                    }))
                    .accessibilityIdentifier("sound.preset.\(preset.id)")
                }
            }
        }
    }

    private func starButton(_ preset: EqualizerPreset) -> some View {
        let isStarred = favoriteIDs.contains(preset.id)
        return Button(
            DeviceText.title(isStarred ? "Remove from favourites" : "Add to favourites"), systemImage: isStarred ? "star.slash" : "star"
        ) { equalizer.setFavorite(!isStarred, presetID: preset.id) }
            .accessibilityIdentifier("sound.preset.star")
    }
}

/// Held: the song as it was made. Let go: the settings again.
struct CompareButton: View {
    let isComparing: Bool
    let isEnabled: Bool
    let equalizer: EqualizerStore

    var body: some View {
        // The press itself does the work (`HoldStyle`), so there is nothing left to do on release.
        Button("Compare") {}
            .buttonStyle(HoldStyle(isOn: isComparing) { equalizer.setComparing($0) })
            .disabled(!isEnabled)
            .help("Hold to hear the original")
            .accessibilityValue(isComparing ? "Hearing the original" : "Off")
            .accessibilityHint("Switches between the original and your sound")
            .accessibilityAction { equalizer.setComparing(!equalizer.isComparing) }
            .accessibilityIdentifier("sound.original")
    }

    private struct HoldStyle: ButtonStyle {
        let isOn: Bool
        let onHold: @MainActor (Bool) -> Void
        @Environment(\.isEnabled) private var isEnabled
        #if os(macOS)
        private let isPhone = false
        #else
        private let isPhone = true
        #endif

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .foregroundStyle(isOn ? AnyShapeStyle(.black) : AnyShapeStyle(isEnabled ? .primary : .tertiary))
                .padding(.horizontal, isPhone ? 16 : 12)
                .frame(minHeight: BoomMetrics.minimumTarget)
                .background(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.clear), in: .capsule)
                .contentShape(.capsule)
                .onChange(of: configuration.isPressed) { _, isPressed in onHold(isPressed) }
        }
    }
}

@MainActor
enum SoundClipboard {
    static var text: String? {
        get {
            #if os(macOS)
            NSPasteboard.general.string(forType: .string)
            #else
            UIPasteboard.general.string
            #endif
        }
        set {
            #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(newValue ?? "", forType: .string)
            #else
            UIPasteboard.general.string = newValue
            #endif
        }
    }
}

/// A text file on its way out.
struct SoundFile: FileDocument {
    static let readableContentTypes = [UTType.plainText]
    let text: String

    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self)
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: Data(text.utf8)) }
}

/// The alerts and file panels behind `SoundPrompt`.
struct SoundPrompts: ViewModifier {
    @Binding var prompt: SoundPrompt?
    let equalizer: EqualizerStore
    let onFile: (URL) -> Void
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .alert(title, isPresented: isAlertShown, presenting: prompt) { prompt in
                switch prompt {
                case .naming:
                    TextField("Name", text: $name)
                    Button("Save") { equalizer.saveCurrentAsPreset(named: name) }
                    Button("Cancel", role: .cancel) {}
                case .renaming(let id, _):
                    TextField("Name", text: $name)
                    Button("Rename") { equalizer.renamePreset(id: id, to: name) }
                    Button("Cancel", role: .cancel) {}
                case .resetting:
                    Button(DeviceText.title("Reset everything"), role: .destructive) {
                        withAnimation(.snappy(duration: 0.35)) { equalizer.reset() }
                    }
                    .accessibilityIdentifier("sound.reset.confirm")
                    Button("Cancel", role: .cancel) {}
                case .notice, .choosingFile, .exporting:
                    Button("OK") {}
                }
            } message: { prompt in
                switch prompt {
                case .naming: Text("Keeps the whole sound as it is now: the curve, amplifier, tone, enhance and stereo.")
                case .resetting: Text("The curve, amplifier, tone, enhance and stereo go back to their defaults. Saved sounds stay.")
                case .notice(_, let message): Text(message)
                case .renaming, .choosingFile, .exporting: EmptyView()
                }
            }
            .onChange(of: prompt) { _, prompt in
                if case .renaming(_, let old) = prompt { name = old } else if prompt == .naming { name = "" }
            }
            .fileImporter(isPresented: isShown(.choosingFile), allowedContentTypes: [.text, .data]) { result in
                if case .success(let url) = result { onFile(url) }
            }
            .fileExporter(
                isPresented: isShown(.exporting), document: SoundFile(text: prompt == .exporting ? equalizer.pointsAsText : ""),
                contentType: .plainText, defaultFilename: "\(exportName) ParametricEQ"
            ) { result in
                if case .failure(let error) = result {
                    prompt = .notice(title: "The file could not be saved", message: error.localizedDescription)
                }
            }
    }

    private var exportName: String { equalizer.presets.first { $0.id == equalizer.selectedPresetID }?.name ?? "BoomBoom" }

    private var title: String {
        switch prompt {
        case .naming: DeviceText.title("Save this sound")
        case .renaming: DeviceText.title("Rename this sound")
        case .resetting: DeviceText.title("Reset the sound?")
        case .notice(let title, _): title
        case .choosingFile, .exporting, nil: ""
        }
    }

    private var isAlertShown: Binding<Bool> {
        Binding(
            get: { prompt != nil && prompt != .choosingFile && prompt != .exporting },
            set: { if !$0 { prompt = nil } })
    }

    private func isShown(_ what: SoundPrompt) -> Binding<Bool> {
        Binding(get: { prompt == what }, set: { if !$0, prompt == what { prompt = nil } })
    }
}
