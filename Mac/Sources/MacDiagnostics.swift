import AppKit
import BoomDesign
import BoomModels
import BoomPlayer
import FeatureBrowse
import FeaturePlayer
import SwiftUI
import Synchronization
import WebKit
@_spi(Demo) import FeatureNotch

/// For checking the Mac app from the command line without touching the pointer or the keyboard (the shared ones are
/// in `Diagnostics`):
///   -BoomWindowSize <W>x<H> | max   gives the main window that size (points) when it opens; max fills the screen
///   -BoomResize <W>x<H>@<seconds>,... gives the main window that size at each of those moments
///   -BoomWindowIDs 1                 prints the app's visible windows and their numbers ("BOOM windows"), for
///                                    `screencapture -l <number>`
///   -BoomHideAfter <seconds>         closes the main window and hides the app, as ⌘W then ⌘H would
///   -BoomKeys <key>@<seconds>,...    presses ⌘<key> in the app's own menus at those moments (f, r, [ …; right
///                                    and left are ⌘→ and ⌘←, space is Space alone)
///   -BoomMenus 1                     prints the menu bar's items and their shortcuts
///   -BoomControls <item>@<s>,...     chooses that item of the Controls menu at that moment, printing the player
///                                    before and after ("Play" stands for Play or Pause; "Repeat>This Song" a
///                                    submenu's item)
///   -BoomNotch 1                     prints the notch's windows, its events and the light's levels each second
///   -BoomIsland <open>@<close>       opens the notch's island at one moment and closes it at the other
///   -BoomNotchClick <what>@<s>,...   puts on the app's own event queue a click on the notch (notch), one well below the
///                                    island (outside), the Escape key (escape) or a click on the island's Play/Pause
///                                    button (pause), without moving the pointer; prints who is in front and who has
///                                    the keyboard before and after
///   -BoomMenuBar <open>@<close>      finds the menu bar item, and shows its panel's view in a stand-in window
///                                    (behind all others) between those moments, printing its window number; then
///                                    orders it out and keeps it, as the real panel's window is kept
///   -BoomDockMenu <seconds>          prints the Dock menu's items at that moment
///   -BoomReopenAfter <seconds>       opens the main window again as the Dock icon does (without bringing the app
///                                    forward)
///   -BoomType <text>@<seconds>,...   types the text into the main window as the keyboard would (events posted to
///                                    the app's own queue; ← and → are ⌘← and ⌘→, and a leading ∅ first takes the
///                                    keyboard from any text field), then prints the field being typed in, its caret
///                                    and the player
///   -BoomWindowDo <id>:<what>@<s>,... at that moment minimises (mini) or restores (demini) the app's window whose
///                                    identifier starts so, or hides (hide) or shows again (unhide) the whole app,
///                                    without bringing it forward
///   -BoomMeterRate 1                 prints each second how often the output meter changed and whether the
///                                    equaliser's window can be seen
///   -BoomDraw <folder>@<s>,<s>...    writes each of the app's windows and sheets as it draws itself to a picture in
///                                    that folder at those moments (for windows on another Space and sheets, which
///                                    cannot be captured from outside)
///   -BoomScroll <fraction>@<s>,...   scrolls each window's page that far down (0 top, 1 bottom) at that moment
///   -BoomScrollTest <what>@<s>,...   scrolls as fingers on a trackpad do and measures it (see `MacScrollTest`)
///   -BoomMotionTest <what>@<s>,...   makes one of the window's movements and measures it (see `MacMotionTest`)
///   -BoomPreviewHistory <seconds>    shows History on the previews' made-up account and songs in a window of its own
///                                    (behind all others): the real one needs a signed-in account
///   -BoomClose <window id>@<seconds> closes the app's window whose identifier starts so (equalizer, main), or with
///                                    nowplaying the full Now Playing
///   -BoomOpenPage <seconds>          asks the main window for the playing song's artist (or album) page, as a link
///                                    in another window does
///   -BoomStalls 1                    prints each second how slowly the main thread answered ("BOOM main slowest=…"),
///                                    from another thread, so a hung main thread still shows
///   -BoomVideoAssumeVisible 1        counts an open window as seen even when others cover it whole (test windows stay
///                                    behind the work of whoever uses the Mac)
///   -BoomNotchStrip 1                counts every window as meeting the black strip beside the notch, as in full screen
///   -BoomHandsOff 1                  lets every click through the app's windows to whatever is under them
///   -BoomVideoCounterpart <songId>=<videoId>[@<songStart>:<videoStart>:<length>,...]
///                                    gives that song a linked video (for runs without an account), mapped by those
///                                    stretches in seconds
///   -BoomVideoSteps <step>@<s>,...   at each moment opens a track with its radio (open:<videoId>), chooses Song or
///                                    Video (song, video), seeks (seek:<seconds>), pauses, plays or skips (pause, play,
///                                    next), printing the sound's place and the video's state just before, just after
///                                    and a second after ("BOOM video step …")
///   -BoomMadeUpAccount 1             the windows show the previews' made-up account and data (signed in, no network,
///                                    a silent player) instead of the app's own
///   -BoomMadeUpLatency <ms>          the made-up account answers after that long (100-300 ms otherwise), to see pages
///                                    still loading
///   -BoomSidebar <row>@<s>,...       chooses the main window's sidebar row at that place (from 1, headings not
///                                    counted: 1 Home, 2 Explore, 3-7 the library, 8 Downloads, 9 My Top 100,
///                                    10 History, then signed in 11 Liked Music and the playlists) at that moment,
///                                    through the list's own selection as a click does
///   -BoomSteps <step>@<s>,...        at that moment: open:<album|artist|playlist>:<id> opens that page as a link in
///                                    another window does; panel:<upNext|lyrics|related|none> opens the side panel on
///                                    that tab or closes it; nowplaying:<on|off> opens or closes the full Now Playing;
///                                    play plays the account's Liked Music; menu:<title> chooses that item of the app's
///                                    own menu; fullscreen takes the main window into or
///                                    out of full screen, bringing the app forward (only while nobody uses the Mac;
///                                    -AppleMenuBarVisibleInFullscreen 1 keeps the menu bar shown there);
///                                    split:<sidebar>:<panel> moves the edges of the sidebar and the side panel to
///                                    those widths as a pointer dragging them does, and prints the widths they end at
///                                    (0 leaves one alone); sidebarbutton says whether the toolbar has the sidebar's
///                                    button and chooses the View menu's Show or Hide Sidebar when it is enabled;
///                                    click:<label> clicks the control with that accessibility label in the main window
///                                    (Sidebar stands for the toolbar's Show or Hide Sidebar) and prints the view that
///                                    took the click; for the sidebar's button also the sidebar's width and the button's
///                                    label, before and once it rests
@MainActor
final class MacDiagnostics {
    /// The made-up account's services, for `-BoomMadeUpAccount`.
    static let madeUpServices: AppServices? = UserDefaults.standard.bool(forKey: "BoomMadeUpAccount")
        ? AppServices.preview(api: PreviewMusicAPI(latency: madeUpLatency), account: PreviewMusicAPI.previewAccount)
        : nil

