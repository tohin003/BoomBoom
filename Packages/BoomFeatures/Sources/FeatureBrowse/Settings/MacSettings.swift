#if os(macOS)
import AppKit
import BoomDesign
import BoomPlayer
import SwiftUI

/// The Settings window's tabs. The one last seen is opened again.
enum SettingsTab: String {
    case accounts, playback, notch, storage, about
}

/// Settings, as the Mac app's Settings window (⌘,) shows it: tabs along the top, each as tall as what it holds, in
/// the system's own window and form colours. The rows are the iPhone's (`SettingsRows`, `AccountsSection`).
public struct BrowseSettings: View {
    private let notchTitle: String
    private let notchRows: AnyView
    private let showDownloads: @MainActor () -> Void
    @AppStorage("settings.tab") private var tab = SettingsTab.accounts

    /// - Parameters:
    ///   - notchTitle: The name of the app's own tab (the notch's, which this package cannot import).
    ///   - showDownloads: Brings the main window forward: the Downloads page opens there.
    ///   - notchRows: That tab's rows.
    public init(
        notchTitle: String, showDownloads: @escaping @MainActor () -> Void, @ViewBuilder notchRows: () -> some View
    ) {
        self.notchTitle = notchTitle
        self.showDownloads = showDownloads
        self.notchRows = AnyView(notchRows())
    }

    /// The tab the window shows next, or at once while it is open: the one with the version and its updates.
    public static func chooseAbout() {
        UserDefaults.standard.set(SettingsTab.about.rawValue, forKey: "settings.tab")
    }

    public var body: some View {
        TabView(selection: $tab) {
            Tab("Accounts", systemImage: "person.crop.circle", value: SettingsTab.accounts) {
                page { AccountsSection() }
            }
            Tab("Playback", systemImage: "play.circle", value: SettingsTab.playback) {
                page { PlaybackRows() }
            }
            Tab(notchTitle, systemImage: "light.max", value: SettingsTab.notch) {
                page { Section { notchRows } }
            }
            Tab("Storage", systemImage: "internaldrive", value: SettingsTab.storage) {
                page { StorageRows(showDownloads: showDownloads) }
            }
            Tab("About", systemImage: "info.circle", value: SettingsTab.about) {
                page { AboutRows() }
            }
        }
        .preferredColorScheme(.dark)
    }

    /// One tab: a grouped form of one width, as tall as its rows.
    private func page(@ViewBuilder _ rows: () -> some View) -> some View {
        Form(content: rows)
            .formStyle(.grouped)
            .toggleStyle(.switch)
            .scrollDisabled(true)
            .frame(width: 560)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct PlaybackRows: View {
    @Environment(AppServices.self) private var services
    @Environment(\.boomNavigator) private var navigator

    var body: some View {
        Section { AutoplayToggle() }
        Section("Equaliser") {
            PresetRow()
            Button("Open Equaliser…") { navigator.openEqualizer() }
        }
        Section("Audio Quality") {
            VStack(alignment: .leading, spacing: 2) {
                Text(services.player.audioFormat ?? "The best stream on offer for your account is always used.")
                // Where it is going, and whether anything had to be converted on the way.
                if let output = services.player.audioOutput {
                    Text("To \(output)")
                }
            }
            .foregroundStyle(.secondary)
            .help("The best stream on offer for your account is always used.")
        }
    }
}

private struct StorageRows: View {
    let showDownloads: @MainActor () -> Void
    @Environment(AppServices.self) private var services

    var body: some View {
        let downloads = services.downloads
        let cache = services.cache
        Section {
            LabeledContent("Downloads") {
                Text("\(DownloadsMath.songs(downloads.downloaded.count)) · \(settingsBytes(downloads.totalBytes))")
                    .monospacedDigit()
                Button("Show Downloads") {
                    DownloadsRequest.shared.isWanted = true
                    showDownloads()
                }
            }
            .accessibilityIdentifier("settings.downloads")
            DownloadsDataToggle()
        }
        Section {
            LabeledContent("Used") {
                Text("\(DownloadsMath.songs(cache.songCount)) · \(settingsBytes(cache.usedBytes))")
                    .monospacedDigit()
            }
            CacheLimitPicker()
            EmptyCacheButton()
        } header: {
            Text("Song Cache")
        } footer: {
            Text("Songs played or coming up, kept to start at once and play offline.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .help(settingsCacheNote)
        }
        .task { await services.cache.refresh() }
    }
}

private struct AboutRows: View {
    @State private var hasLog = false

    var body: some View {
        Section {
            VStack(spacing: 4) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 80, height: 80)
                    .accessibilityHidden(true)
                Text("BoomBoom")
                    .font(.title2.bold())
                Text("Version \(BuildInfo.version) (\(BuildInfo.build))")
                    .foregroundStyle(.secondary)
                Text("Your music on your Mac, with downloads, lyrics, an equaliser and a light that follows the song.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
        Section { UpdateRows() }
        Section {
            ShareLogRow(hasLog: hasLog)
        } footer: {
            Text(hasLog
                ? "A short record of what the app did lately. It holds no account details."
                : "Nothing has been recorded yet.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .task { hasLog = FileManager.default.fileExists(atPath: BoomTrace.fileURL.path) }
    }
}
#endif
