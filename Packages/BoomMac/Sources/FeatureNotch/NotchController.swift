import AppKit
import BoomDesign
import BoomPlayer
import Observation

/// The top of the screen as part of the player: a soft light along its edge, round the MacBook's notch, that follows the
/// song and the cover's colours, and an island that drops out of the notch on a click. On a Mac without a notch there
/// is the light alone; it follows screens as they come and go.
///
///     let notch = NotchController(services: services, openApp: { … })
///     notch.start()
@MainActor
public final class NotchController {
    private let services: AppServices
    private let openApp: @MainActor () -> Void
    private let model: NotchModel
    private let defaults = UserDefaults.standard

    /// The screen edge the windows were made for.
    private var place: LightPlace?
    /// Over the notch for as long as there is one.
    private var island: IslandWindow?
    /// Made when the light starts, gone when it ends (`drawLight`).
    private var light: LightWindow?
    private var observers: [(NotificationCenter, any NSObjectProtocol)] = []
    /// Follows whether music plays.
    private var watcher: Task<Void, Never>?
    /// While music plays and something shows it: looks every two seconds whether the windows are really there.
    private var rounds: Task<Void, Never>?
    /// While the screens settle after a change.
    private var settling: Task<Void, Never>?
    private var lastScreenChange = ContinuousClock.now
    private var lastFrame = ContinuousClock.now
    private var isStarted = false
    private var isPlaying = false
    private var isHovering = false
    private var isIslandOpen = false
    private var isLightingOn = NotchSettings.defaultLighting
    private var intensity = NotchSettings.defaultIntensity

    public init(services: AppServices, openApp: @escaping @MainActor () -> Void) {
        self.services = services
        self.openApp = openApp
        model = NotchModel(services: services)
        model.onFrame = { [weak self] in
            self?.lastFrame = .now
            self?.drawLight()
        }
        model.onPalette = { [weak self] in
            guard let self else { return }
            self.light?.setPalette(self.palette)
        }
    }

    /// Safe to call twice.
    public func start() {
        guard !isStarted else { return }
        isStarted = true
        LightPainter.prepare()
        readSettings()
        let workspace = NSWorkspace.shared.notificationCenter
        follow(.default, NSApplication.didChangeScreenParametersNotification) { $0.screensChanged() }
        follow(workspace, NSWorkspace.didWakeNotification) { $0.screensChanged() }
        follow(workspace, NSWorkspace.screensDidWakeNotification) { $0.screensChanged() }
        follow(workspace, NSWorkspace.activeSpaceDidChangeNotification) { $0.checkWindows() }
        follow(.default, UserDefaults.didChangeNotification) { $0.readSettings() }
        checkWindows()
        model.start()
        let player = services.player
        watcher = Task { [weak self] in
            for await isPlaying in Observations({ player.status == .playing || player.status == .buffering }) {
                self?.isPlaying = isPlaying
                self?.updateRounds()
            }
        }
    }

    public func stop() {
        guard isStarted else { return }
        isStarted = false
        observers.forEach { $0.removeObserver($1) }
        observers = []
        watcher?.cancel()
        settling?.cancel()
        isPlaying = false
        model.stop()
        removeWindows()
        updateWanted()
    }

