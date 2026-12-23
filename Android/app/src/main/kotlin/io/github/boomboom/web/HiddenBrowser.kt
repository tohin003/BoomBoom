package io.github.boomboom.web

import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.ApplicationInfo
import android.graphics.Bitmap
import android.graphics.Canvas
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.os.SystemClock
import android.view.View
import android.webkit.CookieManager
import android.webkit.JavascriptInterface
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebStorage
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.webkit.JavaScriptReplyProxy
import androidx.webkit.Profile
import androidx.webkit.ProfileStore
import androidx.webkit.ScriptHandler
import androidx.webkit.UserAgentMetadata
import androidx.webkit.WebMessageCompat
import androidx.webkit.WebSettingsCompat
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import io.github.boomboom.capture.StreamBroker
import io.github.boomboom.capture.safeFileName
import io.github.boomboom.innertube.InnerTubeSession
import io.github.boomboom.logic.BackendState
import io.github.boomboom.logic.KeyValueStore
import io.github.boomboom.logic.SessionBackend
import io.github.boomboom.logic.SessionProfile
import io.github.boomboom.runtime.BoomTrace
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicLong
import kotlin.coroutines.resume

/**
 * The hidden browser tab: one WebView on music.youtube.com, with ads stripped, kept silent, and with the iPhone
 * app's page script inside (`boom-tap.js`, run at document start). It holds the listener's Google sign-in (the
 * WebView profile's own cookies), and its player fetches the audio that the app then plays itself.
 *
 * The WebView belongs to the process, not to an activity: it is made with the application context and is never put
 * in a window. Unseen, the page counts as hidden and its own timers are slowed, which is why the capture broker
 * drives it from the app's side on a timer of its own. Its renderer is bound as important even when the app is in
 * the background, so the system does not reclaim it while music plays.
 *
 * Up to three Google accounts are kept apart in WebView profiles (`androidx.webkit` `ProfileStore`), each with its
 * own cookies and storage. Only the active profile has a WebView; switching takes that one down and builds a new one
 * on the other profile. A WebView without profiles keeps one account.
 *
 * Everything here runs on the main thread.
 */
