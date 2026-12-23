package io.github.boomboom.runtime

import android.annotation.SuppressLint
import android.app.Activity
import android.app.Application
import android.content.Context
import android.content.Intent
import android.net.wifi.WifiManager
import android.os.Bundle
import android.os.PowerManager
import android.os.SystemClock
import androidx.core.content.pm.PackageInfoCompat
import io.github.boomboom.capture.AudioCache
import io.github.boomboom.capture.DownloadLibrary
import io.github.boomboom.capture.StreamBroker
import io.github.boomboom.innertube.InnerTubeClient
import io.github.boomboom.logic.AppServices
import io.github.boomboom.logic.CacheStore
import io.github.boomboom.logic.DownloadStore
import io.github.boomboom.logic.EqualizerStore
import io.github.boomboom.logic.ListeningStore
import io.github.boomboom.logic.PlaybackStatus
import io.github.boomboom.logic.PlayerStore
import io.github.boomboom.logic.PlaylistIndex
import io.github.boomboom.logic.SessionStore
import io.github.boomboom.logic.TopSharing
import io.github.boomboom.logic.UpdateStore
import io.github.boomboom.service.PlaybackService
import io.github.boomboom.web.HiddenBrowser
import io.github.boomboom.web.WebSessionProvider
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import java.io.File
import java.util.UUID

/**
 * The running app's machinery, put together once at process start: the hidden tab, the capture broker, the audio
 * engine, and the stores the screens use. It belongs to the process, not to an activity, so music and fetching go on
 * with every screen closed; the playback service keeps the process alive while they do.
 */
class BoomRuntime(private val context: Context) {
    /** The stores' thread: the main one, through a dispatcher that never runs a new coroutine inside the call. */
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    val storage = PreferencesStore(context)
    val browser = HiddenBrowser(context, storage, scope)
    val cache = AudioCache(File(context.cacheDir, "BoomTracks"))
    val downloads = DownloadLibrary(File(context.filesDir, "BoomDownloads"))
    val broker = StreamBroker(browser, cache, downloads, storage, scope)
    val system = SystemAudio(context)
    val network = NetworkWatch(context)
    val engine = LiveEngine(broker, system, network, scope)
    val api = InnerTubeClient(WebSessionProvider(browser))
    val services: AppServices
    val player: PlayerStore get() = services.player

    /** Counts each time the phone gets a network to use: pages that failed to load try again when it changes. */
    val networkReturns = MutableStateFlow(0)

    /** Called when what the playback service shows may have changed (a fetch started or ended). */
    var onFetchingChange: (() -> Unit)? = null

