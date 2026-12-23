package io.github.boomboom.logic

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import java.io.File
import java.net.URI
import java.net.URISyntaxException

/** A version of the app that can be downloaded, as the releases list describes it. */
data class UpdateRelease(
    val version: String,
    val build: Long,
    val url: String,
    /** 64 lower-case hex digits. */
    val sha256: String,
    val size: Long,
    val notes: List<String>,
)

/** What the last look for a newer version found. */
sealed interface UpdateLook {
    data object Idle : UpdateLook

    /** [known]: the newer version an earlier look had found; it stays on offer meanwhile. */
    data class Checking(val byHand: Boolean, val known: UpdateRelease?) : UpdateLook
    data class Available(val release: UpdateRelease) : UpdateLook

    /** These two are only ever the answer to a look by hand: the app's own looks are silent about both. */
    data object UpToDate : UpdateLook
    data object Failed : UpdateLook
}

/** How far the file of the version on offer has come. */
sealed interface UpdateDownload {
    data object None : UpdateDownload
    data class Downloading(val fraction: Float) : UpdateDownload

    /** Whole, checked against the promised size and SHA-256, and ready for the system's installer. */
    data class Ready(val file: File) : UpdateDownload
    data class Failed(val reason: Reason) : UpdateDownload

    enum class Reason {
        /** No connection, or it broke off. */
        CONNECTION,

        /** Not the promised file, or an address the app does not download from. Nothing of it is kept. */
        REFUSED,

        /** The phone could not keep the file. */
        STORAGE,
    }
}

/** Where the releases list is, and which addresses may be opened. The debug build's test hook has its own. */
open class UpdateAddresses {
    open val feed: String get() = "https://getboomboom.vercel.app/releases.json"

    /** An address the releases list may name. */
    open fun allows(uri: URI): Boolean = isPlainHttps(uri) && uri.host.lowercase() in HOSTS

    /** An address a download may be sent on to: GitHub keeps the files themselves on hosts of their own. */
    open fun allowsRedirect(uri: URI): Boolean =
        allows(uri) || (isPlainHttps(uri) && uri.host.lowercase().endsWith(".githubusercontent.com"))

    /** The authority is the host and nothing else: no user name, no port. */
    private fun isPlainHttps(uri: URI): Boolean =
        uri.scheme.equals("https", ignoreCase = true) && uri.host != null && uri.rawAuthority == uri.host

    private companion object {
        val HOSTS = setOf("github.com", "getboomboom.vercel.app")
    }
}

/** Reads the releases list. */
object UpdateFeed {
    const val MAX_BYTES = 64 * 1024

    /** The Android version the list names, or null when anything about the answer is not as agreed. */
    fun read(answer: ByteArray, addresses: UpdateAddresses = UpdateAddresses()): UpdateRelease? {
        if (answer.size > MAX_BYTES) return null
        val root = try {
            Json.parseToJsonElement(answer.decodeToString())
        } catch (malformed: SerializationException) {
            return null
        } catch (nestedTooDeep: StackOverflowError) {
            return null
        }
        val entry = (root as? JsonObject)?.get("android") as? JsonObject ?: return null
        val notes = (entry["notes"] as? JsonArray ?: return null).map { it.text() ?: return null }
        val url = entry["url"].text() ?: return null
        val page = entry["page"].text() ?: return null
        if (!isAllowed(url, addresses) || !isAllowed(page, addresses)) return null
        if (entry["date"].text() == null) return null
        return UpdateRelease(
            version = entry["version"].text()?.takeIf { it.isNotBlank() } ?: return null,
            build = entry["build"].wholeNumber() ?: return null,
            url = url,
            sha256 = entry["sha256"].text()?.lowercase()?.takeIf { SHA256.matches(it) } ?: return null,
            size = entry["size"].wholeNumber() ?: return null,
            notes = notes,
        )
    }

    private val SHA256 = Regex("[0-9a-f]{64}")
    private val WHOLE_NUMBER = Regex("[1-9][0-9]*")

    private fun Any?.text(): String? = (this as? JsonPrimitive)?.takeIf { it.isString }?.content

    private fun Any?.wholeNumber(): Long? =
        (this as? JsonPrimitive)?.takeIf { !it.isString && WHOLE_NUMBER.matches(it.content) }?.content?.toLongOrNull()

    private fun isAllowed(address: String, addresses: UpdateAddresses): Boolean = try {
        addresses.allows(URI(address))
    } catch (malformed: URISyntaxException) {
        false
    }
}

/** The network and the files behind [UpdateStore]. */
interface UpdateSource {
    /** The releases list as it came with a status of 200. Throws when there is none. */
    suspend fun feed(): ByteArray

    /** The file of [release] if an earlier download left it whole on the phone. */
    suspend fun kept(release: UpdateRelease): File?

    /** Fetches the file: [UpdateDownload.Downloading] as it goes, then Ready or Failed. Ending the collection stops it. */
    fun download(release: UpdateRelease): Flow<UpdateDownload>
}

/**
 * Whether there is a newer BoomBoom, and its download. Looks by itself (silently when there is nothing to offer) and
 * when the listener presses "Check for updates". It never installs anything: it ends with a checked file.
 */
