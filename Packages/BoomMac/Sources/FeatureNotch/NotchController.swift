import AppKit
import BoomPlayer

/// The MacBook's notch as part of the player: a soft light around it that follows the beat, the loudness and the
/// cover's colours, and an island that drops out of it on a click. Does nothing on a Mac without a notch, and
/// appears when a screen with one arrives.
///
///     let notch = NotchController(services: services, openApp: { … })
///     notch.start()
@MainActor
public final class NotchController {
    private let services: AppServices
    private let openApp: @MainActor () -> Void
    private let model: NotchModel
    private let defaults = UserDefaults.standard

    private var geometry: NotchGeometry?
    private var light: LightWindow?
    private var island: IslandWindow?
    private var observers: [any NSObjectProtocol] = []
    private var isStarted = false
    private var isHovering = false
    private var isIslandOpen = false
    /// The swell last sent to the light, which is told only of a change.
    private var isSwollen = false
    private var isLightingOn = NotchSettings.defaultLighting
    private var intensity = NotchSettings.defaultIntensity

    public init(services: AppServices, openApp: @escaping @MainActor () -> Void) {
        self.services = services
        self.openApp = openApp
        model = NotchModel(services: services)
        model.onFrame = { [weak self] in self?.drawLight(duration: 1 / 30) }
        model.onPalette = { [weak self] in
            guard let self else { return }
            self.light?.setPalette(self.model.palette, animated: true)
        }
    }

    /// Safe to call twice.
    public func start() {
        guard !isStarted else { return }
        isStarted = true
        readSettings()
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) {
                [weak self] _ in MainActor.assumeIsolated { self?.placeWindows() }
            },
            center.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) {
                [weak self] _ in MainActor.assumeIsolated { self?.readSettings() }
            },
        ]
        placeWindows()
        model.start()
    }

    public func stop() {
        guard isStarted else { return }
        isStarted = false
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        model.stop()
        removeWindows()
        geometry = nil
        updateWanted()
    }

    // MARK: Windows

    /// Puts the windows on the screen with a notch, after any change of screens; removes them when there is none.
    private func placeWindows() {
        let found = hidesNotch ? nil : NotchGeometry.current()
        defer { updateWanted() }
        guard found != geometry else { return }
        removeWindows()
        geometry = found
        guard let found else { return }
        let scale = NSScreen.screens.first { $0.frame == found.screen }?.backingScaleFactor ?? 2
        light = LightWindow(geometry: found, scale: scale, palette: model.palette)
        let island = IslandWindow(
            geometry: found, model: model, services: services,
            openApp: { [weak self] in
                self?.island?.close()
                self?.openApp()
            })
        island.onHover = { [weak self] in self?.hoverChanged($0) }
        island.onOpenChange = { [weak self] in self?.islandChanged(isOpen: $0) }
        island.show()
        self.island = island
        drawLight(duration: 0)
    }

    private func removeWindows() {
        island?.tearDown()
        island = nil
        light?.close()
        light = nil
        isHovering = false
        isSwollen = false
        if isIslandOpen { islandChanged(isOpen: false) }
    }

    // MARK: Following the listener and the settings

    private func hoverChanged(_ hovering: Bool) {
        guard hovering != isHovering else { return }
        isHovering = hovering
        onEvent?(hovering ? "pointer on the notch" : "pointer off the notch")
        drawLight(duration: 0.25)
    }

    private func islandChanged(isOpen: Bool) {
        isIslandOpen = isOpen
        onEvent?(isOpen ? "island open" : "island closed")
        updateWanted()
        drawLight(duration: 0.2)
    }

    private func readSettings() {
        let on = NotchSettings.isLightingOn(in: defaults), level = NotchSettings.intensity(in: defaults)
        guard on != isLightingOn || level != intensity else { return }
        isLightingOn = on
        intensity = level
        updateWanted()
        drawLight(duration: 0.3)
    }

    /// The model reads the meters only while something shows them: never on a Mac without a notch.
    private func updateWanted() {
        model.isWanted = geometry != nil && (isLightingOn || isIslandOpen)
    }

    /// The one place the light is told what to show, from what is true now (`LightLook`).
    private func drawLight(duration: Double) {
        guard let light else { return }
        let look = LightLook(
            pointerOnNotch: isHovering, islandCovers: isIslandOpen, isLightingOn: isLightingOn, isRunning: model.isRunning)
        light.render(model.frame, hover: look.hover, intensity: intensity, isLightingOn: isLightingOn, duration: duration)
        light.setVisible(look.isVisible)
        // Each call starts the spring again, so only a change is sent.
        if look.isSwollen != isSwollen {
            isSwollen = look.isSwollen
            light.setSwell(look.isSwollen)
        }
    }

    // MARK: For the demo

    /// Pretends there is no notch, for trying a Mac without one; a change of screens shows it again once false.
    @_spi(Demo) public var hidesNotch = false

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

    /// The light's and the island's windows, while there is a notch.
    @_spi(Demo) public var windows: (light: NSWindow, island: NSWindow)? {
        guard let light, let island else { return nil }
        return (light.window, island.panel)
    }

    /// The light's numbers now, each 0...1, and whether it reads the meters: for logs.
    @_spi(Demo) public var levels: (presence: Double, energy: Double, beat: Double, isRunning: Bool) {
        (model.frame.presence, model.frame.energy, model.frame.beat, model.isRunning)
    }

    /// Told when the pointer comes onto the notch or leaves it, and when the island opens or closes.
    @_spi(Demo) public var onEvent: ((String) -> Void)?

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