    private func follow(_ center: NotificationCenter, _ name: Notification.Name, _ act: @escaping @MainActor (NotchController) -> Void) {
        observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { act(self) } }
        }))
    }

    // MARK: Windows

    /// The notch is known, and windows settle, only a while after the system says that the screens changed: looks at
    /// once and each second until four after the last change. The system says so a hundred times a second while a
    /// screen brightens for the light, so one task looks for them all.
    private func screensChanged() {
        lastScreenChange = .now
        guard settling == nil else { return }
        settling = Task { [weak self] in
            while !Task.isCancelled, let self {
                self.checkWindows()
                guard self.lastScreenChange.duration(to: .now) < .seconds(4) else { break }
                try? await Task.sleep(for: .seconds(1))
            }
            self?.settling = nil
        }
    }

    private func updateRounds() {
        let isNeeded = isPlaying && model.isWanted
        guard isNeeded != (rounds != nil) else { return }
        rounds?.cancel()
        rounds = isNeeded ? Task { [weak self] in
            self?.checkWindows()
            while true {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self else { return }
                self.checkFrames()
                self.checkWindows()
            }
        } : nil
    }

    /// Compares what should be on screen with what the screens and the window server say, and makes anew what is
    /// missing, hidden, on a Space out of sight, out of its place or on a wrong level.
    private func checkWindows() {
        guard isStarted else { return }
        let found = currentPlace()
        if found != place {
            NotchLog.logger.notice("""
                the light's screen is now \(found.map { "\($0.screen)" } ?? "none", privacy: .public), \
                its notch \(found?.notch.map { "\($0.notch)" } ?? "none", privacy: .public)
                """)
            placeWindows(found)
        } else if let island, let fault = WindowFacts.fault(
            seen: WindowFacts(of: island.panel), wanted: WindowFacts(frame: island.frame, level: NotchLevel.island.rawValue)) {
            NotchLog.logger.notice("the island's window \(fault, privacy: .public): made anew")
            placeWindows(found)
        } else if let light, let fault = WindowFacts.fault(
            seen: WindowFacts(of: light.window),
            wanted: WindowFacts(frame: light.place.lightFrame, level: NotchLevel.light.rawValue)) {
            NotchLog.logger.notice("the light's window \(fault, privacy: .public): made anew")
            removeLight()
            drawLight()
        }
    }

    /// The model's numbers must keep coming while music plays; when they stopped, it starts afresh.
    private func checkFrames() {
        guard model.isWanted, lastFrame.duration(to: .now) > .seconds(1), CGDisplayIsAsleep(CGMainDisplayID()) == 0
        else { return }
        NotchLog.logger.notice("no numbers for the light for a second: started afresh")
        model.stop()
        model.start()
    }

    /// Makes the windows for a screen's edge, in place of those there were; nil when there is no screen.
    private func placeWindows(_ found: LightPlace?) {
        removeWindows()
        place = found
        if let geometry = found?.notch {
            let island = IslandWindow(
                geometry: geometry, model: model, services: services,
                openApp: { [weak self] in
                    self?.island?.close()
                    self?.openApp()
                })
            island.onHover = { [weak self] in self?.hoverChanged($0) }
            island.onOpenChange = { [weak self] in self?.islandChanged(isOpen: $0) }
            island.show()
            self.island = island
        }
        NotchPresence.shared.hasNotch = found?.notch != nil
        updateWanted()
        drawLight()
    }

    private func removeWindows() {
        island?.tearDown()
        island = nil
        removeLight()
        isHovering = false
        if isIslandOpen { islandChanged(isOpen: false) }
    }

    private func removeLight() {
        light?.leave()
        light = nil
    }

    // MARK: Following the listener and the settings

    private func hoverChanged(_ hovering: Bool) {
        guard hovering != isHovering else { return }
        isHovering = hovering
        onEvent?(hovering ? "pointer on the notch" : "pointer off the notch")
        drawLight()
    }

    private func islandChanged(isOpen: Bool) {
        isIslandOpen = isOpen
        onEvent?(isOpen ? "island open" : "island closed")
        updateWanted()
        drawLight()
    }

    private func readSettings() {
        let on = NotchSettings.isLightingOn(in: defaults), level = NotchSettings.intensity(in: defaults)
        guard on != isLightingOn || level != intensity else { return }
        isLightingOn = on
        intensity = level
        updateWanted()
        drawLight()
    }

    /// The model reads the music only while something shows it.
    private func updateWanted() {
        model.isWanted = place != nil && (isLightingOn || isIslandOpen)
        updateRounds()
    }

    /// The one place the light is made, drawn and ended, from what is true now (`LightLook`).
    private func drawLight() {
        let look = LightLook(
            pointerOnNotch: isHovering, islandCovers: isIslandOpen, isLightingOn: isLightingOn, isRunning: model.isRunning)
        guard look.isVisible, let place else {
            model.isLively = isIslandOpen
            return removeLight()
        }
        if light == nil {
            let scale = NSScreen.screens.first { $0.frame == place.screen }?.backingScaleFactor ?? 2
            light = LightWindow(place: place, scale: scale, palette: palette)
        }
        var frame = model.frame, time = CACurrentMediaTime()
        if let script {
            let scripted = script()
            time = scripted.time
            (frame.level, frame.kick, frame.snare, frame.hat, frame.tilt, frame.voice, frame.tones) = (
                scripted.level, scripted.kick, scripted.snare, scripted.hat, scripted.tilt, scripted.voice, scripted.tones)
        }
        light?.draw(
            frame, look: look, intensity: intensity, isLightingOn: isLightingOn, isMoving: model.isRunning, time: time)
        // The pointer's own moves are worth it too; under the island its bars are.
        model.isLively = isHovering || light?.isLively == true
    }

    private var palette: CoverPalette { scriptedPalette ?? model.palette }

    // MARK: For the demo

    /// Pretends there is no notch, for trying a Mac without one; a change of screens shows it again once false.
    @_spi(Demo) public var hidesNotch = false
    /// Where that screen is then, in place of the real one.
    @_spi(Demo) public var pretendedScreen: CGRect?

    private func currentPlace() -> LightPlace? {
        guard hidesNotch else { return LightPlace.current() }
        return (pretendedScreen ?? NSScreen.screens.first?.frame).map { LightPlace(screen: $0, notch: nil) }
    }

    /// Opens the island as a click on the notch would.
    @_spi(Demo) public func openIsland() {
        island?.open()
    }

    /// Closes the island as Escape would.
    @_spi(Demo) public func closeIsland() {
        island?.close()
    }

    /// As if the pointer came onto the notch, or left it.
    @_spi(Demo) public func setHovering(_ hovering: Bool) {
        hoverChanged(hovering)
    }

    /// The light's window while it shines, and the island's while there is a notch.
    @_spi(Demo) public var windows: (light: NSWindow?, island: NSWindow?) { (light?.window, island?.panel) }

    /// Where the light's window belongs.
    @_spi(Demo) public var lightFrame: CGRect? { place?.lightFrame }

    /// The light's numbers now, each 0...1, and whether it follows the music: for logs.
    @_spi(Demo) public var levels: (presence: Double, level: Double, kick: Double, voice: Double, isRunning: Bool) {
        (model.frame.presence, model.frame.level, model.frame.kick, model.frame.voice, model.isRunning)
    }

    /// Numbers to draw in place of the music's, at a time of their own: a moment can be held still for a picture.
    @_spi(Demo) public struct Scripted {
        public var time: Double
        public var level = 0.0, kick = 0.0, snare = 0.0, hat = 0.0, tilt = 0.0, voice = 0.0
        /// `LightFrame.toneCount` of them, low to high.
        public var tones = [Double](repeating: 0, count: LightFrame.toneCount)
        public init(time: Double) { self.time = time }
    }
    @_spi(Demo) public var script: (@MainActor () -> Scripted)?

    /// Colours to draw in place of the cover's.
    @_spi(Demo) public var scriptedPalette: CoverPalette? {
        didSet { light?.setPalette(palette) }
    }

    /// Told when the pointer comes onto the notch or leaves it, and when the island opens or closes.
    @_spi(Demo) public var onEvent: ((String) -> Void)?

    /// Told, on any thread, of each picture's moment on the screen (host clock).
    @_spi(Demo) public func onShown(_ told: @escaping @Sendable (Double) -> Void) {
        LightPainter.onShown.withLock { $0 = told }
    }

    /// Called with the seconds since start at each detected beat.
    @_spi(Demo) public var onBeat: ((Double) -> Void)? {
        get { model.onBeat }
        set { model.onBeat = newValue }
    }
}

/// How the light looks, from the pointer, the island, the setting and the music. The island covers the notch while
/// it is open and while it closes; under it the light neither shows nor answers the pointer.
struct LightLook: Equatable {
    var isVisible: Bool
    /// 0...1: how far the light lifts for the pointer.
    var hover: Double
    var isSwollen: Bool
}

extension LightLook {
    init(pointerOnNotch: Bool, islandCovers: Bool, isLightingOn: Bool, isRunning: Bool) {
        let answersPointer = pointerOnNotch && !islandCovers
        self.init(
            isVisible: !islandCovers && ((isLightingOn && isRunning) || pointerOnNotch),
            hover: answersPointer ? 1 : 0, isSwollen: answersPointer)
    }
}