    private static var madeUpLatency: ClosedRange<Int> {
        let milliseconds = UserDefaults.standard.integer(forKey: "BoomMadeUpLatency")
        return milliseconds > 0 ? milliseconds...milliseconds : 100...300
    }

    private weak var app: MacAppDelegate?
    private var tasks: [Task<Void, Never>] = []
    private var previewWindow: NSWindow?
    private var scrollTest: MacScrollTest?
    private var motionTest: MacMotionTest?

    init?(app: MacAppDelegate) {
        let defaults = UserDefaults.standard
        let keys = [
            "BoomWindowSize", "BoomResize", "BoomWindowIDs", "BoomHideAfter", "BoomKeys", "BoomMenus", "BoomControls",
            "BoomNotch", "BoomIsland", "BoomNotchClick", "BoomMenuBar", "BoomDockMenu", "BoomReopenAfter", "BoomOpenPage", "BoomType", "BoomClose",
            "BoomDraw", "BoomScroll", "BoomPreviewHistory", "BoomWindowDo", "BoomMeterRate", "BoomStalls",
            "BoomVideoAssumeVisible", "BoomHandsOff", "BoomVideoCounterpart", "BoomVideoSteps", "BoomMadeUpAccount",
            "BoomSidebar", "BoomSteps", "BoomScrollTest", "BoomMotionTest", "BoomNotchStrip",
        ]
        guard keys.contains(where: { defaults.object(forKey: $0) != nil }) else { return nil }
        self.app = app
        if defaults.bool(forKey: "BoomStalls") { MainThreadWatch().start() }
        video(app, defaults)
        if let spec = defaults.string(forKey: "BoomWindowSize") {
            // A second in, SwiftUI has opened the window and given it its own size: this one comes after.
            tasks.append(Task { [weak app] in
                try? await Task.sleep(for: .seconds(1))
                if let window = app?.mainWindow { Self.size(window, to: spec) }
            })
        }
        for step in (defaults.string(forKey: "BoomResize") ?? "").split(separator: ",") {
            let parts = step.split(separator: "@")
            guard parts.count == 2, let at = Double(parts[1]) else { continue }
            tasks.append(Task { [weak app] in
                try? await Task.sleep(for: .seconds(at))
                if let window = app?.mainWindow { Self.size(window, to: String(parts[0])) }
            })
        }
        if let spec = defaults.string(forKey: "BoomDraw"), let mark = spec.lastIndex(of: "@") {
            let folder = URL(fileURLWithPath: String(spec[..<mark]))
            for (index, at) in spec[spec.index(after: mark)...].split(separator: ",").compactMap({ Double($0) }).enumerated() {
                tasks.append(Task {
                    try? await Task.sleep(for: .seconds(at))
                    for window in NSApp.windows where window.isVisible && window.alphaValue > 0 && window.canBecomeKey {
                        let drawn = await Self.draw(window, into: folder, suffix: index == 0 ? "" : "-\(index + 1)")
                        print("BOOM drew \(drawn ?? "nothing for \(window.windowNumber)")")
                    }
                })
            }
        }
        let historyAt = defaults.double(forKey: "BoomPreviewHistory")
        if historyAt > 0 {
            // History is the account's own: without one, a stand-in window (behind all others) shows the page on the
            // previews' made-up account and songs.
            tasks.append(Task {
                try? await Task.sleep(for: .seconds(historyAt))
                let api = PreviewMusicAPI(delays: false)
                let services = AppServices.preview(api: api, account: PreviewMusicAPI.previewAccount)
                let window = NSWindow(
                    contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled, .closable],
                    backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.identifier = NSUserInterfaceItemIdentifier("previewHistory")
                window.title = "History (made-up account)"
                // The window's own page styling (`pageControls`, which is internal to FeatureBrowse).
                window.contentView = NSHostingView(rootView: NavigationStack {
                    HistoryScreen().buttonStyle(.borderless).menuStyle(.button).menuIndicator(.hidden)
                }
                .environment(services).frame(width: 900, height: 700))
                window.orderBack(nil)
                print("BOOM preview history window=\(window.windowNumber)")
                self.previewWindow = window
            })
        }
        for step in (defaults.string(forKey: "BoomScroll") ?? "").split(separator: ",") {
            let parts = step.split(separator: "@")
            guard parts.count == 2, let fraction = Double(parts[0]), let at = Double(parts[1]) else { continue }
            tasks.append(Task {
                try? await Task.sleep(for: .seconds(at))
                for window in NSApp.windows where window.isVisible && window.canBecomeKey {
                    // The window's page: its tallest scroll view.
                    guard let view = window.contentView,
                          let scroll = Self.all(NSScrollView.self, in: view).max(by: {
                              ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0)
                          }),
                          let document = scroll.documentView else { continue }
                    let room = max(0, document.frame.height - scroll.contentView.bounds.height)
                    scroll.contentView.scroll(to: NSPoint(x: 0, y: room * fraction))
                    scroll.reflectScrolledClipView(scroll.contentView)
                    print("BOOM scrolled \(window.identifier?.rawValue ?? window.title) to \(Int(room * fraction)) of \(Int(room))")
                }
            })
        }
        if defaults.bool(forKey: "BoomWindowIDs") {
            tasks.append(Task {
                var last = ""
                while !Task.isCancelled {
                    let line = "BOOM windows " + NSApp.windows.filter { $0.isVisible && $0.alphaValue > 0 }
                        .map { "\($0.identifier?.rawValue ?? $0.title)=\($0.windowNumber)" + ($0.sharingType == .none ? "(unshared)" : "") }
                        .joined(separator: " ")
                    if line != last { print(line) }
                    last = line
                    try? await Task.sleep(for: .seconds(1))
                }
            })
        }
        let hideAfter = defaults.double(forKey: "BoomHideAfter")
        if hideAfter > 0 {
            tasks.append(Task { [weak app] in
                try? await Task.sleep(for: .seconds(hideAfter))
                app?.mainWindow?.performClose(nil)
                NSApp.hide(nil)
                print("BOOM closed the main window and hid the app")
            })
        }
        for step in (defaults.string(forKey: "BoomKeys") ?? "").split(separator: ",") {
            let parts = step.split(separator: "@")
            guard parts.count == 2, let key = parts.first.map(String.init), let at = Double(parts[1]) else { continue }
            tasks.append(Task { [weak app] in
                try? await Task.sleep(for: .seconds(at))
                let before = app?.model.services.player.status
                let result = Self.press(key, in: app?.mainWindow)
                try? await Task.sleep(for: .milliseconds(1500))
                print("BOOM key \(key) handled=\(result) player \(before.map { "\($0)" } ?? "-") -> "
                    + "\(app.map { "\($0.model.services.player.status) song=\($0.model.services.player.current?.videoId ?? "-")" } ?? "-")")
            })
        }
        more(app, defaults)
        scrollTest = MacScrollTest(services: Self.madeUpServices) { [weak app] in app?.mainWindow }
        motionTest = MacMotionTest(app: app, madeUp: Self.madeUpServices)
        if defaults.bool(forKey: "BoomMenus") {
            tasks.append(Task {
                try? await Task.sleep(for: .seconds(5))
                for menu in NSApp.mainMenu?.items ?? [] {
                    let shown = (menu.submenu?.items ?? []).filter { !$0.isSeparatorItem && !$0.isHidden }
                    let entries = shown.map { item in
                        item.keyEquivalent.isEmpty ? item.title : "\(item.title) [\(Self.keys(item))]"
                    }
                    print("BOOM menu \(menu.title): \(entries.joined(separator: " | "))")
                }
            })
        }
    }

    /// The switches for test runs of the windows and of full Now Playing's video.
    private func video(_ app: MacAppDelegate, _ defaults: UserDefaults) {
        if defaults.bool(forKey: "BoomVideoAssumeVisible") { countsCoveredWindowsAsSeen = true }
        if defaults.bool(forKey: "BoomNotchStrip") { countsWindowsAsMeetingNotchStrip = true }
        if defaults.bool(forKey: "BoomHandsOff") {
            tasks.append(Task {
                while !Task.isCancelled {
                    for window in NSApp.windows { window.ignoresMouseEvents = true }
                    try? await Task.sleep(for: .seconds(1))
                }
            })
        }
        guard let store = app.model.services.video else { return }
        store.madeUp = Self.madeUpVersion(defaults.string(forKey: "BoomVideoCounterpart"))
        guard let text = defaults.string(forKey: "BoomVideoSteps") else { return }
        let player = app.model.services.player
        let engine = app.model.runtime.engine
        func printStep(_ label: String) {
            print(String(
                format: "BOOM video step %@: position=%.3f heard=%.3f status=%@ track=%@ state=%@", label,
                engine.position, engine.heardPosition, "\(player.status)", player.current?.videoId ?? "-",
                VideoStore.describe(store.state)))
        }
        let steps = text.split(separator: ",").compactMap { item -> (String, Double)? in
            let parts = item.split(separator: "@")
            guard parts.count == 2, let at = Double(parts[1]) else { return nil }
            return (String(parts[0]), at)
        }.sorted { $0.1 < $1.1 }
        tasks.append(Task {
            let start = Date()
            for (step, at) in steps {
                try? await Task.sleep(for: .seconds(max(0, at - Date().timeIntervalSince(start))))
                printStep("before \(step)")
                switch step {
                case "video": store.choose(.video)
                case "song": store.choose(.song)
                case "pause": player.pause()
                case "play": player.resume()
                case "next": player.next()
                default:
                    if step.hasPrefix("open:") { player.play(WatchEndpoint(videoId: String(step.dropFirst(5)))) }
                    if step.hasPrefix("seek:"), let to = Double(step.dropFirst(5)) { player.seek(to: to) }
                }
                Task {
                    printStep("just after \(step)")
                    try? await Task.sleep(for: .seconds(1))
                    printStep("1 s after \(step)")
                }
            }
        })
    }

    /// `songId=videoId`, or `songId=videoId@songStart:videoStart:length,…` in seconds.
    static func madeUpVersion(_ text: String?) -> (songId: String, version: VideoVersion)? {
        guard let text, case let sides = text.split(separator: "="), sides.count == 2 else { return nil }
        let right = sides[1].split(separator: "@")
        let segments = right.dropFirst().first?.split(separator: ",").compactMap { part -> VideoVersion.Segment? in
            let numbers = part.split(separator: ":").compactMap { Double($0) }
            guard numbers.count == 3 else { return nil }
            return VideoVersion.Segment(songStart: numbers[0], videoStart: numbers[1], duration: numbers[2])
        } ?? []
        return (String(sides[0]), VideoVersion(videoId: String(right[0]), segments: segments))
    }

    /// The rest of the switches, after the delegate made the notch.
    private func more(_ app: MacAppDelegate, _ defaults: UserDefaults) {
        let player = app.model.services.player
        for step in (defaults.string(forKey: "BoomControls") ?? "").split(separator: ",") {
            let parts = step.split(separator: "@")
            guard parts.count == 2, let at = Double(parts[1]) else { continue }
            let title = String(parts[0])
            tasks.append(Task { [weak app] in
                try? await Task.sleep(for: .seconds(at))
                guard let app else { return }
                let before = Self.state(app)
                let chosen = Self.choose(title)
                try? await Task.sleep(for: .milliseconds(1500))
                print("BOOM control \(title): \(chosen)\n  before: \(before)\n  after:  \(Self.state(app))")
            })
        }
        if defaults.bool(forKey: "BoomNotch"), let notch = app.notch {
            notch.onEvent = { print("BOOM notch event: \($0)") }
            var beats = 0
            notch.onBeat = { _ in beats += 1 }
            tasks.append(Task {
                let windows = notch.windows
                print("BOOM notch light window=\(windows.light?.windowNumber ?? 0) frame=\(notch.lightFrame ?? .zero) "
                    + "island window=\(windows.island?.windowNumber ?? 0) frame=\(windows.island?.frame ?? .zero) "
                    + "screen=\(NSScreen.screens.first { $0.safeAreaInsets.top > 0 }?.frame ?? .zero)")
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    let levels = notch.levels, meter = app.model.services.equalizer.meter
                    print(String(
                        format: "BOOM notch status=%@ running=%@ presence=%.2f level=%.2f kick=%.2f voice=%.2f beats=%d "
                            + "rms=%.1f/%.1f dB lightShown=%@ island=%@",
                        String(describing: player.status), "\(levels.isRunning)", levels.presence, levels.level,
                        levels.kick, levels.voice, beats, meter.rmsLeft, meter.rmsRight,
                        "\(notch.windows.light?.isVisible ?? false)",
                        notch.windows.island.map { "\(Int($0.frame.width))x\(Int($0.frame.height))" } ?? "-"))
                }
            })
        }
        if let (open, close) = Self.span(defaults.string(forKey: "BoomIsland")), let notch = app.notch {
            tasks.append(Task {
                try? await Task.sleep(for: .seconds(open))
                notch.openIsland()
                print("BOOM island opened")
                try? await Task.sleep(for: .seconds(close - open))
                notch.closeIsland()
                print("BOOM island closed")
            })
        }
        for step in (defaults.string(forKey: "BoomNotchClick") ?? "").split(separator: ",") {
            let parts = step.split(separator: "@")
            guard parts.count == 2, let at = Double(parts[1]), let notch = app.notch else { continue }
            let what = String(parts[0])
            tasks.append(Task {
                try? await Task.sleep(for: .seconds(at))
                guard let island = notch.windows.island else { return print("BOOM notch click: no notch") }
                let before = Self.focus(island, player)
                let sent = Self.post(what, island: island)
                try? await Task.sleep(for: .milliseconds(900))
                print("BOOM notch click \(what): \(sent)\n  before: \(before)\n  after:  \(Self.focus(island, player))")
            })
        }
        if let (open, close) = Self.span(defaults.string(forKey: "BoomMenuBar")) {
            // The real panel opens only on a click while the app is in front; a diagnostic run never brings it
            // forward, so the panel's view is shown in a stand-in window of the same width, behind every other.
            tasks.append(Task {
                try? await Task.sleep(for: .seconds(open))
                let button = Self.statusButton()
                let panel = NSPanel(
                    contentRect: NSRect(x: 200, y: 200, width: 300, height: 300),
                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                panel.isReleasedWhenClosed = false
                panel.contentView = NSHostingView(rootView: MenuBarPlayer(openApp: {}, openEqualizer: {}, renewer: app.renewer)
                    .environment(app.windowServices).background(.regularMaterial))
                panel.setContentSize(panel.contentView?.fittingSize ?? panel.frame.size)
                panel.orderBack(nil)
                print("BOOM menu bar item=\(button != nil) image=\(button?.image?.accessibilityDescription ?? "-") "
                    + "panel stand-in=\(panel.windowNumber) \(Int(panel.frame.width))x\(Int(panel.frame.height))")
                try? await Task.sleep(for: .seconds(close - open))
                // Ordered out and kept, as the real panel's window is when it closes.
                panel.orderOut(nil)
                self.previewWindow = panel
                print("BOOM menu bar stand-in ordered out")
            })
        }
        let dockAt = defaults.double(forKey: "BoomDockMenu")
        if dockAt > 0 {
            tasks.append(Task { [weak app] in
                try? await Task.sleep(for: .seconds(dockAt))
                guard let menu = app?.applicationDockMenu(NSApp) else { return }
                let items = menu.items.map { $0.isSeparatorItem ? "—" : "\($0.title)\($0.isEnabled ? "" : " (disabled)")" }
                print("BOOM dock menu: \(items.joined(separator: " | "))")
            })
        }
        let reopenAt = defaults.double(forKey: "BoomReopenAfter")
        if reopenAt > 0 {
            tasks.append(Task { [weak app] in
                try? await Task.sleep(for: .seconds(reopenAt))
                print("BOOM before reopen: main window=\(app?.mainWindow != nil)")
                app?.openMainWindow?()
                try? await Task.sleep(for: .seconds(1))
                print("BOOM after reopen: main window=\(app?.mainWindow != nil) status=\(player.status) "
                    + "song=\(player.current?.videoId ?? "-")")
            })
        }
        for spec in (defaults.string(forKey: "BoomType") ?? "").split(separator: ",") {
            guard let mark = spec.lastIndex(of: "@"), let at = Double(spec[spec.index(after: mark)...]) else { continue }
            let text = String(spec[..<mark])
            tasks.append(Task { [weak app] in
                try? await Task.sleep(for: .seconds(at))
                guard let window = app?.mainWindow else { return }
                // The keyboard goes to the key window, as when the app is in front; this does not bring it forward.
                window.makeKey()
                let before = "\(player.status) song=\(player.current?.videoId ?? "-")"
                // Character, modifiers, key code.
                let keys: [String: (String, NSEvent.ModifierFlags, UInt16)] = [
                    " ": (" ", [], 49), "←": ("\u{F702}", .command, 123), "→": ("\u{F703}", .command, 124),
                ]
                for character in text.map(String.init) {
                    if character == "∅" {
                        window.makeFirstResponder(nil)
                        continue
                    }
                    let (key, flags, code) = keys[character] ?? (character, [], 0)
                    for type in [NSEvent.EventType.keyDown, .keyUp] {
                        if let event = NSEvent.keyEvent(
                            with: type, location: .zero, modifierFlags: flags,
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                            context: nil, characters: key, charactersIgnoringModifiers: key,
                            isARepeat: false, keyCode: code) {
                            NSApp.postEvent(event, atStart: false)
                        }
                    }
                }
                try? await Task.sleep(for: .milliseconds(1500))
                let field = window.firstResponder as? NSTextView
                print("BOOM typed \"\(text)\": field=\(field.map { "\"\($0.string)\" caret=\($0.selectedRange().location)" } ?? "none") "
                    + "player \(before) -> \(player.status) song=\(player.current?.videoId ?? "-") "
                    + "keyWindow=\(NSApp.keyWindow === window) appActive=\(NSApp.isActive)")
            })
        }
        for step in (defaults.string(forKey: "BoomWindowDo") ?? "").split(separator: ",") {
            let parts = step.split(separator: "@"), what = parts.first?.split(separator: ":") ?? []
            guard parts.count == 2, what.count == 2, let at = Double(parts[1]) else { continue }
            let (id, action) = (String(what[0]), String(what[1]))
            tasks.append(Task {
                try? await Task.sleep(for: .seconds(at))
                let window = NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(id) == true }
                switch action {
                case "mini": window?.miniaturize(nil)
                case "demini": window?.deminiaturize(nil)
                case "hide": NSApp.hide(nil)
                case "unhide": NSApp.unhideWithoutActivation()
                default: break
                }
                print("BOOM window \(id) \(action): found=\(window != nil)")
            })
        }
        if defaults.bool(forKey: "BoomMeterRate") {
            let meter = app.model.services.equalizer.meter
            let changes = Counter()
            changes.watch(meter)
            tasks.append(Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    let window = NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("equalizer") == true }
                    let seen = window.map {
                        "visible=\($0.isVisible) mini=\($0.isMiniaturized) seen=\($0.occlusionState.contains(.visible))"
                    } ?? "none"
                    print("BOOM meter changes=\(changes.value) player=\(player.status) appHidden=\(NSApp.isHidden) "
                        + "equaliser \(seen)")
                    changes.value = 0
                }
            })
        }
        if let spec = defaults.string(forKey: "BoomClose"), case let parts = spec.split(separator: "@"),
           parts.count == 2, let at = Double(parts[1]) {
            let id = String(parts[0])
            tasks.append(Task { [weak app] in
                try? await Task.sleep(for: .seconds(at))
                if id == "nowplaying" {
                    print("BOOM closed Now Playing: \(app?.links.isNowPlayingOpen == true)")
                    app?.links.isNowPlayingOpen = false
                    return
                }
                let window = NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(id) == true && $0.isVisible }
                window?.performClose(nil)
                print("BOOM closed window \(id): \(window != nil)")
            })
        }
        for step in (defaults.string(forKey: "BoomSidebar") ?? "").split(separator: ",") {
            let parts = step.split(separator: "@")
            guard parts.count == 2, let row = Int(parts[0]), let at = Double(parts[1]) else { continue }
            tasks.append(Task { [weak app] in
                try? await Task.sleep(for: .seconds(at))
                print("BOOM sidebar: \(Self.chooseRow(row, in: app?.mainWindow))")
            })
        }
        for spec in (defaults.string(forKey: "BoomSteps") ?? "").split(separator: ",") {
            guard let mark = spec.lastIndex(of: "@"), let at = Double(spec[spec.index(after: mark)...]) else { continue }
            let step = spec[..<mark].split(separator: ":", maxSplits: 2).map(String.init)
            tasks.append(Task { [weak app] in
                try? await Task.sleep(for: .seconds(at))
                guard let app else { return }
                print("BOOM \(await Self.perform(step, in: app))")
            })
        }
        let pageAt = defaults.double(forKey: "BoomOpenPage")
        if pageAt > 0 {
            tasks.append(Task { [weak app] in
                try? await Task.sleep(for: .seconds(pageAt))
                guard let app else { return }
                let song = player.current
                let page = song?.artists.first?.id.map { BrowseEndpoint(browseId: $0, pageType: .artist) }
                    ?? song?.album?.id.map { BrowseEndpoint(browseId: $0, pageType: .album) }
                print("BOOM open page \(page?.browseId ?? "none"): Now Playing open=\(app.links.isNowPlayingOpen)")
                app.links.pageToOpen = page
                try? await Task.sleep(for: .seconds(1))
                print("BOOM after opening the page: Now Playing open=\(app.links.isNowPlayingOpen)")
            })
        }
    }

    /// One of `-BoomSteps`' steps, and what came of it.
    static func perform(_ step: [String], in app: MacAppDelegate) async -> String {
        switch (step.first, step.count) {
        case ("open", 3):
            app.links.pageToOpen = BrowseEndpoint(browseId: step[2], pageType: .init(rawValue: step[1]) ?? .generic)
        case ("panel", 2): app.links.panel = NowPlayingPanel(rawValue: step[1])
        case ("nowplaying", 2): app.links.isNowPlayingOpen = step[1] == "on"
        case ("play", 1): app.windowServices.player.play(WatchEndpoint(playlistId: "LM"))
        case ("menu", 2):
            guard let menu = NSApp.mainMenu?.items.first?.submenu, case let place = menu.indexOfItem(withTitle: step[1]), place >= 0
            else { return "menu \(step[1]): no such item" }
            menu.performActionForItem(at: place)
        case ("fullscreen", 1):
            NSApp.activate()
            app.mainWindow?.makeKeyAndOrderFront(nil)
            app.mainWindow?.toggleFullScreen(nil)
        case ("sidebarbutton", 1): return "sidebar button: \(pressSidebarButton(in: app.mainWindow))"
        case ("click", 2...):
            let label = step.dropFirst().joined(separator: ":")
            guard let target = await target(label, in: app.mainWindow) else { return "click \(label): nothing has that label" }
            let hit = target.hit, before = sidebar(in: app.mainWindow)
            click(target)
            guard label == "Sidebar" else { return "click \(label): \(hit)" }
            await rest(of: app.mainWindow)
            return "click \(label): \(hit), \(before) -> \(sidebar(in: app.mainWindow))"
        case ("split", 3):
            guard let sidebar = Double(step[1]), let panel = Double(step[2]) else { fallthrough }
            return "split: \(await drag(sidebar: sidebar, panel: panel, in: app.mainWindow))"
        default: return "step \(step.joined(separator: ":")): not understood"
        }
        return "step \(step.joined(separator: ":"))"
    }

    /// Writes what a window draws, title bar included, to <folder>/<identifier or "sheet">-<number>.png, from inside the
    /// app: a window on another Space, or with a sheet on it, cannot be captured from outside.
    private static func draw(_ window: NSWindow, into folder: URL, suffix: String) async -> String? {
        guard let frameView = window.contentView?.superview, let image = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds)
        else { return nil }
        frameView.cacheDisplay(in: frameView.bounds, to: image)
        // A web page draws in another process: its own snapshot goes where it sits.
        let webViews = Self.all(WKWebView.self, in: frameView)
        if !webViews.isEmpty, let context = NSGraphicsContext(bitmapImageRep: image) {
            for webView in webViews {
                guard let snapshot = try? await webView.takeSnapshot(configuration: nil) else { continue }
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                snapshot.draw(in: webView.convert(webView.bounds, to: frameView))
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        let name = window.sheetParent != nil ? "sheet" : (window.identifier?.rawValue ?? "window").prefix { $0.isLetter }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("\(name)-\(window.windowNumber)\(suffix).png")
        guard let data = image.representation(using: .png, properties: [:]), (try? data.write(to: file)) != nil else { return nil }
        return "\(file.path) \(Int(frameView.bounds.width))x\(Int(frameView.bounds.height))"
            + (webViews.isEmpty ? "" : " with \(webViews.count) web page")
    }

    /// Selects the sidebar's row at that place (from 1, down the list, section headings not counted) through the
    /// list's own selection, as a click on it does. (SwiftUI's rows show no titles to the app itself.)
    static func chooseRow(_ number: Int, in window: NSWindow?) -> String {
        guard let view = window?.contentView,
              let list = all(NSOutlineView.self, in: view).min(by: { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX })
        else { return "no sidebar" }
        let rows = (0..<list.numberOfRows).filter { row in
            list.item(atRow: row).map { list.delegate?.outlineView?(list, isGroupItem: $0) != true } ?? false
        }
        guard rows.indices.contains(number - 1) else { return "no row \(number) of \(rows.count)" }
        list.selectRowIndexes(IndexSet(integer: rows[number - 1]), byExtendingSelection: false)
        return "chose row \(number) of \(rows.count)"
    }

    /// Moves the main window's sidebar and side panel edges as a pointer dragging them does (each keeps to its own
    /// least and most width), and says the widths they end at. A panel that is closed stays so.
    private static func drag(sidebar: CGFloat, panel: CGFloat, in window: NSWindow?) async -> String {
        guard let window, let view = window.contentView,
              let split = all(NSSplitView.self, in: view).first(where: { $0.delegate is NSSplitViewController }),
              let controller = split.delegate as? NSSplitViewController
        else { return "no main window" }
        if sidebar > 0, controller.splitViewItems.first?.isCollapsed == false {
            split.setPosition(sidebar, ofDividerAt: 0)
            split.layoutSubtreeIfNeeded()
        }
        let chosen = { CGFloat(UserDefaults.standard.object(forKey: "sidePanelWidth") as? Double ?? 330) }
        if panel > 0 {
            // Straight to the window, as the pointer's events would arrive: the pointer does not move.
            let edge = view.bounds.width - 8 - chosen()
            let steps: [(NSEvent.EventType, CGFloat)] = [
                (.leftMouseDown, edge), (.leftMouseDragged, edge - 4),
                (.leftMouseDragged, (edge + view.bounds.width - 8 - panel) / 2),
                (.leftMouseDragged, view.bounds.width - 8 - panel), (.leftMouseUp, view.bounds.width - 8 - panel),
            ]
            for (type, x) in steps {
                if let event = NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: x, y: view.bounds.midY), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: 1) {
                    window.sendEvent(event)
                }
                try? await Task.sleep(for: .milliseconds(30))
            }
        }
        let sidebarWidth = controller.splitViewItems.first.map { $0.isCollapsed ? 0 : $0.viewController.view.frame.width } ?? 0
        return "sidebar \(Int(sidebarWidth)), panel \(Int(chosen())), window \(Int(window.frame.width)) at "
            + "\(Int(window.frame.minX)),\(Int(window.frame.minY))"
    }

    /// A place in a window to click, and the view that lies on top there.
    struct Target {
        let window: NSWindow
        let point: NSPoint

        var hit: String {
            let view = window.contentView?.superview.flatMap { $0.hitTest($0.superview?.convert(point, from: nil) ?? point) }
            return "\(view?.className ?? "nothing") at \(Int(point.x)),\(Int(point.y))"
        }
    }

    static func sidebarButton(in window: NSWindow?) -> NSToolbarItem? {
        window?.toolbar?.items.first { $0.itemIdentifier.rawValue.hasSuffix("toggleSidebar") }
    }

    /// The middle of the control with that accessibility label in the main window.
    static func target(_ label: String, in window: NSWindow?) async -> Target? {
        guard let window else { return nil }
        let item = label == "Sidebar" ? sidebarButton(in: window) : window.toolbar?.items.first { $0.label == label }
        // In full screen the toolbar has a window of its own.
        if let view = item?.view, let holder = view.window {
            return Target(window: holder, point: view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil))
        }
        // SwiftUI names its views only for an app that says it is being assisted.
        NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
        try? await Task.sleep(for: .milliseconds(400))
        var waiting: [AnyObject] = [window]
        while !waiting.isEmpty {
            let element = waiting.removeFirst()
            if element.accessibilityLabel?() == label, let frame = element.accessibilityFrame?(), !frame.isEmpty {
                let middle = NSPoint(x: frame.midX, y: frame.midY)
                if window.frame.contains(middle) { return Target(window: window, point: window.convertPoint(fromScreen: middle)) }
            }
            waiting += (element.accessibilityChildren?() ?? []).map { $0 as AnyObject }
        }
        return nil
    }

    /// Puts the click on the app's own event queue, where the window server's would arrive: the pointer does not move.
    static func click(_ target: Target) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: target.point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: target.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            else { return }
            NSApp.postEvent(event, atStart: false)
        }
    }

    /// The sidebar's width and what its button says.
    private static func sidebar(in window: NSWindow?) -> String {
        "\(Int(sidebarWidth(in: window))) \"\(sidebarButton(in: window)?.label ?? "no button")\""
    }

    private static func sidebarWidth(in window: NSWindow?) -> CGFloat {
        guard let item = columns(in: window)?.splitViewItems.first, !item.isCollapsed else { return 0 }
        return item.viewController.view.frame.width
    }

    private static func columns(in window: NSWindow?) -> NSSplitViewController? {
        window?.contentView.flatMap { all(NSSplitView.self, in: $0).lazy.compactMap { $0.delegate as? NSSplitViewController }.first }
    }

    private static func rest(of window: NSWindow?) async {
        var width = -1.0, still = 0
        while still < 5 {
            try? await Task.sleep(for: .milliseconds(100))
            let now = sidebarWidth(in: window)
            still = now == width ? still + 1 : 0
            width = now
        }
    }

    /// Says whether the toolbar has the sidebar's button, and chooses the View menu's Show or Hide Sidebar when it is
    /// enabled, as ⌃⌘S does.
    private static func pressSidebarButton(in window: NSWindow?) -> String {
        let button = sidebarButton(in: window) != nil
        guard let view = NSApp.mainMenu?.items.first(where: { $0.title == "View" })?.submenu else {
            return "no View menu"
        }
        view.update()
        guard let at = view.items.firstIndex(where: { $0.title.hasSuffix("Sidebar") }) else {
            return "toolbar button \(button), no Sidebar item"
        }
        let item = view.items[at]
        // Behind other apps the menus have no window to act on: its split view is asked, which the item is meant for.
        if !item.isEnabled, NSApp.keyWindow == nil, let columns = columns(in: window),
           (columns as any NSUserInterfaceValidations).validateUserInterfaceItem(item) {
            columns.toggleSidebar(item)
            return "toolbar button \(button), sent \(item.title)"
        }
        guard item.isEnabled else { return "toolbar button \(button), \(item.title) disabled" }
        view.performActionForItem(at: at)
        return "toolbar button \(button), chose \(item.title)"
    }

    static func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        (view as? T).map { [$0] } ?? view.subviews.flatMap { all(type, in: $0) }
    }

    /// Whether the app or its windows took the front or the keyboard, and the island's state, in one line.
    private static func focus(_ island: NSWindow, _ player: PlayerStore) -> String {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid()
        let key = NSApp.keyWindow.map { $0 === island ? "island" : ($0.identifier?.rawValue ?? $0.title) } ?? "none"
        let main = NSApp.windows.contains { $0.identifier?.rawValue.hasPrefix(MacAppDelegate.mainWindowID) == true && $0.isVisible }
        return "appActive=\(NSApp.isActive) appInFront=\(front) keyWindow=\(key) mainWindowShown=\(main) "
            + "island=\(Int(island.frame.width))x\(Int(island.frame.height)) player=\(player.status)"
    }

    /// Puts a click or a key on the app's own event queue, where the window server's would arrive: the pointer does
    /// not move and no other app sees it. (Posting through the window server to the app's process needs the
    /// Accessibility permission, which a test copy does not have.) notch: a click on the notch; outside: a click well
    /// below the island; escape: the Escape key; pause: a click on the open island's Play/Pause button.
    private static func post(_ what: String, island: NSWindow) -> String {
        func click(_ point: NSPoint, in window: NSWindow?) -> String {
            let local = window.map { $0.convertPoint(fromScreen: point) } ?? point
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(
                    with: type, location: local, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                else { return "no event" }
                NSApp.postEvent(event, atStart: false)
            }
            return "clicked at \(Int(point.x)),\(Int(point.y))"
        }
        switch what {
        case "notch":
            return click(NSPoint(x: island.frame.midX, y: island.frame.maxY - 8), in: island)
        case "outside":
            return click(NSPoint(x: island.frame.midX, y: island.frame.minY - 200), in: nil)
        case "escape":
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let event = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: NSApp.keyWindow?.windowNumber ?? 0, context: nil, characters: "\u{1B}",
                    charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
            return "pressed Escape"
        case "pause":
            // Where the open island draws Play/Pause (build/shots-polish/island-open.png): 174 points from its left
            // edge, 150 down from the screen's top.
            return click(NSPoint(x: island.frame.minX + 174, y: island.frame.maxY - 150), in: island)
        default:
            return "unknown \(what)"
        }
    }

    /// "<open>@<close>" in seconds.
    private static func span(_ spec: String?) -> (Double, Double)? {
        let parts = (spec ?? "").split(separator: "@").compactMap { Double($0) }
        return parts.count == 2 && parts[1] > parts[0] ? (parts[0], parts[1]) : nil
    }

    /// The menu bar item's button, in the status bar's own window.
    private static func statusButton() -> NSStatusBarButton? {
        NSApp.windows.lazy.compactMap { window in
            window.contentView.flatMap { Self.find(NSStatusBarButton.self, in: $0) }
        }.first
    }

    private static func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        return view.subviews.lazy.compactMap { find(type, in: $0) }.first
    }

    /// What the Controls menu acts on, in one line.
    private static func state(_ app: MacAppDelegate) -> String {
        let player = app.model.services.player
        return "status=\(player.status) song=\(player.current?.videoId ?? "-") shuffle=\(player.isShuffled) "
            + "repeat=\(player.repeatMode) like=\(player.likeStatus) panel=\(app.links.panel.map { "\($0)" } ?? "closed") "
            + "equaliserWindow=\(NSApp.windows.contains { $0.identifier?.rawValue.hasPrefix("equalizer") == true && $0.isVisible })"
    }

    /// Chooses a Controls menu item by its title, as a click on it would.
    static func choose(_ path: String) -> String {
        guard let controls = NSApp.mainMenu?.items.first(where: { $0.title == "Controls" })?.submenu else {
            return "no Controls menu"
        }
        // As a click on the menu bar does: the menu is told it opens, and refreshes its items.
        controls.delegate?.menuNeedsUpdate?(controls)
        controls.delegate?.menuWillOpen?(controls)
        defer { controls.delegate?.menuDidClose?(controls) }
        controls.update()
        var menu = controls
        let names = path.split(separator: ">").map(String.init)
        for (index, name) in names.enumerated() {
            let wanted = name == "Play" ? ["Play", "Pause"] : [name]
            guard let at = menu.items.firstIndex(where: { wanted.contains($0.title) }) else {
                return "no item \(name)"
            }
            let item = menu.items[at]
            if index < names.count - 1 {
                guard let submenu = item.submenu else { return "\(name) has no submenu" }
                submenu.update()
                menu = submenu
                continue
            }
            guard item.isEnabled else { return "\(item.title) is disabled" }
            menu.performActionForItem(at: at)
            return "chose \(item.title)"
        }
        return "nothing chosen"
    }

    /// Gives the main window the size asked for: <W>x<H> in points, or max for the whole screen.
    private static func size(_ window: NSWindow, to spec: String) {
        if spec == "max", let screen = window.screen ?? NSScreen.main {
            window.setFrame(screen.visibleFrame, display: true)
        } else {
            let parts = spec.split(separator: "x").compactMap { Double($0) }
            guard parts.count == 2 else { return }
            window.setContentSize(NSSize(width: parts[0], height: parts[1]))
        }
        print("BOOM window size \(Int(window.frame.width))x\(Int(window.frame.height))")
    }

    /// A menu item's shortcut as the menu shows it, such as ⌃⌘S.
    private static func keys(_ item: NSMenuItem) -> String {
        let flags = item.keyEquivalentModifierMask
        let marks: [(NSEvent.ModifierFlags, String)] = [
            (.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘"),
        ]
        let names: [String: String] = [
            " ": "Space", "\u{F700}": "↑", "\u{F701}": "↓", "\u{F702}": "←", "\u{F703}": "→",
        ]
        let key = names[item.keyEquivalent] ?? item.keyEquivalent.uppercased()
        return marks.filter { flags.contains($0.0) }.map(\.1).joined() + key
    }

    /// ⌘<key> through the menu bar, as the keyboard would send it to the app in front. The menus act on the window in
    /// focus, so the main window is made key first: that does not bring the app or the window forward.
    static func press(_ name: String, in window: NSWindow?) -> String {
        let named: [String: (String, NSEvent.ModifierFlags)] = [
            "space": (" ", []), "right": ("\u{F703}", .command), "left": ("\u{F702}", .command),
        ]
        let (key, flags) = named[name] ?? (name, .command)
        window?.makeKey()
        let item = NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items).first {
            $0.keyEquivalent == key && $0.keyEquivalentModifierMask == flags
        }
        // SwiftUI brings a menu's items up to date when it is told that the menu opens.
        if let menu = item?.menu { menu.delegate?.menuNeedsUpdate?(menu) }
        item?.menu?.update()
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window?.windowNumber ?? 0, context: nil, characters: key,
            charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0)
        else { return "no event" }
        let handled = NSApp.mainMenu?.performKeyEquivalent(with: event) ?? false
        return "\(handled) item=\(item?.title ?? "none") enabled=\(item?.isEnabled ?? false) "
            + "windowIsKey=\(window?.isKeyWindow ?? false)"
    }
}