class HiddenBrowser(
    private val context: Context,
    private val storage: KeyValueStore,
    private val scope: CoroutineScope,
) : SessionBackend {
    /** Where the tab stands. Every change goes through [move]. */
    sealed class TabPhase {
        /**
         * The start page is loading: at launch, after a failure, after the sign-in changed, or in a new WebView after
         * an account switch.
         */
        data object Loading : TabPhase()

        /**
         * A page is in. [hasPlayer] turns true once its player takes commands (the site makes the player when a page
         * is opened onto a song, and keeps it from then on).
         */
        data class Loaded(val atMillis: Long, val hasPlayer: Boolean) : TabPhase()

        /** The capture broker is opening a song's own page in the tab. To the rest of the app the tab stays usable. */
        data object SwitchingPage : TabPhase()

        data class Failed(val message: String) : TabPhase()

        /** For the trace and the debug screen. */
        val label: String
            get() = when (this) {
                Loading -> "loading"
                is Loaded -> if (hasPlayer) "ready" else "loaded"
                SwitchingPage -> "opening"
                is Failed -> "failed"
            }
    }

    var phase: TabPhase = TabPhase.Loading
        private set

    override val state: BackendState
        get() = when (val now = phase) {
            TabPhase.Loading -> BackendState.Starting
            is TabPhase.Loaded, TabPhase.SwitchingPage -> BackendState.Ready
            is TabPhase.Failed -> BackendState.Failed(now.message)
        }

    override var isSignedIn: Boolean = false
        private set
    override var onChange: (() -> Unit)? = null

    /** Called for everything the script reports. */
    var onEvent: ((TapEvent) -> Unit)? = null

    /** Called on every change of [phase], and when the WebView is replaced (the capture broker listens). */
    var onPhaseChange: (() -> Unit)? = null

    /** True once the page's player takes commands. */
    val isPlayerReady: Boolean get() = (phase as? TabPhase.Loaded)?.hasPlayer == true

    /** True when the page in the tab is a song's own page, which makes its player a moment after it loads. */
    val isOnSongPage: Boolean get() = Uri.parse(webView.url ?: "").path == "/watch"

    /** When the page in the tab finished loading (elapsed-realtime milliseconds); null while one is on its way. */
    val pageLoadedAt: Long? get() = (phase as? TabPhase.Loaded)?.atMillis

    /** Whether this WebView keeps several profiles apart. Without it there is one account. */
    val supportsProfiles: Boolean = WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)

    /** The tab presents itself as desktop Chrome, so it gets the full web app and its media-source player. */
    val userAgent: String = desktopUserAgent(context)

    /** The tab. It is replaced when the listener switches accounts or its renderer dies, so it is read afresh. */
    var webView: WebView
        private set

    /** Every profile, the default one first, then in the order they were added. */
    var profileIds: List<String>
        private set
    var activeProfileId: String
        private set

    /** The active profile's page values. */
    private var page: PageSession
    private val adRules = AdRules.load(context)

    /** What the page only shows: nobody sees it, and it costs the listener data and the page its time. */
    private val tabRules = AdRules.load(context, "tab-rules.json")

    /** Whether [tabRules] are applied, and whether the page builds its own shelves. Only [setTestSwitches] changes them. */
    @Volatile
    var appliesTabRules = true
        private set
    var showsShelves = false
        private set
    private val tap: String
    private var tapHandler: ScriptHandler? = null
    private var hasStarted = false
    private var mainFrameFailed = false

    /**
     * The page being loaded, while one is on its way: the page being left can still report for a moment, and its
     * player must not be taken for the new page's.
     */
    private var expectedPage: String? = null
    private var cookieCheck: Job? = null

    /** While the tab is failed: the wait before it is loaded again by itself, and how many times that was tried. */
    private var retry: Job? = null
    private var retriesSinceLoaded = 0
    private val main = Handler(Looper.getMainLooper())

    /**
     * Frames for the unseen page. A WebView that is never drawn gives its page next to no animation frames (measured:
     * one every second and a half), and the site does its own background work on them: making its player, and the
     * session check after which it hands out whole songs rather than their first minute. So the tab is "drawn" into a
     * single pixel many times a second: each draw is one frame for the page and costs next to nothing.
     */
    private val framePixel = Canvas(Bitmap.createBitmap(1, 1, Bitmap.Config.ARGB_8888))
    private val frameTick = object : Runnable {
        override fun run() {
            try {
                webView.draw(framePixel)
            } catch (failure: RuntimeException) {
                // A WebView between two lives (its renderer just gone): the next tick meets the new one.
            }
            main.postDelayed(this, frameInterval())
        }
    }

    /** When the page last had something to do: a load, a new player, the end of a fetch. */
    private var livelyAt = SystemClock.elapsedRealtime()

    /**
     * True while the app is fetching a song through the page (the capture broker says so). The page then gets its
     * frames at the full rate; an idle page gets a few a second, which keeps the phone's processor at rest.
     */
    var isBusy: Boolean = false
        set(value) {
            if (value == field) return
            field = value
            livelyAt = SystemClock.elapsedRealtime()
            if (value) {
                // Not at the idle rate's next tick: now.
                main.removeCallbacks(frameTick)
                main.post(frameTick)
            }
        }

    private fun frameInterval(): Long {
        val settling = SystemClock.elapsedRealtime() - livelyAt < SETTLE_MILLIS
        return if (isBusy || settling || phase !is TabPhase.Loaded) FRAME_MILLIS else IDLE_FRAME_MILLIS
    }

    /** The script's messages are read off the main thread, in order, then handed back to it. */
    private val reader = Executors.newSingleThreadExecutor { runnable -> Thread(runnable, "boom-bridge").apply { isDaemon = true } }
    private val bridgeNanos = AtomicLong()
    private val bridgeBytes = AtomicLong()
    private val bridgeMessages = AtomicLong()

    init {
        // The script looks for the iPhone's message handler; here the same name leads to this object.
        tap = "window.webkit = window.webkit || {}; window.webkit.messageHandlers = { boom: { postMessage: " +
            "function (m) { BoomNative.postMessage(JSON.stringify(m)); } } };\n" +
            context.assets.open("boom-tap.js").bufferedReader().use { it.readText() }

        val ids = mutableListOf(DEFAULT_PROFILE)
        if (supportsProfiles) {
            for (id in savedProfileIds()) {
                if (isValidId(id) && id !in ids && ids.size < MAXIMUM_PROFILES) ids += id
            }
        }
        val wanted = storage.getString(ACTIVE_PROFILE_KEY) ?: DEFAULT_PROFILE
        val active = if (wanted in ids) wanted else DEFAULT_PROFILE
        // A profile that is neither active nor signed in was left by an "add account" the app was closed during.
        ids.removeAll { it != DEFAULT_PROFILE && it != active && !savedPage(it).isSignedIn }
        profileIds = ids
        activeProfileId = active
        page = savedPage(active)
        // The cookies are read fresh from the profile's store; the remembered flag only bridges the first moments.
        isSignedIn = page.isSignedIn
        if ((context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0) WebView.setWebContentsDebuggingEnabled(true)
        webView = makeWebView(active)
        saveProfiles()
        BoomTrace.note(
            "browser: WebView ${WebViewCompat.getCurrentWebViewPackage(context)?.versionName ?: "?"}, " +
                "profiles=${if (supportsProfiles) "yes" else "no (one account)"}, " +
                "document-start=${WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)}, " +
                "listener=${WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)}",
        )
        scope.launch {
            refreshCookies()
            deleteForgottenProfiles()
        }
        main.postDelayed(frameTick, FRAME_MILLIS)
    }

    // MARK: Loading

    /** Loads YouTube Music in the tab. */
    fun start() {
        hasStarted = true
        if (webView.url != null) return
        reload()
    }

    override fun reload() {
        move(TabPhase.Loading)
        loadStartPage()
    }

    private fun loadStartPage() {
        val url = startPage(isSignedIn, storage.getString(StreamBroker.LAST_SONG_KEY))
        expectedPage = pageKey(url)
        webView.loadUrl(url)
    }

    /** For measuring in debug builds: what the tab leaves out, on or off, from a fresh page on. */
    fun setTestSwitches(tabRules: Boolean, shelves: Boolean) {
        appliesTabRules = tabRules
        showsShelves = shelves
        BoomTrace.note("tab rules ${if (tabRules) "on" else "off"}, the page's shelves ${if (shelves) "on" else "off"}")
        addTap(webView)
        reload()
    }

    /** Opens a page of the site in the tab (a song's own page, when the player is not there yet). */
    fun open(url: String) {
        expectedPage = pageKey(url)
        move(TabPhase.SwitchingPage)
        webView.loadUrl(url)
    }

    /** A message from a page other than the one being loaded, while one is on its way, comes from the page being left. */
    private fun isFromPageBeingLeft(href: String?): Boolean {
        val expected = expectedPage ?: return false
        if (phase != TabPhase.Loading && phase != TabPhase.SwitchingPage) return false
        return href != null && pageKey(href) != expected
    }

    /**
     * The one place the tab's phase changes. [always] announces it even when the phase stays the same: a new WebView
     * starts in `Loading` too, and the capture broker must hear that the page under its fetch is gone.
     */
    private fun move(next: TabPhase, always: Boolean = false) {
        if (next == phase && !always) return
        val before = state
        phase = next
        when (next) {
            TabPhase.Loading -> BoomTrace.note("tab loading")
            is TabPhase.Loaded -> BoomTrace.note("tab loaded ${Uri.parse(webView.url ?: "-").path ?: "-"} player=${next.hasPlayer} signedIn=$isSignedIn")
            TabPhase.SwitchingPage -> BoomTrace.note("tab opening a song's page")
            is TabPhase.Failed -> BoomTrace.note("tab failed: ${next.message}")
        }
        retry?.cancel()
        retry = null
        // A page on its way in, or just in, has work to do (its player, its session check): full frames for a while.
        livelyAt = SystemClock.elapsedRealtime()
        main.removeCallbacks(frameTick)
        main.post(frameTick)
        when (next) {
            is TabPhase.Loaded -> retriesSinceLoaded = 0
            is TabPhase.Failed -> scheduleRetry()
            TabPhase.Loading, TabPhase.SwitchingPage -> Unit
        }
        if (state != before || always) onChange?.invoke()
        onPhaseChange?.invoke()
    }

    /**
     * A tab that failed to load is loaded again by itself, a little later each time, so music can start once the
     * connection is back without the listener having to do anything (or even know there is a tab).
     */
    private fun scheduleRetry() {
        val wait = RETRY_WAITS_MILLIS[minOf(retriesSinceLoaded, RETRY_WAITS_MILLIS.size - 1)]
        retriesSinceLoaded += 1
        retry = scope.launch {
            delay(wait)
            if (phase is TabPhase.Failed && hasStarted) {
                BoomTrace.note("tab loads again after a failure (try $retriesSinceLoaded)")
                reload()
            }
        }
    }

    /** The phone has a network again: a failed tab does not wait out its pause. */
    fun networkBecameAvailable() {
        if (phase is TabPhase.Failed && hasStarted) {
            BoomTrace.note("tab loads again: the network is back")
            reload()
        }
    }

    /** A page finished loading, or its player appeared. */
    private fun pageArrived(hasPlayer: Boolean) {
        when (val now = phase) {
            is TabPhase.Loaded -> if (hasPlayer && !now.hasPlayer) move(TabPhase.Loaded(now.atMillis, true))
            TabPhase.Loading, TabPhase.SwitchingPage, is TabPhase.Failed ->
                move(TabPhase.Loaded(SystemClock.elapsedRealtime(), hasPlayer))
        }
    }

    // MARK: Talking to the page

    /**
     * Runs one of the script's commands and returns its answer: a [JSONObject], [JSONArray], [String], [Number],
     * [Boolean], or null (also when it threw).
     */
    suspend fun call(expression: String): Any? {
        val text = evaluate("(function(){ try { return $expression; } catch (e) { return null; } })()") ?: return null
        return try {
            JSONTokener(text).nextValue().takeUnless { it == JSONObject.NULL }
        } catch (failure: org.json.JSONException) {
            null
        }
    }

    /** For diagnostics: evaluates an expression in the page and gives its answer as text (JSON for objects). */
    suspend fun inspect(expression: String): String {
        val script = "(function(){ try { var v = ($expression); return typeof v === 'string' ? v : JSON.stringify(v); } " +
            "catch (e) { return 'threw: ' + e; } })()"
        val text = evaluate(script) ?: return "no answer"
        return try {
            (JSONTokener(text).nextValue() as? String) ?: text
        } catch (failure: org.json.JSONException) {
            text
        }
    }

    private suspend fun evaluate(script: String): String? = suspendCancellableCoroutine { continuation ->
        try {
            webView.evaluateJavascript(script) { answer -> if (continuation.isActive) continuation.resume(answer) }
        } catch (failure: IllegalStateException) {
            continuation.resume(null)
        }
    }

    private fun receive(view: WebView, message: String) {
        reader.execute {
            val start = System.nanoTime()
            val event = TapEvent.parse(message)
            bridgeNanos.addAndGet(System.nanoTime() - start)
            bridgeBytes.addAndGet(message.length.toLong())
            bridgeMessages.incrementAndGet()
            if (event != null) main.post { if (view === webView) handle(event) }
        }
    }

    private fun handle(event: TapEvent) {
        val href = when (event) {
            is TapEvent.Hello -> event.href
            is TapEvent.Ready -> event.href
            else -> null
        }
        if (href != null && isFromPageBeingLeft(href)) {
            BoomTrace.note("a message from the page being left: ignored")
            return
        }
        if (event is TapEvent.Ready) {
            pageArrived(hasPlayer = true)
            refreshPageSession()
        }
        onEvent?.invoke(event)
    }

    /** The bridge's cost so far: messages, characters, and milliseconds spent reading them (off the main thread). */
    fun bridgeSummary(): String =
        String.format(java.util.Locale.ROOT, "%d messages, %.1f MB, %.0f ms reading", bridgeMessages.get(),
            bridgeBytes.get() / 1e6, bridgeNanos.get() / 1e6)

    /** Ad and tracking requests refused since launch. */
    val refusedRequests: Long get() = adRules.refused + tabRules.refused

    // MARK: The session

    /** What the data client needs to act as this tab; null until the page has said which client version it is. */
    fun sessionSnapshot(): InnerTubeSession? {
        val cookies = currentCookies()
        noteCookies(cookies)
        val version = page.clientVersion ?: return null
        return InnerTubeSession(
            clientVersion = version,
            visitorData = page.visitorData,
            language = page.language ?: "en",
            region = page.region ?: "US",
            userAgent = userAgent,
            cookies = cookies,
            authUser = page.authUser ?: "0",
            onBehalfOfUser = page.onBehalfOfUser,
        )
    }

    /** The active profile's `.youtube.com` cookies, read from its store now. */
    fun currentCookies(): Map<String, String> = PageSession.parseCookies(cookieManager(activeProfileId).getCookie(HOME))

    private fun refreshCookies() {
        noteCookies(currentCookies())
    }

    private fun noteCookies(cookies: Map<String, String>) {
        val signedIn = PageSession.isSignedIn(cookies)
        if (signedIn != page.isSignedIn) {
            page = page.copy(isSignedIn = signedIn)
            save()
        }
        if (signedIn == isSignedIn) return
        isSignedIn = signedIn
        BoomTrace.note("sign-in changed: signedIn=$signedIn")
        onChange?.invoke()
        // The page in the tab still shows the old account state.
        if (hasStarted && webView.url != null) reload()
    }

    /** There is no cookie observer on Android: the cookies are looked at after each page and while signing in. */
    private fun scheduleCookieCheck(delayMillis: Long = 400) {
        cookieCheck?.cancel()
        cookieCheck = scope.launch {
            delay(delayMillis)
            refreshCookies()
        }
    }

    private fun refreshPageSession() {
        val view = webView
        scope.launch {
            val values = call("window.__boom.session()") as? JSONObject ?: return@launch
            if (view !== webView) return@launch
            page = page.merging(values)
            save()
        }
    }

    private fun save() {
        storage.putString(sessionKey(activeProfileId), page.toJson())
    }

    override suspend fun signOut() {
        removeProfile(activeProfileId)
    }

    // MARK: Profiles

    override val profiles: List<SessionProfile>
        get() = profileIds.map { SessionProfile(it, isSignedIn(it), it == activeProfileId) }

    override val profileLimit: Int get() = if (supportsProfiles) MAXIMUM_PROFILES else 1

    /** Whether a profile is signed in, as its saved session last said (only the active one is read live). */
    fun isSignedIn(profile: String): Boolean = if (profile == activeProfileId) isSignedIn else savedPage(profile).isSignedIn

    /**
     * A profile to sign another account in to, without switching to it: an empty one if there is one (the default
     * profile, once signed out, is used again), otherwise a new one. Null when all are taken.
     */
    override fun addProfile(): String? {
        profileIds.firstOrNull { !isSignedIn(it) }?.let { return it }
        if (!supportsProfiles || profileIds.size >= MAXIMUM_PROFILES) return null
        val id = UUID.randomUUID().toString()
        profileIds = profileIds + id
        saveProfiles()
        BoomTrace.note("profile ${profileIds.size} of $MAXIMUM_PROFILES added")
        onChange?.invoke()
        return id
    }

    /**
     * Takes the tab off the active profile and puts a new WebView, signed in as the other account, in its place.
     * Whatever plays keeps playing: the capture broker hears that the page is new and asks it again.
     */
    override fun switchProfile(id: String) {
        if (id !in profileIds || id == activeProfileId) return
        val previous = activeProfileId
        cookieCheck?.cancel()
        takeDown(webView)
        activeProfileId = id
        storage.putString(ACTIVE_PROFILE_KEY, id)
        page = savedPage(id)
        isSignedIn = page.isSignedIn
        webView = makeWebView(id)
        BoomTrace.note("profile ${position(id)} of ${profileIds.size} is active, signed in: $isSignedIn")
        // A profile whose Google session ended while it was active holds nothing worth keeping.
        if (previous != DEFAULT_PROFILE && !isSignedIn(previous)) forget(previous)
        move(TabPhase.Loading, always = true)
        if (hasStarted) loadStartPage()
        refreshCookies()
    }

    /**
     * Signs a profile out. Another profile is deleted; the default one is emptied and stays. When the active profile
     * goes, the tab moves to the first other signed-in one, or else to the default one.
     */
    override suspend fun removeProfile(id: String) {
        if (id !in profileIds) return
        BoomTrace.note("signing out profile ${position(id)} of ${profileIds.size}")
        if (id == activeProfileId) {
            val next = profileIds.firstOrNull { it != id && isSignedIn(it) } ?: DEFAULT_PROFILE
            // The tab leaves the profile before its data goes, so no page of it is left signed in.
            if (next != id) switchProfile(next)
        }
        eraseGoogleData(id)
        if (id == DEFAULT_PROFILE) {
            if (id == activeProfileId) {
                page = page.copy(isSignedIn = false, authUser = null, onBehalfOfUser = null)
                save()
                isSignedIn = false
                onChange?.invoke()
                reload()
            } else {
                storage.putString(sessionKey(id), savedPage(id).copy(isSignedIn = false, authUser = null, onBehalfOfUser = null).toJson())
                onChange?.invoke()
            }
        } else if (id != activeProfileId) {
            forget(id)
            onChange?.invoke()
        }
    }

    /**
     * Called when the sign-in screen closes, whether Google sent the listener back or they gave up. A profile that is
     * signed in now becomes the active one; a new profile left empty is removed.
     */
    override suspend fun didFinishSignIn(profile: String) {
        if (profile !in profileIds) return
        cookieManager(profile).flush()
        if (profile == activeProfileId) {
            refreshCookies()
            return
        }
        var signedIn = PageSession.isSignedIn(PageSession.parseCookies(cookieManager(profile).getCookie(HOME)))
        if (!signedIn) {
            // Google's last answer may still be settling into the store.
            delay(800)
            signedIn = PageSession.isSignedIn(PageSession.parseCookies(cookieManager(profile).getCookie(HOME)))
        }
        if (profile !in profileIds || profile == activeProfileId) return
        storage.putString(sessionKey(profile), savedPage(profile).copy(isSignedIn = signedIn).toJson())
        if (signedIn) {
            switchProfile(profile)
        } else if (profile != DEFAULT_PROFILE) {
            forget(profile)
            onChange?.invoke()
        }
    }

    /**
     * Prepares a visible WebView (the sign-in screen) to work on a profile's cookies and storage. Must be called
     * before the view loads anything.
     */
    fun useProfile(view: WebView, profile: String) {
        if (supportsProfiles) WebViewCompat.setProfile(view, profileName(profile))
        CookieManager.getInstance().setAcceptThirdPartyCookies(view, true)
    }

    /** The sign-in screen may still be settling cookies: look again shortly. */
    fun signInPageChanged() {
        scheduleCookieCheck()
    }

    /** Drops a profile that is neither active nor the default one, and deletes its data. */
    private fun forget(id: String) {
        if (id == activeProfileId || id == DEFAULT_PROFILE) return
        profileIds = profileIds - id
        saveProfiles()
        storage.remove(sessionKey(id))
        deleteProfileData(id)
    }

    private fun deleteProfileData(id: String) {
        if (!supportsProfiles) return
        scope.launch {
            // A WebView only just taken down may still hold the profile: try again a little later; what stays is
            // deleted at the next launch.
            repeat(3) { attempt ->
                val deleted = try {
                    ProfileStore.getInstance().deleteProfile(profileName(id))
                } catch (failure: IllegalStateException) {
                    false
                } catch (failure: IllegalArgumentException) {
                    // There was no such profile: nothing to delete.
                    true
                }
                if (deleted) return@launch
                BoomTrace.note("a profile's data could not be deleted yet (try ${attempt + 1})")
                delay(2000)
            }
        }
    }

    /** Deletes profiles no account owns any more: ones whose deletion failed earlier. */
    private fun deleteForgottenProfiles() {
        if (!supportsProfiles) return
        val owned = profileIds.map(::profileName).toSet()
        for (name in ProfileStore.getInstance().allProfileNames) {
            if (!name.startsWith(PROFILE_PREFIX) || name in owned) continue
            try {
                ProfileStore.getInstance().deleteProfile(name)
            } catch (failure: RuntimeException) {
                // In use or already gone: the next launch tries again.
            }
        }
    }

    /** The profile's place in the list, counted from 1: the trace says which profile, never whose. */
    private fun position(id: String): Int = profileIds.indexOf(id).let { if (it < 0) profileIds.size else it } + 1

    private fun saveProfiles() {
        storage.putString(PROFILES_KEY, JSONArray(profileIds).toString())
        storage.putString(ACTIVE_PROFILE_KEY, activeProfileId)
    }

    private fun savedProfileIds(): List<String> {
        val text = storage.getString(PROFILES_KEY) ?: return emptyList()
        return try {
            val array = JSONArray(text)
            (0 until array.length()).map { array.optString(it) }
        } catch (failure: org.json.JSONException) {
            emptyList()
        }
    }

    private fun savedPage(id: String): PageSession = PageSession.fromJson(storage.getString(sessionKey(id)))

    private fun profileName(id: String): String = if (id == DEFAULT_PROFILE) Profile.DEFAULT_PROFILE_NAME else PROFILE_PREFIX + id

    private fun profile(id: String): Profile? =
        if (supportsProfiles) ProfileStore.getInstance().getOrCreateProfile(profileName(id)) else null

    private fun cookieManager(id: String): CookieManager = profile(id)?.cookieManager ?: CookieManager.getInstance()

    private fun webStorage(id: String): WebStorage = profile(id)?.webStorage ?: WebStorage.getInstance()

    /** Removes the Google and YouTube sign-in and storage from a profile (a profile only ever holds those sites). */
    private suspend fun eraseGoogleData(id: String) {
        val cookies = cookieManager(id)
        suspendCancellableCoroutine { continuation ->
            cookies.removeAllCookies { if (continuation.isActive) continuation.resume(Unit) }
        }
        cookies.flush()
        webStorage(id).deleteAllData()
    }

    // MARK: The WebView

    /** The tab's WebView on a profile. Every WebView the tab ever has is made here, so a switch gives the same tab. */
    @SuppressLint("SetJavaScriptEnabled", "JavascriptInterface")
    private fun makeWebView(profile: String): WebView {
        val view = WebView(context)
        if (supportsProfiles) WebViewCompat.setProfile(view, profileName(profile))
        view.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            mediaPlaybackRequiresUserGesture = false
            userAgentString = userAgent
            // Nobody sees the tab: covers and pictures would only cost memory and data. (The iPhone tab loads them.)
            blockNetworkImage = true
        }
        if (WebViewFeature.isFeatureSupported(WebViewFeature.REQUESTED_WITH_HEADER_ALLOW_LIST)) {
            WebSettingsCompat.setRequestedWithHeaderOriginAllowList(view.settings, emptySet())
        }
        describeAsDesktopChrome(view.settings)
        CookieManager.getInstance().setAcceptThirdPartyCookies(view, true)
        // The renderer is kept at the app's own importance even unseen: the page fetches while the screen is off.
        view.setRendererPriorityPolicy(WebView.RENDERER_PRIORITY_IMPORTANT, false)
        // Never in a window, but given a size, as a page laid out at nothing by nothing may not make a player. The size
        // is in the page's own units, so the page is laid out the same on every screen density.
        val density = context.resources.displayMetrics.density
        val width = (TAB_WIDTH_DP * density).toInt()
        val height = (TAB_HEIGHT_DP * density).toInt()
        view.measure(
            View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(height, View.MeasureSpec.EXACTLY),
        )
        view.layout(0, 0, width, height)
        view.webViewClient = Client()
        view.webChromeClient = WebChromeClient()

        if (WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)) {
            // Messages are taken only from the main frame of the music site.
            WebViewCompat.addWebMessageListener(view, BRIDGE_NAME, setOf(ORIGIN)) {
                    source: WebView, message: WebMessageCompat, _: Uri, isMainFrame: Boolean, _: JavaScriptReplyProxy ->
                val text = message.data
                if (isMainFrame && text != null) receive(source, text)
            }
        } else {
            view.addJavascriptInterface(LegacyBridge(view), BRIDGE_NAME)
        }
        tapHandler = null
        addTap(view)
        view.onResume()
        view.resumeTimers()
        return view
    }

    /** Puts the page script into every page the WebView loads from now on, in place of the one put there before. */
    private fun addTap(view: WebView) {
        if (!WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) {
            BoomTrace.note("this WebView cannot run a script at document start: capture will not work")
            return
        }
        tapHandler?.remove()
        // In the same script, so it is set before any of the page's own runs.
        val script = "$tap\nif (window.__boom) { window.__boom.setShelves($showsShelves); }\n"
        tapHandler = WebViewCompat.addDocumentStartJavaScript(view, script, setOf(ORIGIN))
    }

    /**
     * The tab says "desktop Chrome on Linux" in its user agent; the browser's other description of itself (the
     * client hints a site can ask for) would still say "Android WebView, mobile". The two are made to agree, as a
     * browser that contradicts itself is the first thing a site's checks notice.
     */
    private fun describeAsDesktopChrome(settings: WebSettings) {
        if (!WebViewFeature.isFeatureSupported(WebViewFeature.USER_AGENT_METADATA)) return
        val own = WebSettingsCompat.getUserAgentMetadata(settings)
        // The WebView's own list, with its own name replaced by Chrome's: the versions and the filler entry stay real.
        val brands = own.brandVersionList.map { brand ->
            if (brand.brand != "Android WebView") {
                brand
            } else {
                UserAgentMetadata.BrandVersion.Builder()
                    .setBrand("Google Chrome")
                    .setMajorVersion(brand.majorVersion)
                    .setFullVersion(brand.fullVersion)
                    .build()
            }
        }
        val metadata = UserAgentMetadata.Builder()
            .setBrandVersionList(brands)
            .setFullVersion(own.fullVersion)
            .setPlatform("Linux")
            .setPlatformVersion("6.8.0")
            // The processor is the phone's own: the page can see it elsewhere too.
            .setArchitecture("arm")
            .setBitness(if (Process.is64Bit()) 64 else 32)
            .setModel("")
            .setMobile(false)
            .setWow64(false)
            .build()
        WebSettingsCompat.setUserAgentMetadata(settings, metadata)
    }

    /** Takes a WebView out of service for good: nothing of it reaches this object again, and its page stops. */
    private fun takeDown(view: WebView) {
        view.stopLoading()
        if (WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)) {
            WebViewCompat.removeWebMessageListener(view, BRIDGE_NAME)
        } else {
            view.removeJavascriptInterface(BRIDGE_NAME)
        }
        view.webViewClient = WebViewClient()
        view.loadUrl("about:blank")
        view.destroy()
    }

    /** The renderer was killed (memory pressure, or it crashed): a new WebView on the same profile, loaded again. */
    private fun replaceAfterRendererLoss(view: WebView) {
        // A WebView whose renderer is gone can only be destroyed.
        view.webViewClient = WebViewClient()
        view.destroy()
        webView = makeWebView(activeProfileId)
        move(TabPhase.Loading, always = true)
        if (hasStarted) loadStartPage()
    }

    private inner class Client : WebViewClient() {
        // Each callback checks that it is about the current WebView: one taken down says nothing now.

        override fun onPageStarted(view: WebView, url: String?, favicon: Bitmap?) {
            if (view === webView) mainFrameFailed = false
        }

        override fun onPageFinished(view: WebView, url: String?) {
            if (view !== webView || url == null || url.startsWith("about:")) return
            if (mainFrameFailed) return
            pageArrived(hasPlayer = false)
            refreshPageSession()
            scheduleCookieCheck()
        }

        override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
            if (view !== webView || !request.isForMainFrame) return
            mainFrameFailed = true
            BoomTrace.note("tab failed to load: error ${error.errorCode}")
            move(TabPhase.Failed("Couldn't reach YouTube Music. Check your connection."))
        }

        override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
            // One taken down earlier is destroyed already.
            if (view !== webView) return true
            BoomTrace.note("tab renderer gone (crashed=${detail.didCrash()}): making the tab again")
            replaceAfterRendererLoss(view)
            return true
        }

        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
            // The tab stays on YouTube Music and Google's own pages; anything else (an app link, a store page) is refused.
            if (!request.isForMainFrame) return false
            val scheme = request.url.scheme?.lowercase() ?: return false
            return !(scheme == "https" || scheme == "about" || scheme == "blob")
        }

        override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
            val url = request.url.toString()
            if (adRules.refuses(url)) return adRules.refusal()
            if (appliesTabRules && tabRules.refuses(url, isStyleSheet(request))) return tabRules.refusal()
            return null
        }

        private fun isStyleSheet(request: WebResourceRequest): Boolean =
            request.url.path?.endsWith(".css") == true ||
                request.requestHeaders.any { (name, value) -> name.equals("Accept", ignoreCase = true) && value.startsWith("text/css") }
    }

    /** For a WebView without message listeners: the same name, called the same way (`BoomNative.postMessage`). */
    private inner class LegacyBridge(private val view: WebView) {
        @JavascriptInterface
        fun postMessage(message: String) {
            receive(view, message)
        }
    }

    companion object {
        const val HOME = "https://music.youtube.com/"
        const val ORIGIN = "https://music.youtube.com"

        /**
         * The page a load starts on. The site's home page has no player for a signed-in account, and a song would
         * wait for a second page: such an account starts on the page of the song played last, the one `StreamBroker`
         * opens for a player anyway (nothing plays there by itself: the script refuses that while no song is asked for).
         */
        internal fun startPage(isSignedIn: Boolean, lastSong: String?): String {
            val id = safeFileName(lastSong ?: "")
            return if (isSignedIn && id.isNotEmpty()) "${HOME}watch?v=$id" else HOME
        }

        /** How many Google accounts the app keeps at once, each in its own profile. */
        const val MAXIMUM_PROFILES = 3

        /** The profile on the WebView's default profile, where the one sign-in of a WebView without profiles lives. */
        const val DEFAULT_PROFILE = "default"

        private const val PROFILE_PREFIX = "boom-"
        private const val BRIDGE_NAME = "BoomNative"
        private const val PROFILES_KEY = "web.profiles"
        private const val ACTIVE_PROFILE_KEY = "web.activeProfile"
        private const val SESSION_KEY = "web.session"
        // The size the tab's page is laid out at, in the page's units (as tested: 480 x 320 pixels at 2.625).
        private const val TAB_WIDTH_DP = 183
        private const val TAB_HEIGHT_DP = 122

        /** The time between two frames given to the unseen page while it has work to do, and while it has none. */
        private const val FRAME_MILLIS = 33L
        private const val IDLE_FRAME_MILLIS = 500L

        /** How long after its last work the page keeps the full frame rate. */
        private const val SETTLE_MILLIS = 45_000L

        /** The pauses before a failed tab is loaded again; the last one repeats. */
        private val RETRY_WAITS_MILLIS = longArrayOf(2_000, 5_000, 15_000, 30_000, 60_000)

        /** A page's identity for [isFromPageBeingLeft]: its path and the song it is about. */
        private fun pageKey(url: String): String {
            val uri = Uri.parse(url)
            return (uri.path ?: "").trimEnd('/') + "?v=" + (uri.getQueryParameter("v") ?: "")
        }

        private fun sessionKey(id: String): String = if (id == DEFAULT_PROFILE) SESSION_KEY else "$SESSION_KEY.$id"

        private fun isValidId(id: String): Boolean =
            try {
                UUID.fromString(id)
                true
            } catch (failure: IllegalArgumentException) {
                false
            }

        /** The WebView's own Chrome version, from its default user agent ("134"). */
        fun chromeMajorVersion(context: Context): String {
            val default = try {
                WebSettings.getDefaultUserAgent(context)
            } catch (failure: RuntimeException) {
                ""
            }
            return Regex("Chrome/(\\d+)").find(default)?.groupValues?.get(1) ?: "134"
        }

        /** Desktop Chrome on Linux, with the version of the Chromium inside this WebView. */
        fun desktopUserAgent(context: Context): String =
            "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) " +
                "Chrome/${chromeMajorVersion(context)}.0.0.0 Safari/537.36"

        /**
         * Mobile Chrome as it introduces itself (the reduced form), without the WebView marker ("; wv"): Google refuses
         * to sign in inside browsers it recognises as embedded.
         */
        fun mobileUserAgent(context: Context): String =
            "Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) " +
                "Chrome/${chromeMajorVersion(context)}.0.0.0 Mobile Safari/537.36"
    }
}
