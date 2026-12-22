import AppKit
import BoomDesign
import BoomModels
import BoomPlayer
@_spi(Demo) import FeatureNotch
import SwiftUI
import Synchronization

/// Runs the notch on a synthetic beat and generated covers, silently, as an app without a Dock icon:
///
///     swift run --package-path Packages/BoomMac NotchDemo [--bpm 120] [--seconds 20] [--open] [--backdrop] [--log]
///                                                         [--empty] [--player] [--song]
///
/// `--backdrop` puts a dark window with a menu bar's titles and icons over the menu bar, under the light, so
/// screenshots hold only the demo's pixels. `--song` draws a written song in place of what the light hears. `--log`
/// prints each beat found, the windows, and the tempo at the end. `--empty` starts with nothing loaded; `--player` also
/// shows the menu bar player in a window of its own.
///
/// `--shots <folder>` takes a scripted set of pictures of the light, measures them and quits; with `--only kick|chorus|voice|titles`
/// just that part of the new song, in a few seconds. `--soak <n>` plays and
/// pauses n times at random intervals and checks the light's window each time; `--sabotage` takes the windows away in
/// several ways and times their return. `--no-notch <width>` shows the light as on a Mac without a notch and with a
/// screen that wide (0: this one). `--late-notch <s>` behaves as a Mac without a notch for that long, then as if a
/// notched display arrived.
/// While it runs: `kill -USR1 <pid>` plays or pauses, `kill -USR2 <pid>` skips to the next cover.
@main
@MainActor
enum NotchDemo {
    static func main() {
        setvbuf(stdout, nil, _IOLBF, 0)
        let options = Options(CommandLine.arguments)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let demo = Demo(options: options)
        withExtendedLifetime(demo) {
            demo.start()
            app.run()
        }
    }
}

struct Options {
    var bpm = 120.0
    var seconds: Double?
    var opens = false
    var backdrop = false
    var logs = false
    var empty = false
    var player = false
    var song = false
    var noNotch: Double?
    var soak = 0
    var sabotage = false
    /// A folder to save a scripted set of screenshots in; the demo quits when they are taken.
    var shots: URL?
    /// The one part of the pictures to take; nil takes the long set.
    var only: String?
    /// Seconds to pretend there is no notch, then announce a change of screens, as when a notched display arrives.
    var lateNotch: Double?

    init(_ arguments: [String]) {
        var rest = arguments.dropFirst()[...]
        while let argument = rest.popFirst() {
            switch argument {
            case "--bpm": bpm = rest.popFirst().flatMap(Double.init).map { min(max($0, 40), 240) } ?? bpm
            case "--seconds": seconds = rest.popFirst().flatMap(Double.init)
            case "--open": opens = true
            case "--backdrop": backdrop = true
            case "--log": logs = true
            case "--empty": empty = true
            case "--player": player = true
            case "--song": song = true
            case "--no-notch": noNotch = rest.popFirst().flatMap(Double.init) ?? 0
            case "--soak": soak = rest.popFirst().flatMap(Int.init) ?? 300
            case "--sabotage": sabotage = true
            case "--late-notch": lateNotch = rest.popFirst().flatMap(Double.init)
            case "--only": only = rest.popFirst()
            case "--shots":
                shots = rest.popFirst().map { URL(filePath: $0, directoryHint: .isDirectory) }
                backdrop = true
            default: print("Unknown option \(argument)")
            }
        }
    }
}

@MainActor
final class Demo {
    let options: Options
    let services: AppServices
    let sound: DemoSound
    private let songs = DemoMusic.songs()
    let notch: NotchController
    private(set) var backdrop: NSWindow?
    private var preview: NSWindow?
    private var signals: [any DispatchSourceSignal] = []
    private var beats: [Double] = []
    /// When each of the light's pictures was on the screen.
    private let shown = Mutex<[Double]>([])

    init(options: Options) {
        self.options = options
        let services = AppServices.preview(api: DemoAPI(songs: songs))
        self.services = services
        sound = DemoSound(bpm: options.bpm) { services.player.status == .playing }
        services.equalizer.attach(sound)
        notch = NotchController(services: services, openApp: { print("open app") })
    }