/// How quickly the main thread answers: another thread asks it to run an empty block every 50 ms and prints, once a
/// second, the slowest answer (or the oldest unanswered ask) and how many asks came back.
private final class MainThreadWatch: Sendable {
    private struct Tally {
        var asked = 0, answered = 0
        var slowest: TimeInterval = 0
        var waitingSince: TimeInterval?
    }

    private let tally = Mutex(Tally())

    func start() {
        Thread.detachNewThread { [self] in
            var printed = ProcessInfo.processInfo.systemUptime
            while true {
                let asked = ProcessInfo.processInfo.systemUptime
                tally.withLock { $0.asked += 1; $0.waitingSince = $0.waitingSince ?? asked }
                DispatchQueue.main.async { [self] in
                    let waited = ProcessInfo.processInfo.systemUptime - asked
                    tally.withLock { $0.answered += 1; $0.slowest = max($0.slowest, waited); $0.waitingSince = nil }
                }
                Thread.sleep(forTimeInterval: 0.05)
                let now = ProcessInfo.processInfo.systemUptime
                guard now - printed >= 1 else { continue }
                printed = now
                let line = tally.withLock { tally in
                    let slowest = max(tally.slowest, tally.waitingSince.map { now - $0 } ?? 0)
                    defer { tally.asked = 0; tally.answered = 0; tally.slowest = 0 }
                    return String(
                        format: "BOOM main slowest=%.0fms answered=%d/%d", slowest * 1000, tally.answered, tally.asked)
                }
                print(line)
            }
        }
    }
}

/// How often the output meter changed.
@MainActor
private final class Counter {
    var value = 0

    func watch(_ meter: LevelMeter) {
        withObservationTracking { _ = meter.left; _ = meter.rmsLeft } onChange: { [weak self] in
            Task { @MainActor in
                self?.value += 1
                self?.watch(meter)
            }
        }
    }
}
