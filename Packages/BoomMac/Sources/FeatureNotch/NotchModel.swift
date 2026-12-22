import AppKit
import BoomDesign
import BoomModels
import BoomPlayer
import Observation
import QuartzCore

/// The one model the light and the island draw. While music plays it works out every number they show (`frame`), for each
/// picture of the notch's screen (`isLively`), from the sound that is heard while that picture is seen, the
/// player's and the Mac's volume; and from the cover its colours (`palette`). After a pause it fades out, then stops: no
/// ticks, no reading of the sound, no volume listener.
@MainActor
@Observable
final class NotchModel {
    private(set) var frame = LightFrame.dark
    /// The current cover's colours, or the brand's yellows.
    private(set) var palette = CoverPalette.fallback
    /// What ticks with the screen: from playback starting until the light has faded out after it stopped. Nil while
    /// stopped.
    private var ticker: ScreenTicker?
    /// Whether the model ticks (and so reads the sound).
    var isRunning: Bool { ticker != nil }

    /// Whether anything shows the signal: the light is switched on, or the island is open.
    var isWanted = true {
        didSet { if isWanted != oldValue { update() } }
    }

    /// Whether something moves that is worth every picture the screen can show; 60 a second are enough for the rest.
    @ObservationIgnored var isLively = true {
        didSet { if isLively != oldValue { ticker?.isLively = isLively } }
    }

    /// After each tick, and once when the model stops.
    @ObservationIgnored var onFrame: (() -> Void)?
    /// When the cover's colours change.
    @ObservationIgnored var onPalette: (() -> Void)?
    /// When a kick shows, with the seconds since the model was made at which it is heard.
    @ObservationIgnored var onBeat: ((Double) -> Void)?

    @ObservationIgnored private let services: AppServices
    @ObservationIgnored private let volume = SystemVolume()
    @ObservationIgnored private var signal = LightSignal()
    /// The moment the last tick was worked out for.
    @ObservationIgnored private var lastTick: TimeInterval?
    @ObservationIgnored private var isPlaying = false
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var coverURL: URL?
    @ObservationIgnored private var coverTask: Task<Void, Never>?
    @ObservationIgnored private var palettes: [URL: CoverPalette] = [:]
    @ObservationIgnored private let born = CACurrentMediaTime()
    @ObservationIgnored private var screens: (any NSObjectProtocol)?
    /// For test runs (`-BoomTrace 1`): prints each hit with the moment it is heard and the moment it is seen.
    @ObservationIgnored private let traces = UserDefaults.standard.bool(forKey: "BoomTrace")

    /// What the model follows in the player: whether sound is coming, and which cover.
    private struct Playback: Equatable, Sendable {
        var isPlaying: Bool
        var cover: URL?
    }

    init(services: AppServices) {
        self.services = services
    }

    /// Follows the player from now on. Safe to call again.
    func start() {
        guard watcher == nil else { return }
        let player = services.player
        watcher = Task { [weak self] in
            let changes = Observations {
                Playback(
                    isPlaying: player.status == .playing || player.status == .buffering,
                    cover: player.current?.artwork.url(pixelWidth: 160))
            }
            for await playback in changes {
                self?.follow(playback)
            }
        }
    }

    func stop() {
        watcher?.cancel()
        watcher = nil
        coverTask?.cancel()
        isPlaying = false
        halt()
    }

    private func follow(_ playback: Playback) {
        if playback.cover != coverURL { loadPalette(playback.cover) }
        if playback.isPlaying != isPlaying {
            isPlaying = playback.isPlaying
            update()
        }
    }

