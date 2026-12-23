package io.github.boomboom.logic

import io.github.boomboom.models.Song
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.Serializable
import java.io.File
import java.nio.file.Files
import java.nio.file.StandardCopyOption

/** One song the listener has played, and how much. */
@Serializable
data class Listen(
    val song: Song,
    val plays: Int,
    /** Milliseconds since 1970. */
    val lastPlayed: Long,
) {
    val id: String get() = song.videoId
}

/** What a screen shows of the listening. */
data class ListeningState(
    /** Every song counted, most recently played first. (This is also the "recently played" list.) */
    val listens: List<Listen> = emptyList(),
    /** Songs the listener took out of the top list themselves. */
    val keptOut: Set<String> = emptySet(),
    /** Whether the top songs are kept on the phone. Off until the listener turns it on. */
    val keepsTopDownloaded: Boolean = false,
    /**
     * Whether the list is the same on all of the listener's devices. On until the listener turns it off here; then only
     * this phone's plays count.
     */
    val sharesTop: Boolean = true,
    /** What is known of the list in the listener's account. Only [TopSharing] changes it. */
    val shared: SharedTop = SharedTop(),
    /** The kept collection that holds the active account's list. */
    val topCollectionId: String = ListeningStore.TOP_COLLECTION_ID,
) {
    /** The playlists in the account that hold the shared list. The app's own lists leave them out. */
    val sharedPlaylists: Set<String> get() = shared.ours

    /**
     * The most played songs that may be in the list, given what is on the phone (a song the listener downloaded on its
     * own is let back in): most plays first, ties broken by most recently played, at most [ListeningStore.TOP_LIMIT].
     * With other devices' records, the list all of them show.
     */
    fun top(downloads: DownloadsState): List<Listen> {
        val standalone = standalone(downloads)
        val own = ListeningStore.ranked(listens, keptOut, standalone)
        if (!sharesTop || shared.others.isEmpty()) return own
        // Every song this phone keeps out stays out here, also the ones its record has no room for.
        val mine = ownRecord(shared.others, downloads).copy(out = (keptOut - standalone).toList())
        val records = listOf(mine) + shared.others
        val entries = SharedTopMerge.list(records, letIn = standalone)
        val counted = listens.associateBy { it.id }
        val list = entries.mapNotNull { entry ->
            val listen = counted[entry.id]
            val song = listOfNotNull(listen?.song, shared.songs[entry.id]).firstOrNull { it.isAvailable }
            song?.let { Listen(it, entry.plays.coerceAtMost(Int.MAX_VALUE.toLong()).toInt(), listen?.lastPlayed ?: 0) }
        }
        // A short list is filled up with this phone's songs that its record has no room for.
        val excluded = records.flatMapTo(mutableSetOf()) { it.out } - standalone + entries.map { it.id }
        return list + own.filter { it.id !in excluded }.take(ListeningStore.TOP_LIMIT - entries.size)
    }

    /** This phone's record as it is written beside [others], from the live counts, cut to the room it has there. */
    internal fun ownRecord(others: List<TopRecord>, downloads: DownloadsState): TopRecord {
        val whole = wholeRecord(others, downloads)
        return whole.cut(SharedTopText.room(others), SharedTopMerge.list(listOf(whole) + others))
    }

    /** What this phone would write if there were room for everything. */
    internal fun wholeRecord(others: List<TopRecord>, downloads: DownloadsState): TopRecord {
        val standalone = standalone(downloads)
        val songs = ListeningStore.ranked(listens, keptOut, standalone).filter { TopRecord.isVideoID(it.id) }
            .map { TopRecord.Entry(it.id, minOf(it.plays.toLong(), TopRecord.MAX_PLAYS)) }
        // Only a song another device has, or had when it was marked, needs a mark. With more of them than a record holds,
        // the ones marked already stay, and those that would stand highest in the list go in.
        val theirs = others.flatMap { it.songs }
        val marked = shared.named.toSet()
        var out: Collection<String> = (keptOut - standalone) intersect (marked + theirs.map { it.id })
        if (out.size > TopRecord.MAX_OUT) {
            val plays = listens.associateTo(mutableMapOf()) { it.id to it.plays.toLong() }
            for (song in theirs) plays[song.id] = (plays[song.id] ?: 0) + song.plays
            for (id in marked) plays[id] = Long.MAX_VALUE
            out = out.sortedWith(compareByDescending<String> { plays[it] ?: 0 }.thenBy { it }).take(TopRecord.MAX_OUT)
        }
        return TopRecord(shared.device, version = 0, songs, out.sorted())
    }

    private fun standalone(downloads: DownloadsState): Set<String> =
        downloads.items.filter { it.isStandalone }.map { it.id }.toSet()
}

