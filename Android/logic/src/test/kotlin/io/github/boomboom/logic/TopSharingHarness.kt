package io.github.boomboom.logic

import io.github.boomboom.models.Account
import io.github.boomboom.models.ArtistRef
import io.github.boomboom.models.BrowsePage
import io.github.boomboom.models.LibrarySection
import io.github.boomboom.models.MusicAPIError
import io.github.boomboom.models.MusicItem
import io.github.boomboom.models.PlaylistItem
import io.github.boomboom.models.PlaylistPage
import io.github.boomboom.models.PlaylistPrivacy
import io.github.boomboom.models.Shelf
import io.github.boomboom.models.Song
import io.github.boomboom.models.SongsContinuation
import io.github.boomboom.models.WatchEndpoint
import io.github.boomboom.models.WatchQueue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.builtins.SetSerializer
import kotlinx.serialization.builtins.serializer
import java.io.File
import java.nio.file.Files

fun sharedSong(name: String, title: String = "Song $name"): Song =
    Song(videoId = vid(name), title = title, artists = listOf(ArtistRef(name = "Someone")))

/** Made-up YouTube Music accounts, shared by the devices of a test. The Kotlin twin of TopSharingHarness.swift. */
class MadeUpService {
    data class Playlist(
        val title: String,
        val description: String,
        val privacy: PlaylistPrivacy = PlaylistPrivacy.PRIVATE,
        val tracks: List<Song> = emptyList(),
        val isListed: Boolean = true,
        val isEditable: Boolean = true,
    )

    /** Google account to playlist id to playlist. */
    val accounts = mutableMapOf<String, MutableMap<String, Playlist>>()
    var refusedSongs = setOf<String>()

    /** A song's id to the one the playlist lists it under, as the service does with an official video. */
    var otherIds = mapOf<String, String>()

    /** Songs `watchQueue` cannot say anything about. */
    var unknownSongs = setOf<String>()

    /** What the service makes of a description that is written to it. */
    var keepsText: (String) -> String = { it }
    var listsNewPlaylists = true

    /** Accounts whose name cannot be fetched now, and accounts without a handle. */
    var unknownAccounts = setOf<String>()
    var accountsWithoutHandle = setOf<String>()

    /** Every account's history of plays before the app. */
    var history = listOf<Song>()

    /** Playlists that are listed but cannot be opened. */
    var refusedPlaylists = setOf<String>()

    /** Every write that reached the service, "account create id" and so on. */
    val writes = mutableListOf<String>()
    var requests = 0

    /** The request with this number (counted from [requests] = 0) fails, before it does anything. */
    var failing: Pair<Int, Exception>? = null

    /** Runs while the request with this number is on its way: it was sent as the account before, and answered after. */
    var onRequest: (suspend (Int) -> Unit)? = null

    /** Runs once before the next write of this kind is carried out. */
    var beforeWrite: Pair<String, suspend () -> Unit>? = null
    private var nextTrack = 0
    private var nextPlaylist = 0

    fun playlists(account: String = "google-1"): Map<String, Playlist> = accounts[account].orEmpty()

    /** The one playlist of ours, by its marker. */
    fun ours(account: String = "google-1"): Pair<String, Playlist>? =
        playlists(account).filterValues { SharedTopText.isOurs(it.description) }.minByOrNull { it.key }?.toPair()

    fun change(id: String, account: String = "google-1", work: Playlist.() -> Playlist) {
        accounts.getValue(account).let { it[id] = it.getValue(id).work() }
    }

    fun count() {
        val number = requests++
        failing?.let { (failed, error) -> if (failed == number) throw error }
    }

    suspend fun willWrite(kind: String) {
        val (expected, work) = beforeWrite ?: return
        if (expected != kind) return
        beforeWrite = null
        work()
    }

    fun track(id: String): Song = sharedSong(id.trim('-')).copy(videoId = id, setVideoId = "set${++nextTrack}")

    fun newId(): String = "PLnew${++nextPlaylist}"

    companion object {
        const val PAGE_SIZE = 40
    }
}

/** The service as one device sees it: with the account that is active there. */
class DeviceAPI(private val service: MadeUpService, private val backend: ProfilesBackend) : StubMusicAPI() {
    private suspend fun signedIn(): String {
        service.count()
        val account = backend.activeAccount ?: throw MusicAPIError.SignedOut
        service.onRequest?.invoke(service.requests - 1)
        return account
    }

    private fun change(account: String, id: String, kind: String, work: MadeUpService.Playlist.() -> MadeUpService.Playlist) {
        if (service.playlists(account)[id]?.isEditable != true) throw MusicAPIError.Network("browse/edit_playlist: HTTP 404")
        service.change(id, account, work)
        service.writes += "$account $kind $id"
    }