class UpdateStore(
    private val ownBuild: Long,
    private val source: UpdateSource,
    private val storage: KeyValueStore,
    private val scope: CoroutineScope,
    private val addresses: UpdateAddresses = UpdateAddresses(),
    private val time: Clock = Clock.System,
) {
    data class State(
        val look: UpdateLook = UpdateLook.Idle,
        val download: UpdateDownload = UpdateDownload.None,
        /** Whether the question about [release] is to be on the screen. */
        val isAsking: Boolean = false,
    ) {
        /** The newer version on offer. */
        val release: UpdateRelease?
            get() = when (look) {
                is UpdateLook.Available -> look.release
                is UpdateLook.Checking -> look.known
                else -> null
            }
    }

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()

    private var timer: Job? = null
    private var fetching: Job? = null
    private var lastLookAt: Long? = null

    /** The one place the state changes. */
    private fun move(next: State) {
        _state.value = next
    }

    /** Looks after [firstAfter] milliseconds and then every six hours for as long as the app runs. */
    fun start(firstAfter: Long = FIRST_LOOK_MS) {
        timer?.cancel()
        timer = scope.launch {
            delay(firstAfter)
            look(byHand = false)
            while (true) {
                val next = (lastLookAt ?: 0) + EVERY_MS - time.nowMillis()
                delay(next.coerceIn(60_000, EVERY_MS))
                lookIfDue()
            }
        }
    }

    /** For when the app comes to the front: the timer stands still while the phone sleeps. */
    fun lookIfDue() {
        val last = lastLookAt ?: return
        if (time.nowMillis() - last !in 0 until EVERY_MS) look(byHand = false)
    }

    /** "Check for updates". */
    fun check() = look(byHand = true)

    private fun look(byHand: Boolean) {
        val before = _state.value
        if (before.look is UpdateLook.Checking) {
            // The answer on its way is then the listener's.
            if (byHand) move(before.copy(look = before.look.copy(byHand = true)))
            return
        }
        lastLookAt = time.nowMillis()
        move(before.copy(look = UpdateLook.Checking(byHand, before.release)))
        scope.launch {
            val found = try {
                UpdateFeed.read(source.feed(), addresses)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: Exception) {
                null
            }
            val newer = found?.takeIf { it.build > ownBuild }
            val kept = newer?.takeIf { it != _state.value.release }?.let { source.kept(it) }
            answered(found, newer, kept, before.look)
        }
    }

    private fun answered(found: UpdateRelease?, newer: UpdateRelease?, kept: File?, before: UpdateLook) {
        val now = _state.value
        val byHand = (now.look as? UpdateLook.Checking)?.byHand == true
        val known = now.release
        when {
            // Nothing was learned: a version already on offer stays on offer.
            found == null -> move(
                now.copy(
                    look = when {
                        known != null -> UpdateLook.Available(known)
                        byHand -> UpdateLook.Failed
                        else -> before
                    },
                ),
            )
            newer == null -> {
                fetching?.cancel()
                move(State(if (byHand) UpdateLook.UpToDate else UpdateLook.Idle))
            }
            else -> {
                val isSame = newer == known
                if (!isSame) fetching?.cancel()
                move(
                    State(
                        look = UpdateLook.Available(newer),
                        download = when {
                            isSame -> now.download
                            kept != null -> UpdateDownload.Ready(kept)
                            else -> UpdateDownload.None
                        },
                        isAsking = byHand || (isSame && now.isAsking) || !isPutOff(newer),
                    ),
                )
            }
        }
    }

    /** Puts the question about the version on offer on the screen (from Settings). */
    fun ask() {
        if (_state.value.release != null) move(_state.value.copy(isAsking = true))
    }

    /** "Later": quiet about this version for a day. While its download runs, the question only makes way for it. */
    fun later() {
        val now = _state.value
        val release = now.release ?: return
        if (now.download !is UpdateDownload.Downloading) {
            storage.putLong(LATER_BUILD_KEY, release.build)
            storage.putLong(LATER_AT_KEY, time.nowMillis())
        }
        move(now.copy(isAsking = false))
    }

    private fun isPutOff(release: UpdateRelease): Boolean {
        val at = storage.getLong(LATER_AT_KEY) ?: return false
        return storage.getLong(LATER_BUILD_KEY) == release.build && time.nowMillis() - at in 0 until LATER_MS
    }

    /** "Download", and "Try again" after a failure. */
    fun download() {
        val now = _state.value
        val release = now.release ?: return
        if (now.download is UpdateDownload.Downloading || now.download is UpdateDownload.Ready) return
        move(now.copy(download = UpdateDownload.Downloading(0f)))
        fetching = scope.launch {
            source.download(release).collect { step ->
                val current = _state.value
                move(current.copy(download = step, isAsking = current.isAsking || step is UpdateDownload.Ready))
            }
        }
    }

    fun cancelDownload() {
        if (_state.value.download !is UpdateDownload.Downloading) return
        fetching?.cancel()
        move(_state.value.copy(download = UpdateDownload.None))
    }

    /** The file for the installer; null when the phone has cleared it away since, and then it is to be downloaded again. */
    fun fileToInstall(): File? {
        val ready = _state.value.download as? UpdateDownload.Ready ?: return null
        if (ready.file.exists()) return ready.file
        move(_state.value.copy(download = UpdateDownload.None))
        return null
    }

    companion object {
        const val FIRST_LOOK_MS = 10_000L
        const val EVERY_MS = 6 * 60 * 60 * 1000L
        const val LATER_MS = 24 * 60 * 60 * 1000L
        private const val LATER_BUILD_KEY = "updates.laterBuild"
        private const val LATER_AT_KEY = "updates.laterAt"
    }
}