/**
 * What the listener plays, counted on the phone, and their most played songs kept on it by themselves once the listener
 * switches that on.
 *
 * One store owns the listening; [DownloadStore] stays the only owner of what is on the phone. Whenever the top list may
 * have changed, this store makes one kept playlist ("My Top 100") hold exactly that list.
 *
 * Counts, kept-out songs and what is remembered of sharing belong to one account; [follow] changes the part in use. Each
 * account's list is a kept collection of its own.
 *
 * Every song counts the same: unlike the iPhone app, songs that look Bengali are not left out (the owner's decision of
 * 10 December 2026).
 *
 * Observe [state] together with the downloads' state for the top list ([ListeningState.top]).
 *
 * @param file Where the counts are kept between launches, as JSON. Null keeps them in memory only.
 */
class ListeningStore(
    private val downloads: DownloadStore,
    private val storage: KeyValueStore,
    private val file: File? = null,
    private val time: Clock = Clock.System,
) {
    private var book = ListeningBook(ListeningPart(TOP_COLLECTION_ID))

    private val _state = MutableStateFlow(
        ListeningState(
            keepsTopDownloaded = storage.getBoolean(KEEPS_TOP_KEY) ?: false,
            sharesTop = storage.getBoolean(SHARES_TOP_KEY) ?: true,
        ),
    )
    val state: StateFlow<ListeningState> = _state.asStateFlow()

    val listens: List<Listen> get() = _state.value.listens
    val keptOut: Set<String> get() = _state.value.keptOut

    /** Names the active account's part of the listening, and the collection its songs are kept in. */
    internal val collectionId: String get() = book.part.id

    /**
     * The browser profiles that were signed in when the accounts last changed. Empty at launch: only a sign-out that was
     * seen counts as one.
     */
    private var signedIn: Set<String> = emptySet()

    /** The file is still the one an earlier version wrote. */
    private var isOldFile = false

    /** Whether anything that counts for the list changed since [TopSharing] last read the counts. */
    internal var hasNewsForAccount = false

    /** The top list as it stands now. */
    val top: List<Listen> get() = _state.value.top(downloads.state.value)

    /**
     * Whether the top songs are kept on the phone. Off until the listener turns it on, so that a new install downloads
     * nothing by itself (on the iPhone it starts on). Remembered.
     */
    var keepsTopDownloaded: Boolean
        get() = _state.value.keepsTopDownloaded
        set(value) {
            if (value == keepsTopDownloaded) return
            update { copy(keepsTopDownloaded = value) }
            storage.putBoolean(KEEPS_TOP_KEY, value)
            keepTopOnPhone()
            // Switched off for every account.
            if (!value) book.others.forEach { downloads.removeCollection(it.id) }
        }

    /** Whether the list is the same on all of the listener's devices. On until the listener turns it off. Remembered. */
    var sharesTop: Boolean
        get() = _state.value.sharesTop
        set(value) {
            if (value == sharesTop) return
            update { copy(sharesTop = value) }
            storage.putBoolean(SHARES_TOP_KEY, value)
            keepTopOnPhone()
        }

    private fun update(change: ListeningState.() -> ListeningState) {
        _state.value = _state.value.change()
    }

    /** The one place the counts change. */
    private fun use(new: ListeningBook) {
        book = new
        update { copy(listens = new.part.listens, keptOut = new.part.keptOut, shared = new.part.shared, topCollectionId = new.part.id) }
    }

    private fun change(change: ListeningPart.() -> ListeningPart) = use(book.change(collectionId, change))

    init {
        // A file that cannot be read starts an empty store.
        val saved = load()
        use(saved ?: book)
        // No counts while the top list is still kept means they were lost: count the kept songs in falling order, the
        // last with 2 plays, so that a first play of a new song cannot take a kept one off the phone because of the loss.
        // A file that was read has lost nothing: without counts, its kept songs are other devices'.
        if (listens.isEmpty() && saved == null) {
            val now = time.nowMillis()
            val kept = downloads.songsOf(TOP_COLLECTION_ID)
            change {
                copy(listens = kept.mapIndexed { index, item -> Listen(item.song, kept.size - index + 1, now - index * 1000L) })
            }
        }
        // At start an empty list must never remove what is kept (the rebuild above covers lost counts; this covers
        // anything it cannot).
        if (!(keepsTopDownloaded && top.isEmpty())) keepTopOnPhone()
    }

    private fun load(): ListeningBook? {
        val json = try {
            file?.takeIf { it.isFile }?.readText()?.let(::jsonObjectOrNull)
        } catch (failure: java.io.IOException) {
            null
        } ?: return null
        decodeOrNull(SavedListening.serializer(), json)?.let { return it.book() }
        val old = decodeOrNull(SavedListening.Old.serializer(), json) ?: return null
        isOldFile = true
        return ListeningBook(old.part())
    }

    /**
     * Uses the part of the account that is signed in and active, from every change of the accounts on. Without one, the
     * last account's part stays and goes on counting.
     */
    internal fun follow(accounts: List<SessionAccount>) {
        val now = accounts.map { it.id }.toSet()
        val followed = book.follow(accounts, left = signedIn - now)
        signedIn = now
        if (followed.book == book) return
        val isAnother = followed.book.part.id != collectionId || followed.added.isNotEmpty()
        use(followed.book)
        if (!isAnother) return save()
        didChange()
        followed.added.forEach(downloads::removeCollection)
    }

    /** This phone's record as it is written beside [others]. */
    internal fun ownRecord(others: List<TopRecord>): TopRecord = _state.value.ownRecord(others, downloads.state.value)

    /** Whether this phone has anything to write, even when there is no room for it now. */
    internal fun hasOwnRecord(others: List<TopRecord>): Boolean = !_state.value.wholeRecord(others, downloads.state.value).isEmpty

    /**
     * Changes what is known of the list in one account, writes it down, and brings the downloads in line.
     *
     * @param id The part of the account it was read from, which may not be the active one any more.
     */
    internal fun updateShared(id: String, change: SharedTop.() -> SharedTop) {
        val before = book.part.shared
        val new = book.change(id) { copy(shared = shared.change()) }
        if (new == book) return
        use(new)
        save()
        if (before.others != book.part.shared.others || before.songs != book.part.shared.songs) keepTopOnPhone()
    }

    /** Counts one play. */
    fun record(song: Song, atMillis: Long = time.nowMillis()) {
        if (song.kind == Song.Kind.EPISODE) return
        val list = listens.toMutableList()
        val index = list.indexOfFirst { it.id == song.videoId }
        val plays = if (index >= 0) list.removeAt(index).plays else 0
        list.add(0, Listen(song, plays + 1, atMillis))
        change { copy(listens = list).bounded() }
        didChange()
    }

    /**
     * Fills an empty store from a list of songs the listener played before (most recent first): one play each, order
     * kept. Does nothing once anything has been counted.
     */
    fun seed(songs: List<Song>, nowMillis: Long = time.nowMillis()) {
        if (listens.isNotEmpty()) return
        val seen = HashSet<String>()
        val fresh = songs.filter { it.kind != Song.Kind.EPISODE && seen.add(it.videoId) }.take(ListeningPart.MOST_LISTENS)
        if (fresh.isEmpty()) return
        // A second apart, so that the order of the list is the order of the ties.
        change { copy(listens = fresh.mapIndexed { index, song -> Listen(song, 1, nowMillis - index * 1000L) }) }
        didChange()
    }

    /** Takes a song out of the top list (and so off the phone, unless kept otherwise). It stays counted. */
    fun keepOut(videoId: String) {
        if (videoId in keptOut) return
        change { copy(keptOut = keptOut + videoId) }
        didChange()
    }

    /**
     * Takes songs the listener chose off the phone. The ones in the top list are kept out of it too, or the next play
     * would download them again: they stay off until the listener downloads them themselves. Every screen removes a
     * song's download through here.
     */
    fun removeDownloads(videoIds: Set<String>) {
        // With keeping off nothing downloads by itself, so the song stays in the list.
        val inTop = if (keepsTopDownloaded) videoIds intersect top.map { it.id }.toSet() else emptySet()
        downloads.remove(videoIds)
        if (inTop.isEmpty()) return
        change { copy(keptOut = keptOut + inTop) }
        didChange()
    }

    private fun didChange() {
        hasNewsForAccount = true
        save()
        keepTopOnPhone()
    }

    /** Makes the downloads hold exactly the top list, or not hold it when keeping is off. */
    private fun keepTopOnPhone() {
        // On the Downloads page a second account's list has to be told from the first one's.
        val handle = book.part.owner.handle?.takeIf { collectionId != TOP_COLLECTION_ID }
        val title = listOfNotNull(TOP_TITLE, handle).joinToString(" · ")
        val collection = DownloadCollection(collectionId, kind = DownloadCollection.Kind.PLAYLIST, title = title)
        downloads.sync(if (keepsTopDownloaded) top.map { it.song } else emptyList(), collection)
    }

    /** All or nothing: the new counts go to a file beside the old one, which they then replace. */
    private fun save() {
        val target = file ?: return
        val text = BoomJson.encodeToString(SavedListening.serializer(), SavedListening(book))
        try {
            target.absoluteFile.parentFile?.mkdirs()
            if (isOldFile) {
                // Without its copy the old file stays as it is; the next change tries again.
                val copy = File(target.absoluteFile.parentFile, OLD_FILE_COPY)
                if (target.exists() && !copy.exists()) {
                    val partial = File(copy.path + ".tmp")
                    target.copyTo(partial, overwrite = true)
                    Files.move(partial.toPath(), copy.toPath(), StandardCopyOption.ATOMIC_MOVE)
                }
                isOldFile = false
            }
            val partial = File(target.absoluteFile.parentFile, target.name + ".tmp")
            partial.writeText(text)
            Files.move(partial.toPath(), target.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
        } catch (failure: java.io.IOException) {
            // The next play writes it again.
        }
    }

    companion object {
        const val TOP_LIMIT = 100
        const val TOP_COLLECTION_ID = "boom.top100"
        const val TOP_TITLE = "My Top 100"

        /** Whether a kept collection is the top list of any of the accounts used on this device. */
        fun isTop(collectionId: String): Boolean =
            collectionId == TOP_COLLECTION_ID || collectionId.startsWith("$TOP_COLLECTION_ID.")

        private const val KEEPS_TOP_KEY = "listening.keepsTopDownloaded"
        private const val SHARES_TOP_KEY = "listening.sharesTop"
        private const val OLD_FILE_COPY = "Listening-before-1.1.json"

        /** The top list from the counts: what may be in it, most plays first, then most recently played. */
        fun ranked(listens: List<Listen>, keptOut: Set<String>, standalone: Set<String>): List<Listen> =
            listens.filter { it.song.isAvailable && (it.id in standalone || it.id !in keptOut) }
                .sortedWith(compareByDescending<Listen> { it.plays }.thenByDescending { it.lastPlayed })
                .take(TOP_LIMIT)
    }
}