    /** Two pages: the second one holds all but the first playlist. */
    override suspend fun library(section: LibrarySection): BrowsePage = page(listed(signedIn()).take(1), "library#2")

    override suspend fun browseContinuation(token: String): BrowsePage = page(listed(signedIn()).drop(1), null)

    private fun listed(account: String): List<PlaylistItem> =
        service.playlists(account).filterValues { it.isListed }.toSortedMap().map { PlaylistItem(id = it.key, title = it.value.title) }

    private fun page(items: List<PlaylistItem>, continuation: String?) = BrowsePage(
        shelves = listOf(Shelf(id = "p", title = "Playlists", layout = Shelf.Layout.LIST, items = items.map(MusicItem::OfPlaylist))),
        continuation = continuation,
    )

    override suspend fun playlist(id: String): PlaylistPage {
        val account = signedIn()
        if (id in service.refusedPlaylists) throw MusicAPIError.Network("browse: HTTP 404")
        val playlist = service.playlists(account)[id] ?: throw MusicAPIError.Unreadable("no header")
        return PlaylistPage(
            playlist = PlaylistItem(id = id, title = playlist.title), description = playlist.description,
            tracks = playlist.tracks.take(MadeUpService.PAGE_SIZE),
            continuation = "$id#${MadeUpService.PAGE_SIZE}".takeIf { playlist.tracks.size > MadeUpService.PAGE_SIZE },
            isEditable = playlist.isEditable,
        )
    }

    override suspend fun playlistContinuation(token: String): SongsContinuation {
        val account = signedIn()
        val (id, from) = token.split("#")
        val tracks = service.playlists(account)[id]?.tracks.orEmpty()
        val to = from.toInt() + MadeUpService.PAGE_SIZE
        return SongsContinuation(tracks.drop(from.toInt()).take(MadeUpService.PAGE_SIZE), "$id#$to".takeIf { tracks.size > to })
    }

    override suspend fun createPlaylist(
        title: String, description: String, privacy: PlaylistPrivacy, videoIds: List<String>,
    ): String {
        val account = signedIn()
        service.willWrite("create")
        val id = service.newId()
        service.accounts.getOrPut(account) { mutableMapOf() }[id] = MadeUpService.Playlist(
            title, service.keepsText(description), privacy, videoIds.map(service::track), isListed = service.listsNewPlaylists,
        )
        service.writes += "$account create $id"
        return id
    }

    override suspend fun editPlaylist(id: String, title: String?, description: String?, privacy: PlaylistPrivacy?) {
        val account = signedIn()
        service.willWrite("text")
        change(account, id, "text") {
            copy(
                description = description?.let(service.keepsText) ?: this.description,
                title = title ?: this.title, privacy = privacy ?: this.privacy,
            )
        }
    }

    override suspend fun addToPlaylist(id: String, videoIds: List<String>) {
        val account = signedIn()
        service.willWrite("add")
        val refused = MusicAPIError.Unreadable("edit playlist: STATUS_FAILED")
        if (videoIds.any { it in service.refusedSongs }) throw refused
        // A song that is there already, under either of its ids, or twice in the batch: nothing of it is added.
        val there = service.playlists(account)[id]?.tracks.orEmpty().map { it.videoId }.toMutableSet()
        val listed = videoIds.map { service.otherIds[it] ?: it }
        for ((sent, other) in videoIds.zip(listed)) {
            if (sent in there || other in there) throw refused
            there += setOf(sent, other)
        }
        change(account, id, "add") { copy(tracks = tracks + listed.map(service::track)) }
    }

    override suspend fun removeFromPlaylist(id: String, songs: List<Song>) {
        val account = signedIn()
        service.willWrite("remove")
        change(account, id, "remove") { copy(tracks = tracks.filter { track -> songs.none { it.setVideoId == track.setVideoId } }) }
    }

    override suspend fun watchQueue(endpoint: WatchEndpoint): WatchQueue {
        service.count()
        val id = endpoint.videoId?.takeIf { it !in service.unknownSongs } ?: throw MusicAPIError.Unreadable("no queue")
        return WatchQueue(songs = listOf(service.track(id)))
    }

    override suspend fun deletePlaylist(id: String): Unit = throw MusicAPIError.Unreadable("nothing may delete a playlist")

    /** Not counted among the requests: the session asks for it on its own. */
    override suspend fun account(): Account? {
        val account = backend.activeAccount ?: return null
        if (account in service.unknownAccounts) throw MusicAPIError.Network("down")
        return Account(name = account, handle = "@$account".takeIf { account !in service.accountsWithoutHandle })
    }

    override suspend fun history() = BrowsePage(
        shelves = listOf(Shelf(id = "h", title = "Today", layout = Shelf.Layout.LIST, items = service.history.map(MusicItem::OfSong))),
    )
}

