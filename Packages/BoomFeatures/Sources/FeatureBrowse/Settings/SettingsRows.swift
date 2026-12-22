import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

// The settings rows the iPhone's form (`SettingsScreen`) and the Mac's window (`BrowseSettings`) share.

/// What the song cache is, under its rows on the iPhone and in the Mac's tooltip.
let settingsCacheNote = "BoomBoom keeps every song it fetches by itself: the ones you played and the next few in your "
    + "queue. They then start at once, use no data the next time and play without a connection. "
    + "You did not have to save them, and they are not downloads in your library. "
    + "When the limit is reached, the ones played longest ago are removed."

func settingsBytes(_ count: Int64) -> String {
    let formatter = ByteCountFormatter()
    formatter.countStyle = .file
    formatter.allowsNonnumericFormatting = false
    return formatter.string(fromByteCount: count)
}

/// A row's name over its note. On the Mac the note is one line, and the tooltip has all of it.
struct SettingsNoteLabel: View {
    let title: String
    let note: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(BoomFont.itemTitle)
                .foregroundStyle(BoomColor.textPrimary)
            #if os(macOS)
            Text(note)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            #else
            Text(note)
                .font(BoomFont.itemSubtitle)
                .foregroundStyle(BoomColor.textSecondary)
            #endif
        }
        #if os(macOS)
        .help(note)
        #endif
    }
}

struct AutoplayToggle: View {
    @Environment(AppServices.self) private var services

    var body: some View {
        Toggle(isOn: Binding(
            get: { services.player.isAutoplayEnabled }, set: { services.player.isAutoplayEnabled = $0 })
        ) {
            SettingsNoteLabel(
                title: "Autoplay similar songs", note: "When the queue ends, keep playing songs like the last one.")
        }
        .tint(BoomColor.accent)
    }
}

/// The sound presets without opening the equaliser: favourites first, then the listener's own, then the rest.
struct PresetRow: View {
    @Environment(AppServices.self) private var services
    @Environment(\.boomNavigator) private var navigator

    var body: some View {
        let equalizer = services.equalizer
        let isOn = equalizer.settings.isEnabled
        let selected = equalizer.presets.first { $0.id == equalizer.selectedPresetID }
        let favourites = equalizer.favoritePresets
        let starred = Set(favourites.map(\.id))
        let own = equalizer.presets.filter { !$0.isBuiltIn && !starred.contains($0.id) }
        let builtIn = equalizer.presets.filter { $0.isBuiltIn && !starred.contains($0.id) }
        func choice(_ preset: EqualizerPreset) -> some View {
            Button {
                equalizer.select(preset)
            } label: {
                if isOn, preset.id == selected?.id {
                    Label(preset.name, systemImage: "checkmark")
                } else if starred.contains(preset.id) {
                    Label(preset.name, systemImage: "star.fill")
                } else {
                    Text(preset.name)
                }
            }
        }
        let menu = Menu {
            Button {
                equalizer.setEnabled(false)
            } label: {
                if isOn { Text("Off") } else { Label("Off", systemImage: "checkmark") }
            }
            if !favourites.isEmpty {
                Section("Favourites") { ForEach(favourites) { choice($0) } }
            }
            if !own.isEmpty {
                Section(DeviceText.title("Your presets")) { ForEach(own) { choice($0) } }
            }
            Section("Presets") { ForEach(builtIn) { choice($0) } }
            Section {
                Button(DeviceText.title("Open the equaliser"), systemImage: "slider.vertical.3") { navigator.openEqualizer() }
            }
        } label: {
            #if os(macOS)
            Text(isOn ? (selected?.name ?? "Custom") : "Off")
            #else
            HStack {
                Text("Sound preset")
                    .font(BoomFont.itemTitle)
                    .foregroundStyle(BoomColor.textPrimary)
                Spacer()
                Text(isOn ? (selected?.name ?? "Custom") : "Off")
                    .font(BoomFont.itemSubtitle)
                    .foregroundStyle(isOn ? BoomColor.accent : BoomColor.textSecondary)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(BoomColor.textTertiary)
            }
            .contentShape(Rectangle())
            #endif
        }
        #if os(macOS)
        // The form's own row: the name on the left, a pop-up button with the preset on the right.
        return LabeledContent {
            menu
                .menuStyle(.automatic)
                .buttonStyle(.automatic)
                .menuIndicator(.automatic)
                .fixedSize()
        } label: {
            Text("Sound preset")
                .font(BoomFont.itemTitle)
                .foregroundStyle(BoomColor.textPrimary)
        }
        .accessibilityIdentifier("settings.preset")
        #else
        return menu
            .accessibilityIdentifier("settings.preset")
            .accessibilityLabel("Sound preset")
            .accessibilityValue(isOn ? (selected?.name ?? "Custom") : "Off")
        #endif
    }
}

/// Downloads on a metered network, on or off.
struct DownloadsDataToggle: View {
    @Environment(AppServices.self) private var services

    var body: some View {
        let downloads = services.downloads
        Toggle(isOn: Binding(get: { downloads.isMobileDataAllowed }, set: { downloads.isMobileDataAllowed = $0 })) {
            SettingsNoteLabel(
                title: "Download \(DeviceText.overMeteredNetwork)",
                note: "Off: downloads wait for \(DeviceText.freeNetwork).")
        }
        .tint(BoomColor.accent)
        .accessibilityIdentifier("settings.downloadsMobileData")
    }
}

struct CacheLimitPicker: View {
    @Environment(AppServices.self) private var services

    var body: some View {
        let cache = services.cache
        let current = cache.limitBytes
        let choices = CacheStore.limitChoices
        Picker("Use up to", selection: Binding(get: { cache.limitBytes }, set: { cache.limitBytes = $0 })) {
            ForEach(choices.contains(current) ? choices : (choices + [current]).sorted(), id: \.self) {
                Text(settingsBytes($0)).tag($0)
            }
        }
        .font(BoomFont.itemTitle)
        .pickerStyle(.menu)
    }
}

/// Empties the song cache, after asking. The question is attached to the button that raises it, so it opens from that
/// button: attached to the whole list, it opened wherever the list happened to put it.
struct EmptyCacheButton: View {
    @Environment(AppServices.self) private var services
    @State private var isAsking = false

    var body: some View {
        let cache = services.cache
        Button(DeviceText.title("Empty the cache"), role: .destructive) { isAsking = true }
            .font(BoomFont.itemTitle)
            .disabled(cache.songCount == 0 && cache.usedBytes == 0)
            .confirmationDialog("Empty the song cache?", isPresented: $isAsking, titleVisibility: .visible) {
                Button(DeviceText.title("Empty the cache"), role: .destructive) {
                    Task { await services.cache.clear() }
                }
            } message: {
                Text("Songs start a little slower and need a connection until they are played again.")
            }
    }
}

struct ShareLogRow: View {
    /// Nothing recorded yet: the row is there, greyed.
    let hasLog: Bool

    var body: some View {
        let label = Label(DeviceText.title("Share diagnostic log"), systemImage: "square.and.arrow.up")
            .font(BoomFont.itemTitle)
        if hasLog {
            ShareLink(item: BoomTrace.fileURL) {
                label.foregroundStyle(BoomColor.textPrimary)
            }
        } else {
            label.foregroundStyle(BoomColor.textTertiary)
        }
    }
}
