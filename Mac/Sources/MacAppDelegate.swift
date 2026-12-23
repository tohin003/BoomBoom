import AppKit
import BoomModels
import BoomPlayer
import FeatureBrowse
import FeatureNotch
import FeaturePlayer
import RenewerKit
import SwiftUI
import WebKit

/// The Mac app's lifetime. Closing the main window leaves the app running and the music playing; the Dock icon
/// brings the window back; ⌘Q quits. The hidden tab, the player and the stores start at launch, not with a window.
@MainActor
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    static let mainWindowID = "main"
    static let equalizerWindowID = "equalizer"

    let model = AppModel()
    let links = MacLinks()
    /// Renews the iPhone app's 7-day signing from the menu bar panel. Nil in a copy Mac/install.sh did not put in place.
    let renewer = RenewalDiagnostics.scripted
        ?? AppConfiguration.installed().map { RenewerModel(configuration: $0, host: .boomBoom(.standard)) }
    /// SwiftUI's way to open the main window again, handed over by the window when it first appears.
    var openMainWindow: (() -> Void)?

    private(set) var notch: NotchController?
    private var tabWindow: HiddenTabWindow?
    private var activity: NSObjectProtocol?
    private var diagnostics: MacDiagnostics?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The diagnostic lines ("BOOM …") arrive as they are printed when the output goes to a file.
        setvbuf(stdout, nil, _IOLBF, 0)
        // Dark like the iPhone app, menus, alerts and sheets included.
        NSApp.appearance = NSAppearance(named: .darkAqua)
        tabWindow = HiddenTabWindow(hosting: model.browser.webView)
        model.start()
        let notch = NotchController(services: model.services, openApp: { [weak self] in self?.showMainWindow() })
        notch.start()
        self.notch = notch
        // The music is fetched and played with every window closed or hidden. Without this, App Nap would slow
        // the app's timers down then; idle sleep stays allowed (playing audio holds the Mac awake by itself).
        activity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep, reason: "Fetches and plays music")
        renewer?.start()
        if Diagnostics.looksForUpdates { model.updates.start() }
        diagnostics = MacDiagnostics(app: self)
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.updates.quit()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // The window opens at every launch, as Music's does: restored, a window closed before the app quit stayed
        // closed, and the app came up with nothing but its Dock icon.
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
    }

    /// The Dock icon: the hidden tab's window always counts as a visible one, so AppKit would do nothing by itself.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return false
    }

    /// Brings the main window forward, opening it again when it was closed. Also for the menu bar item and the
    /// notch, which open the app.
    func showMainWindow() {
        NSApp.activate()
        openMainWindow?()
    }

    /// The Dock icon's menu: the song playing, then Play or Pause, Next and Previous.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let player = model.services.player
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let song = player.current {
            let title = NSMenuItem(title: song.title, action: nil, keyEquivalent: "")
            title.isEnabled = false
            menu.addItem(title)
            let artist = NSMenuItem(title: song.artistLine, action: nil, keyEquivalent: "")
            artist.isEnabled = false
            menu.addItem(artist)
            menu.addItem(.separator())
        }
        let hasSong = player.current != nil
        let items: [(String, Selector, Bool)] = [
            (player.isPlayingOrAboutTo ? "Pause" : "Play", #selector(dockPlayPause), hasSong),
            ("Next", #selector(dockNext), player.hasNext),
            ("Previous", #selector(dockPrevious), hasSong),
        ]
        for (title, action, isEnabled) in items {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = isEnabled
            menu.addItem(item)
        }
        return menu
    }

    @objc private func dockPlayPause() { model.services.player.togglePlayPause() }
    @objc private func dockNext() { model.services.player.next() }
    @objc private func dockPrevious() { model.services.player.previous() }

    /// The services the windows show: the app's own, or the previews' made-up account (`-BoomMadeUpAccount`).
    var windowServices: AppServices { MacDiagnostics.madeUpServices ?? model.services }

    /// The main window, while it is open.
    var mainWindow: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(Self.mainWindowID) == true && $0.isVisible }
    }
}

/// What the main window shows that the app's menus and its other windows change: a page asked for from outside it
/// (the Settings window), the side panel's tab, and the full Now Playing.
@MainActor
@Observable
final class MacLinks {
    var pageToOpen: BrowseEndpoint?
    /// Up Next, Lyrics or Related in the window's side panel; nil while it is closed.
    var panel: NowPlayingPanel?
    var isNowPlayingOpen: Bool {
        get { nowPlaying != .none }
        set { nowPlaying = nowPlaying.next(.asked(open: newValue)) }
    }
    /// How far the full Now Playing covers the window.
    private(set) var nowPlaying = WindowCover.none

    func nowPlayingArrived() { nowPlaying = nowPlaying.next(.arrived) }
}

/// The window the hidden tab lives in. WebKit runs a page properly only in a window; this one is fully transparent,
/// lets every click through, sits on every Space, is left out of the Window menu, Mission Control and ⌘`, and stays
/// put when the app is hidden (⌘H), so the tab keeps fetching music whatever happens to the app's own windows.
/// The tab's web view is replaced when the listener switches accounts; the browser puts the new one where the old
/// one was, so it lands in this window too.
final class HiddenTabWindow: NSWindow {
    init(hosting webView: WKWebView) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 300), styleMask: [.borderless],
            backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        alphaValue = 0
        ignoresMouseEvents = true
        hasShadow = false
        canHide = false
        isExcludedFromWindowsMenu = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 300))
        contentView = host
        host.addSubview(webView)
        orderBack(nil)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