/** Browser profiles, each signed in to a Google account or to none. */
class ProfilesBackend(account: String?) : SessionBackend {
    override val state: BackendState = BackendState.Ready
    override var onChange: (() -> Unit)? = null
    override val profileLimit = 3

    /** Profile to Google account, in this order. */
    private val accounts = linkedMapOf<String, String>().apply { if (account != null) put("default", account) }
    private var active = "default"

    val activeAccount: String? get() = accounts[active]
    override val isSignedIn: Boolean get() = activeAccount != null
    override val profiles: List<SessionProfile>
        get() = (accounts.keys + active).map { SessionProfile(it, isSignedIn = it in accounts, isActive = it == active) }

    fun signIn(account: String, profile: String) {
        accounts.remove(profile)
        accounts[profile] = account
        active = profile
        onChange?.invoke()
    }

    override fun switchProfile(id: String) {
        active = id
        onChange?.invoke()
    }

    override fun addProfile(): String? = null

    override suspend fun removeProfile(id: String) {
        accounts.remove(id)
        if (id == active) active = accounts.keys.firstOrNull() ?: "default"
        onChange?.invoke()
    }

    override suspend fun didFinishSignIn(profile: String) {}
    override suspend fun signOut() = removeProfile(active)
    override fun reload() {}
}

/** The time all devices of a test share, in milliseconds. */
class TestClock : Clock {
    var now = 1_800_000_000_000
    override fun nowMillis(): Long = now
    fun pass(seconds: Long) {
        now += seconds * 1000
    }
}

/** One phone or computer: its counts, its downloads (songs "arrive" at once), its sign-in and its sharing. */
@OptIn(ExperimentalCoroutinesApi::class)
class Device(
    test: TestScope,
    private val service: MadeUpService,
    private val clock: TestClock,
    account: String? = "google-1",
    copyOf: Device? = null,
) {
    /** What a change starts runs at once, as on the app's main thread. */
    private val scope = CoroutineScope(test.backgroundScope.coroutineContext + UnconfinedTestDispatcher(test.testScheduler))
    val backend = ProfilesBackend(account)
    private val api = DeviceAPI(service, backend)
    private val storage = InMemoryKeyValueStore().apply { putBoolean("listening.keepsTopDownloaded", true) }
    val session = SessionStore(api, backend, storage, scope)
    val downloads = DownloadStore(backend = null, storage = storage, scope = scope, time = clock)
    val file: File = Files.createTempDirectory("boom-shared").toFile().also { it.deleteOnExit() }.resolve("Listening.json")
    lateinit var store: ListeningStore
        private set
    lateinit var sharing: TopSharing
        private set
    private var following: Job? = null

    init {
        copyOf?.file?.copyTo(file)
        restart()
    }

    /** The app is closed and opened again. */
    fun restart() {
        following?.cancel()
        store = ListeningStore(downloads, storage, file, clock)
        sharing = TopSharing(api, session, store, scope, clock)
        val store = store
        following = scope.launch { session.state.map { it.accounts }.distinctUntilChanged().collect(store::follow) }
    }

    /** Opened again with these counts, as version 1.1 wrote them; [shared] as the Apple app of 6f96be7 had it beside them. */
    fun restart(listens: List<Listen>, keptOut: Set<String> = emptySet(), shared: String? = null) {
        val counted = BoomJson.encodeToString(ListSerializer(Listen.serializer()), listens)
        val out = BoomJson.encodeToString(SetSerializer(String.serializer()), keptOut)
        file.writeText("""{"listens":$counted,"keptOut":$out${shared?.let { ""","shared":$it""" }.orEmpty()}}""")
        restart()
    }

    fun play(name: String, times: Int = 1, title: String = "Song $name") = repeat(times) {
        clock.pass(1)
        store.record(sharedSong(name, title))
    }

    suspend fun look(times: Int = 1) = repeat(times) {
        clock.pass(1)
        sharing.look()
    }

    /** Signs in, and waits until the account's handle is known. */
    suspend fun signIn(account: String, profile: String = "default") {
        backend.signIn(account, profile)
        session.refreshAccount()
    }

    suspend fun use(profile: String) {
        backend.switchProfile(profile)
        session.refreshAccount()
    }

    val shared: SharedTop get() = store.state.value.shared
    val status: TopSharing.Status get() = TopSharing.status(store.state.value, session.state.value)

    /** "b 7" and so on, in the list's order. */
    val list: List<String> get() = store.top.map { "${it.id.trim('-')} ${it.plays}" }
    val kept: List<String> get() = downloads.songsOf(store.collectionId).map { it.id.trim('-') }
    val onPhone: Set<String> get() = downloads.items.map { it.id }.toSet()
    val state: State get() = State(list, kept, onPhone, store.listens, store.keptOut)

    data class State(
        val list: List<String>, val kept: List<String>, val items: Set<String>, val listens: List<Listen>, val keptOut: Set<String>,
    )
}
