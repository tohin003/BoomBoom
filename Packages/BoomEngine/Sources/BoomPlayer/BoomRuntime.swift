import BoomModels
import Foundation

/// The running app's machinery, put together once at launch: the hidden tab, the capture broker, the audio engine,
/// and the stores the screens use.
@MainActor
public final class BoomRuntime {
    public let browser: HiddenBrowser
    public let engine: LiveEngine
    public let services: AppServices

    private let broker: StreamBroker
    private let cache: AudioCache
    private let downloads: DownloadLibrary
    #if canImport(MediaPlayer)
    private let nowPlaying: NowPlayingCenter
    #endif

    /// - Parameters:
    ///   - api: The data client. It should take its session from `browser.sessionSnapshot()`.
    ///   - browser: The hidden tab. Put its web view in a window (`attach(to:)`) and call `start()`.
    ///   - listeningURL: Where the play counts are kept between launches. Required: a store that forgets would take
    ///     the kept top songs off the phone at every launch.
    ///   - playlistsURL: Where it is remembered which playlists hold which songs, so the marks show at launch.
    public init(api: any MusicAPI, browser: HiddenBrowser, listeningURL: URL, playlistsURL: URL) {
        self.browser = browser
        cache = AudioCache()
        downloads = DownloadLibrary()
        broker = StreamBroker(browser: browser, cache: cache, downloads: downloads)
        let system = SystemAudio()
        engine = LiveEngine(broker: broker, system: system)

        let player = PlayerStore(api: api, engine: engine)
        let equalizer = EqualizerStore()
        equalizer.outputChanged(to: system.output)
        system.onOutputChanged = { [weak equalizer] in equalizer?.outputChanged(to: $0) }
        equalizer.attach(engine)
        let downloadStore = DownloadStore(backend: engine, indexURL: downloads.indexURL)
        services = AppServices(
            api: api, player: player, equalizer: equalizer,
            session: SessionStore(api: api, backend: browser),
            cache: CacheStore(backend: AudioCacheSettings(cache)),
            downloads: downloadStore,
            listening: ListeningStore(
                downloads: downloadStore, fileURL: listeningURL,
                ownerDefaults: Bundle.main.object(forInfoDictionaryKey: "BoomOwnerDefaults") as? String == "YES"),
            playlists: PlaylistIndex(api: api, fileURL: playlistsURL))
        services.topSharing = TopSharing(api: api, session: services.session, listening: services.listening)
        #if canImport(MediaPlayer)
        nowPlaying = NowPlayingCenter(player: player)
        #endif
        #if os(macOS)
        services.video = VideoStore(engine: engine, player: player)
        #endif
    }
}
