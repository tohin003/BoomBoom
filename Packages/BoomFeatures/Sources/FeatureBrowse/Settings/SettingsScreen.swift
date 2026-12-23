import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

#if os(iOS)
/// The iPhone's settings, reached from the account button: the accounts (`AccountsSection`), playback, the songs kept
/// on the phone, and the app, in one form. The Mac's window (`BrowseSettings`) shares the rows.
struct SettingsScreen: View {
    @Environment(AppServices.self) private var services
    @Environment(\.boomNavigator) private var navigator
    @State private var expiry: Date?
    @State private var remindersRefused = false
    @State private var hasLog = false

    var body: some View {
        Form {
            AccountsSection()
            playbackSection
            downloadsSection
            storageSection
            aboutSection
        }
        .formStyle(.grouped)
        .navigationTitle("Account and settings")
        .inlineTitle()
        .task {
            expiry = BuildExpiry.expirationDate()
            remindersRefused = await BuildExpiryReminder.isRefused()
            hasLog = FileManager.default.fileExists(atPath: BoomTrace.fileURL.path)
            await services.cache.refresh()
        }
    }

    // MARK: Playback

    private var playbackSection: some View {
        Section {
            AutoplayToggle()
            Button {
                navigator.openEqualizer()
            } label: {
                HStack {
                    Text("Equaliser and amplifier")
                        .font(BoomFont.itemTitle)
                        .foregroundStyle(BoomColor.textPrimary)
                    Spacer()
                    Text(services.equalizer.settings.isEnabled ? "On" : "Off")
                        .font(BoomFont.itemSubtitle)
                        .foregroundStyle(
                            services.equalizer.settings.isEnabled ? BoomColor.accent : BoomColor.textSecondary)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(BoomColor.textTertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressButtonStyle())
            PresetRow()
            VStack(alignment: .leading, spacing: 4) {
                SettingsNoteLabel(
                    title: "Audio quality", note: "The best stream on offer for your account is always used.")
                if let format = services.player.audioFormat {
                    Text(format)
                        .font(BoomFont.itemSubtitle)
                        .foregroundStyle(BoomColor.accent)
                }
                // Where it is going, and whether anything had to be converted on the way.
                if let output = services.player.audioOutput {
                    Text("To \(output)")
                        .font(BoomFont.itemSubtitle)
                        .foregroundStyle(BoomColor.textSecondary)
                }
            }
            .padding(.vertical, 2)
        } header: {
            Text("Playback")
        }
    }

    // MARK: Downloads

    private var downloadsSection: some View {
        let downloads = services.downloads
        return Section {
            NavigationLink(value: BrowseRoute.downloads) {
                HStack {
                    Text("Downloads")
                        .font(BoomFont.itemTitle)
                        .foregroundStyle(BoomColor.textPrimary)
                    Spacer()
                    Text("\(DownloadsMath.songs(downloads.downloaded.count)) · \(settingsBytes(downloads.totalBytes))")
                        .font(BoomFont.itemSubtitle.monospacedDigit())
                        .foregroundStyle(BoomColor.textSecondary)
                }
            }
            .accessibilityIdentifier("settings.downloads")
            DownloadsDataToggle()
        } header: {
            Text("Downloads")
        } footer: {
            Text("Downloads are yours: they stay until you remove them. The cache below is kept by the app and trims "
                + "itself.")
        }
    }

    // MARK: Storage

    private var storageSection: some View {
        let cache = services.cache
        return Section {
            valueRow("Songs in the cache", "\(cache.songCount)")
            valueRow("Space used", settingsBytes(cache.usedBytes))
            CacheLimitPicker()
            EmptyCacheButton()
        } header: {
            Text(DeviceText.title("Automatic song cache"))
        } footer: {
            Text(settingsCacheNote)
        }
    }

    // MARK: About

    private var aboutSection: some View {
        Section {
            valueRow("Version", "\(BuildInfo.version) (\(BuildInfo.build))")
            UpdateRows()
            if let expiry {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("This build expires")
                            .font(BoomFont.itemTitle)
                            .foregroundStyle(BoomColor.textPrimary)
                        Spacer()
                        Text(expiry.formatted(date: .abbreviated, time: .omitted))
                            .font(BoomFont.itemSubtitle)
                            .foregroundStyle(expiry < .now ? BoomColor.destructive : BoomColor.textSecondary)
                    }
                    Text("Your Mac renews it automatically while it is nearby.")
                        .font(BoomFont.itemSubtitle)
                        .foregroundStyle(BoomColor.textSecondary)
                }
                .padding(.vertical, 2)
                if expiry > .now {
                    if remindersRefused {
                        Text("Notifications are off for BoomBoom, so it cannot remind you before the build expires.")
                            .font(BoomFont.itemSubtitle)
                            .foregroundStyle(BoomColor.textSecondary)
                    } else if BuildExpiry.reminderMoment(for: expiry) > .now {
                        valueRow("Reminder", BuildExpiryReminder.format(BuildExpiry.reminderMoment(for: expiry)))
                    }
                }
            }
            ShareLogRow(hasLog: hasLog)
        } header: {
            Text("About")
        } footer: {
            Text(hasLog
                ? "A short record of what the app did lately. It holds no account details."
                : "Nothing has been recorded yet.")
        }
    }

    // MARK: Pieces

    private func valueRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .font(BoomFont.itemTitle)
                .foregroundStyle(BoomColor.textPrimary)
            Spacer()
            Text(value)
                .font(BoomFont.itemSubtitle.monospacedDigit())
                .foregroundStyle(BoomColor.textSecondary)
        }
        .accessibilityElement(children: .combine)
    }
}
#endif