    private val power = context.getSystemService(PowerManager::class.java)
    private val wifi = context.getSystemService(WifiManager::class.java)
    private val fetchWake: PowerManager.WakeLock = power.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "BoomBoom:fetch").apply {
        setReferenceCounted(false)
    }
    @Suppress("DEPRECATION")
    private val fetchWifi: WifiManager.WifiLock = wifi.createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "BoomBoom:fetch").apply {
        setReferenceCounted(false)
    }

    init {
        val player = PlayerStore(api, engine, storage, scope)
        val equalizer = EqualizerStore(engine, storage, scope)
        equalizer.attach(engine)
        system.onOutputChange = equalizer::outputChanged
        val downloadStore = DownloadStore(engine, storage, scope, downloads.indexFile)
        val ownBuild = PackageInfoCompat.getLongVersionCode(context.packageManager.getPackageInfo(context.packageName, 0))
        val updateNetwork = UpdateNetwork(File(context.cacheDir, "updates"), ownBuild, TestHooks.updateAddresses)
        val updates = UpdateStore(ownBuild, updateNetwork, storage, scope, TestHooks.updateAddresses)
        val session = SessionStore(api, browser, storage, scope)
        // Kept with the app's own files: a store that forgot the counts would take the kept top songs off the phone.
        val listening = ListeningStore(downloadStore, storage, File(context.filesDir, "Listening.json"))
        services = AppServices(
            api = api,
            player = player,
            equalizer = equalizer,
            session = session,
            cache = CacheStore(cache, storage),
            downloads = downloadStore,
            listening = listening,
            // Remembered, so the marks on songs show at launch.
            playlists = PlaylistIndex(api, File(context.filesDir, "Playlists.json")),
            updates = updates,
            topSharing = TopSharing(api, session, listening, scope),
        )
        broker.onFetchingChange = { fetchingChanged() }
        network.onAvailable = {
            browser.networkBecameAvailable()
            networkReturns.value += 1
        }

        // The service is started with the first song, while the app is in front; from then on it keeps itself in the
        // foreground while music plays.
        scope.launch {
            player.state.map { it.status }.distinctUntilChanged().collect { status ->
                if (status == PlaybackStatus.Loading || status == PlaybackStatus.Playing || status == PlaybackStatus.Buffering) {
                    startService()
                }
            }
        }
        traceFirstSounds()
        browser.start()
        services.topSharing?.start()
        lookWhenShown()
        indexPlaylists()
        scope.launch(Dispatchers.IO) { updateNetwork.tidy() }
        updates.start()
    }

    /** One trace line a song: how long the listener waited from choosing it to its first sound. */
    private fun traceFirstSounds() {
        scope.launch {
            var waiting: UUID? = null
            var since = 0L
            player.state.map { it.currentEntryId to it.status }.distinctUntilChanged().collect { (entry, status) ->
                when (status) {
                    PlaybackStatus.Loading -> if (entry != waiting) {
                        waiting = entry
                        since = SystemClock.elapsedRealtime()
                    }
                    PlaybackStatus.Playing -> {
                        if (entry != null && entry == waiting) {
                            BoomTrace.note("first sound of ${player.current?.videoId} after ${SystemClock.elapsedRealtime() - since} ms")
                        }
                        waiting = null
                    }
                    PlaybackStatus.Buffering -> Unit
                    else -> waiting = null
                }
            }
        }
    }

    /** The other devices may have played something while the app was away. */
    private fun lookWhenShown() {
        (context.applicationContext as Application).registerActivityLifecycleCallbacks(object : Application.ActivityLifecycleCallbacks {
            override fun onActivityStarted(activity: Activity) {
                services.topSharing?.lookSoon()
            }
            override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) = Unit
            override fun onActivityResumed(activity: Activity) = Unit
            override fun onActivityPaused(activity: Activity) = Unit
            override fun onActivityStopped(activity: Activity) = Unit
            override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) = Unit
            override fun onActivityDestroyed(activity: Activity) = Unit
        })
    }

    /**
     * Keeps the record of which playlists hold which songs current, in the background: read once the listener is
     * signed in at launch, and forgotten and read again whenever the active account changes.
     */
    private fun indexPlaylists() {
        val session = services.session
        val playlists = services.playlists
        scope.launch {
            var revision = session.revision
            session.state.map { it.revision to it.isSignedIn }.distinctUntilChanged().collect { (now, signedIn) ->
                if (now != revision) {
                    revision = now
                    playlists.clear()
                }
                // Not awaited, so a switch during a read clears at once; the index drops the older read's answer.
                if (signedIn) scope.launch { playlists.refresh() }
            }
        }
    }

    /**
     * While the page fetches, the processor and the Wi-Fi radio stay awake even with the screen off (the audio itself
     * keeps the phone awake while it sounds, but a song is fetched far faster than it plays).
     */
    @SuppressLint("WakelockTimeout")
    private fun fetchingChanged() {
        browser.isBusy = broker.isFetching
        if (broker.isFetching) {
            fetchWake.acquire(10 * 60 * 1000L)
            fetchWifi.acquire()
        } else {
            if (fetchWake.isHeld) fetchWake.release()
            if (fetchWifi.isHeld) fetchWifi.release()
        }
        onFetchingChange?.invoke()
    }

    private var serviceStarted = false

    fun startService() {
        if (serviceStarted) return
        try {
            context.startService(Intent(context, PlaybackService::class.java))
            serviceStarted = true
        } catch (notAllowed: IllegalStateException) {
            // In the background the system refuses; the next song started from the screen starts it.
            BoomTrace.note("playback service could not be started from the background")
        }
    }

    /** The service stopped (the listener closed it, or nothing played): start it again with the next song. */
    fun serviceStopped() {
        serviceStarted = false
    }
}
