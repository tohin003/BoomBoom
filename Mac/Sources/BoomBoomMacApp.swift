import AppKit
import BoomPlayer
import FeatureBrowse
import FeatureNotch
import FeaturePlayer
import SwiftUI

/// Starts the app, except a test copy (AGENTS.md rule 9) without a home folder of its own, as "Reopen" in the system's crash
/// message starts it: that one would work on the listener's real songs and play counts.
@main
enum Launch {
    @MainActor static func main() {
        if BuildInfo.isTestCopy(Bundle.main.bundleIdentifier ?? ""),
           ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] == nil { return }
        BoomBoomMacApp.main()
    }
}

/// The Mac app: one main window (it can be closed while the music plays on, and the Dock icon brings it back), the
/// equaliser in a window of its own, Settings (⌘,), the Controls menu and a player in the menu bar. The hidden tab
/// lives in a window nobody sees, and the notch's light and island in windows of their own, all made by the delegate
/// at launch.
struct BoomBoomMacApp: App {
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var delegate
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        let services = delegate.model.services
        let openWindow = openWindow
        Window("BoomBoom", id: MacAppDelegate.mainWindowID) {
            MacRootView(app: delegate)
        }
        .defaultSize(width: 1180, height: 760)
        .windowResizability(.contentMinSize)
        .commands {
            BrowseCommands()
            CommandGroup(replacing: .appInfo) {
                Button("About BoomBoom") { showAboutPanel() }
                CheckForUpdatesItem(updates: delegate.model.updates)
            }
            // The app has no help book: a Help item would only say that help is not available.
            CommandGroup(replacing: .help) {}
            PlayerMenus(links: delegate.links, services: services)
        }

        Window("Equaliser", id: MacAppDelegate.equalizerWindowID) {
            EqualizerScreen()
                .watchesOnScreen()
                .environment(services)
                .frame(minWidth: 860, minHeight: 600)
                .preferredColorScheme(.dark)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 900, height: 640)

        Settings {
            MacSettingsRoot(app: delegate)
        }

        MenuBarExtra("BoomBoom", systemImage: "music.note") {
            MenuBarPlayer(
                openApp: { delegate.showMainWindow() },
                openEqualizer: { openWindow(id: MacAppDelegate.equalizerWindowID) }, renewer: delegate.renewer)
                .environment(services)
        }
        .menuBarExtraStyle(.window)
    }
}

/// Looks for a newer version and shows the answer where the version is: the About tab of Settings.
private struct CheckForUpdatesItem: View {
    let updates: UpdateStore
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button("Check for Updates…") {
            BrowseSettings.chooseAbout()
            openSettings()
            Task { await updates.look(byHand: true) }
        }
    }
}

/// The standard About panel, with a line on what the app is.
@MainActor
func showAboutPanel() {
    let credits = NSAttributedString(
        string: "Your music on your Mac, with downloads, lyrics, an equaliser and a light that follows the song.",
        attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.secondaryLabelColor,
        ])
    NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
}

/// The player's menus, apart from the app's body: a binding made there counts as read there, and each opening of the side
/// panel had the app make its windows' environment, and with it every cover of the page, again.
private struct PlayerMenus: Commands {
    @Bindable var links: MacLinks
    let services: AppServices
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        PlayerCommands(
            services: services, panel: $links.panel, isNowPlayingOpen: $links.isNowPlayingOpen,
            openEqualizer: { openWindow(id: MacAppDelegate.equalizerWindowID) })
    }
}