    func start() {
        if options.backdrop { showBackdrop() }
        notch.onBeat = { [weak self] time in self?.heardBeat(at: time) }
        if options.logs {
            notch.onEvent = { print($0) }
            notch.onShown { [weak self] time in self?.shown.withLock { $0.append(time) } }
        }
        if let late = options.lateNotch {
            notch.hidesNotch = true
            Task {
                try? await Task.sleep(for: .seconds(late))
                notch.hidesNotch = false
                print("a screen with a notch arrives")
                NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
                try? await Task.sleep(for: .seconds(1))
                if options.logs { reportWindows() }
            }
        }
        if options.song { notch.script = { DemoSong.moment(at: CACurrentMediaTime(), beat: 60 / self.options.bpm) } }
        if let width = options.noNotch {
            notch.hidesNotch = true
            if width > 0 { pretendScreen(width: width, atRight: true) }
        }
        notch.start()
        if !options.empty {
            services.player.play(songs: songs, startAt: 0, source: QueueSource(kind: .playlist, label: "Playlist", title: "Demo"))
        }
        if options.player { showPlayer() }
        listen(to: SIGUSR1) { [weak self] in self?.services.player.togglePlayPause() }
        listen(to: SIGUSR2) { [weak self] in self?.services.player.next() }
        listen(to: SIGTERM) { [weak self] in self?.finish() }
        listen(to: SIGINT) { [weak self] in self?.finish() }
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if options.logs { reportWindows() }
            if options.opens { notch.openIsland() }
            if let folder = options.shots { await takeShots(in: folder) }
            if options.soak > 0 { await soak(rounds: options.soak) }
            if options.sabotage { await sabotage() }
            if options.shots != nil || options.soak > 0 || options.sabotage { finish() }
        }
        if let seconds = options.seconds {
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                finish()
            }
        }
    }

    func finish() {
        if options.logs { summarise() }
        notch.stop()
        exit(0)
    }

    // MARK: Log

    private func heardBeat(at time: Double) {
        guard options.logs else { return }
        let gap = beats.last.map { String(format: "  +%.3f s", time - $0) } ?? ""
        beats.append(time)
        print(String(format: "beat %3d at %7.3f s", beats.count, time) + gap)
    }

    /// How evenly the light's pictures came, without the first two seconds: the screen brightens for it then.
    private func summarisePictures() {
        let times = shown.withLock { $0 }.sorted()
        let steady = times.filter { $0 > (times.first ?? 0) + 2 }
        guard let first = steady.first, let last = steady.last, last > first else { return print("pictures: \(times.count)") }
        let gaps = zip(steady, steady.dropFirst()).map { $1 - $0 }
        print(String(
            format: "pictures: %d in %.1f s (%.1f a second); worst gap %.1f ms, over 12.5 ms: %d, over 17 ms: %d",
            gaps.count, last - first, Double(gaps.count) / (last - first), (gaps.max() ?? 0) * 1000,
            gaps.count { $0 > 0.0125 }, gaps.count { $0 > 0.017 }))
    }

    private func summarise() {
        summarisePictures()
        guard beats.count >= 2, let first = beats.first, let last = beats.last else {
            print("beats: \(beats.count), too few for a tempo (--bpm \(Int(options.bpm)))")
            return
        }
        // Beats are found on the light's ticks, so single gaps are a tick long or short; their
        // mean is the tempo. Gaps over 1.5 times the median are pauses or song changes, not beats missed.
        let gaps = zip(beats, beats.dropFirst()).map { $1 - $0 }
        let median = gaps.sorted()[gaps.count / 2]
        let steady = gaps.filter { $0 < 1.5 * median }
        let mean = steady.reduce(0, +) / Double(steady.count)
        let perMinute = Double(beats.count - 1) / (last - first) * 60
        print(String(
            format: "beats: %d over %.1f s (%.1f a minute); mean gap %.4f s over %d gaps = %.1f bpm (asked for %g)",
            beats.count, last - first, perMinute, mean, steady.count, 60 / mean, options.bpm))
    }

    /// The demo's own windows as the window server lists them, and which window a click would reach at a few
    /// points: on the notch, beside it, and below it.
    private func reportWindows() {
        let windows = notch.windows
        for case (let name, let window?) in [("light", windows.light), ("island", windows.island)] {
            print("\(name): frame \(window.frame) level \(window.level.rawValue) ignoresMouseEvents \(window.ignoresMouseEvents) number \(window.windowNumber)")
        }
        let pid = ProcessInfo.processInfo.processIdentifier
        let listed = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        for info in listed where (info[kCGWindowOwnerPID as String] as? Int32) == pid {
            print("window server: number \(info[kCGWindowNumber as String] ?? "?") layer \(info[kCGWindowLayer as String] ?? "?") bounds \(info[kCGWindowBounds as String] ?? "?")")
        }
        guard let notchFrame = windows.island?.frame else { return print("no notch: no island") }
        let ours = [windows.light?.windowNumber ?? -2: "the light", windows.island?.windowNumber ?? -3: "the island", backdrop?.windowNumber ?? -1: "the backdrop"]
        let points = [
            ("the notch's centre", CGPoint(x: notchFrame.midX, y: notchFrame.midY)),
            ("20 pt left of the notch", CGPoint(x: notchFrame.minX - 20, y: notchFrame.midY)),
            ("4 pt right of the notch", CGPoint(x: notchFrame.maxX + 4, y: notchFrame.midY)),
            ("10 pt below the notch", CGPoint(x: notchFrame.midX, y: notchFrame.minY - 10)),
        ]
        for (name, point) in points {
            let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
            print("a click at \(name) \(point) reaches window \(number): \(ours[number] ?? "not one of the demo's")")
        }
    }

    // MARK: Windows of the demo's own

    /// A window over the menu bar, under the light, with a menu bar's titles and icons of its own.
    private func showBackdrop() {
        guard let screen = NSScreen.screens.first else { return }
        let frame = CGRect(x: screen.frame.minX, y: screen.frame.maxY - 150, width: screen.frame.width, height: 150)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        backdrop = window
        paintBackdrop(isLight: false, titles: true)
        window.orderFrontRegardless()
    }

    /// A screen `width` wide along this one's top edge: in its middle, or, when it is wider, with its right (or left)
    /// corner in this one's.
    func pretendScreen(width: Double, atRight: Bool) {
        guard let real = NSScreen.screens.first?.frame else { return }
        let room = real.width - width
        let left = room >= 0 ? room / 2 : atRight ? room : 0
        notch.pretendedScreen = CGRect(x: real.minX + left, y: real.minY, width: width, height: real.height)
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
    }

    func paintBackdrop(isLight: Bool, titles: Bool) {
        backdrop?.contentView = NSHostingView(
            rootView: Backdrop(isLight: isLight, titles: titles, hasNotch: options.noNotch == nil))
    }

    private struct Backdrop: View {
        let isLight: Bool
        let titles: Bool
        let hasNotch: Bool

        var body: some View {
            ZStack(alignment: .top) {
                isLight ? Color(red: 0.93, green: 0.93, blue: 0.95) : Color(red: 0.055, green: 0.055, blue: 0.07)
                if titles {
                    HStack(spacing: 22) {
                        Image(systemName: "music.note")
                        ForEach(["BoomBoom", "File", "Edit", "View", "Song", "Controls", "Window", "Help"], id: \.self) { Text($0) }
                        Spacer()
                        ForEach(["display", "battery.75percent", "speaker.wave.2.fill", "wifi", "magnifyingglass", "switch.2"], id: \.self) {
                            Image(systemName: $0)
                        }
                        Text("Tue 22 Dec  14:30")
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isLight ? .black : .white)
                    .padding(.horizontal, 18)
                    .frame(height: hasNotch ? 32 : 24)
                    // The titles that come nearest to the notch, or lie under the light's middle.
                    HStack(spacing: hasNotch ? 185 + 16 : 60) {
                        Text("Develop").frame(maxWidth: .infinity, alignment: .trailing)
                        Image(systemName: "headphones").frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isLight ? .black : .white)
                    .frame(height: hasNotch ? 32 : 24)
                }
            }
            .ignoresSafeArea()
        }
    }

    /// The menu bar player on a dark ground of its own, at the screen's lower left.
    private func showPlayer() {
        guard let screen = NSScreen.main else { return }
        let content = ZStack {
            Color(white: 0.1)
            MenuBarPlayer(openApp: { print("open app") })
                .environment(services)
                .glassEffect(.regular, in: .rect(cornerRadius: 16))
                .padding(20)
        }
        .environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: content)
        let size = host.fittingSize
        // Key, as a menu bar window is, so its controls show their active colours; non-activating, so the app the
        // listener is in stays frontmost.
        let window = PreviewPanel(
            contentRect: CGRect(x: screen.visibleFrame.minX + 40, y: screen.visibleFrame.minY + 40, width: size.width, height: size.height),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.contentView = host
        window.level = .floating
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        window.makeKey()
        preview = window
        print("player preview: window \(window.windowNumber)")
    }

    private final class PreviewPanel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    private func listen(to signal: Int32, _ action: @escaping @MainActor () -> Void) {
        Darwin.signal(signal, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: signal, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { action() } }
        source.resume()
        signals.append(source)
    }
}
