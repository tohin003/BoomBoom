import AppKit
import BoomDesign
import BoomModels
import BoomPlayer
import Observation

/// The one model the light and the island draw. While music plays it reads the output meter, the player's and the
/// Mac's volume and the cover about 30 times a second, and works out every number they show (`frame`, `palette`).
/// After a pause it fades out, then stops: no timer, no meter, no volume listener.
@MainActor
@Observable
final class NotchModel {
    private(set) var frame = LightFrame.dark
    /// The current cover's colours, or the brand's yellows.
    private(set) var palette = CoverPalette.fallback
    /// The task that ticks, about 30 times a second: from playback starting until the light has faded out after it
    /// stopped. Nil while stopped.
    private var ticker: Task<Void, Never>?
    /// Whether the model ticks (and so reads the meters).
    var isRunning: Bool { ticker != nil }

    /// Whether anything shows the signal: the light is switched on, or the island is open.
    var isWanted = true {
        didSet { if isWanted != oldValue { update() } }
    }

    /// After each tick, and once when the model stops.
    @ObservationIgnored var onFrame: (() -> Void)?
    /// When the cover's colours change.
    @ObservationIgnored var onPalette: (() -> Void)?
    /// When a beat is detected, with the seconds since the model was made.
    @ObservationIgnored var onBeat: ((Double) -> Void)?

    @ObservationIgnored private let services: AppServices
    @ObservationIgnored private let volume = SystemVolume()
    @ObservationIgnored private var signal = LightSignal()
    @ObservationIgnored private var isPlaying = false
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var coverURL: URL?
    @ObservationIgnored private var coverTask: Task<Void, Never>?
    @ObservationIgnored private var palettes: [URL: CoverPalette] = [:]
    @ObservationIgnored private let born = ContinuousClock.now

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
        signal.restart()
        services.equalizer.startMetering()
        volume.start()
        ticker = Task { [weak self] in
            var last = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                let now = ContinuousClock.now
                guard let self, !Task.isCancelled else { return }
                self.tick(elapsed: min((now - last) / .seconds(1), 0.25))
                last = now
            }
        }
    }

    private func tick(elapsed: Double) {
        let meter = services.equalizer.meter
        let reading = MeterReading(rmsLeft: meter.rmsLeft, rmsRight: meter.rmsRight, spectrum: meter.spectrum)
        let isOn = isPlaying && isWanted
        let beat = signal.step(reading, volume: services.player.volume * volume.level, isOn: isOn, elapsed: elapsed)
        frame = signal.frame
        if beat { onBeat?((ContinuousClock.now - born) / .seconds(1)) }
        onFrame?()
        if !isOn, frame.presence < 0.004 { halt() }
    }

    private func halt() {
        guard let ticker else { return }
        ticker.cancel()
        self.ticker = nil
        services.equalizer.stopMetering()
        volume.stop()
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