    /// Starts ticking when there is something to show; stopping waits for the fade (see `tick`).
    private func update() {
        guard isPlaying, isWanted, ticker == nil else { return }
        guard let ticker = makeTicker() else { return }
        self.ticker = ticker
        volume.start()
        screens = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.changeScreen() } }
    }

    /// The screen the light is on: the notch's, or the one with the menu bar (`LightPlace.current`).
    private var screen: NSScreen? { NSScreen.screens.first { NotchGeometry(screen: $0) != nil } ?? NSScreen.screens.first }

    /// Nil on a Mac without a screen.
    private func makeTicker() -> ScreenTicker? {
        screen.map { ScreenTicker($0, isLively: isLively) { [weak self] in self?.tick(shownAt: $0, for: $1) } }
    }

    /// The screens changed: the one that ticked may be gone, and would never tick again, or have a new rate. The system
    /// says so a hundred times a second while a screen brightens for the light; a ticker made anew each time would never
    /// get to tick.
    private func changeScreen() {
        guard let ticker, ticker.display != screen?.displayID || ticker.most != screen?.maximumFramesPerSecond
        else { return }
        if let next = makeTicker() { self.ticker = next } else { halt() }
    }

    /// One picture, seen from `time` on (host clock) for `duration` seconds: worked out for the middle of that, so that a hit
    /// is never more than half a picture early or late.
    private func tick(shownAt time: TimeInterval, for duration: TimeInterval) {
        let heard = time + duration / 2
        let elapsed = min(max(heard - (lastTick ?? heard - duration), 0), 0.25)
        lastTick = heard
        let isOn = isPlaying && isWanted
        let sound = services.equalizer.settings
        let shown = signal.step(
            services.equalizer.listenAhead(at: heard), volume: services.player.volume * volume.level,
            balance: sound.isEnabled ? sound.balance : 0, isOn: isOn, elapsed: elapsed)
        frame = signal.frame
        for hit in shown {
            if hit.drum == .kick { onBeat?(heard - hit.age - born) }
            if traces {
                print(String(
                    format: "BOOM light %@ heard=%.4f seen=%.4f off=%+.1f ms", "\(hit.drum)", heard - hit.age, time,
                    (time - heard + hit.age) * 1000))
            }
        }
        onFrame?()
        if !isOn, frame.presence < 0.01 { halt() }
    }

    private func halt() {
        guard ticker != nil else { return }
        ticker = nil
        lastTick = nil
        if let screens { NotificationCenter.default.removeObserver(screens) }
        screens = nil
        volume.stop()
        // The signal stays as it is: it holds the sound just ahead of a pause, which is handed over only once.
        frame = .dark
        onFrame?()
    }

    private func loadPalette(_ url: URL?) {
        coverURL = url
        coverTask?.cancel()
        guard let url else { return show(.fallback) }
        if let known = palettes[url] { return show(known) }
        coverTask = Task { [weak self] in
            let image = try? await ImagePipeline.shared.image(for: url)
            guard let self, !Task.isCancelled else { return }
            let found = image?.cgImage(forProposedRect: nil, context: nil, hints: nil).map(CoverPalette.extract(from:))
            // A cover that will not load gets the yellows now and another try next time it comes round.
            guard let found else { return self.show(.fallback) }
            if self.palettes.count > 64 { self.palettes.removeAll() }
            self.palettes[url] = found
            if self.coverURL == url { self.show(found) }
        }
    }

    private func show(_ newPalette: CoverPalette) {
        guard newPalette != palette else { return }
        palette = newPalette
        onPalette?()
    }
}

/// Calls back before each picture of a screen, as many as it can show while the light is lively and at most 60 a second
/// otherwise, with the moment the picture will be seen (host clock) and for how long. Stops when let go.
@MainActor
private final class ScreenTicker {
    let display: CGDirectDisplayID?
    /// The most pictures a second the screen shows.
    let most: Int
    var isLively: Bool { didSet { setRate() } }
    private let link: CADisplayLink

    init(_ screen: NSScreen, isLively: Bool, onTick: @escaping @MainActor (TimeInterval, TimeInterval) -> Void) {
        display = screen.displayID
        most = screen.maximumFramesPerSecond
        self.isLively = isLively
        link = screen.displayLink(target: Target(onTick), selector: #selector(Target.tick(_:)))
        setRate()
        link.add(to: .main, forMode: .common)
    }

    isolated deinit { link.invalidate() }

    private func setRate() {
        let rate = Float(isLively ? most : min(most, 60))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: rate / 2, maximum: rate, preferred: rate)
    }

    /// The link keeps its target, so the target is not the ticker itself.
    @MainActor
    private final class Target: NSObject {
        private let onTick: @MainActor (TimeInterval, TimeInterval) -> Void

        init(_ onTick: @escaping @MainActor (TimeInterval, TimeInterval) -> Void) { self.onTick = onTick }

        @objc func tick(_ link: CADisplayLink) {
            // A tick that comes late, behind other work, cannot be seen before now.
            onTick(max(link.targetTimestamp, CACurrentMediaTime()), link.targetTimestamp - link.timestamp)
        }
    }
}

private extension NSScreen {
    var displayID: CGDirectDisplayID? { deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID }
}
