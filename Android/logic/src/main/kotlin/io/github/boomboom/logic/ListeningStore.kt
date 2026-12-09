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
) {
    /**
     * The most played songs that may be in the list, given what is on the phone (a song the listener downloaded on its
     * own is let back in): most plays first, ties broken by most recently played, at most [ListeningStore.TOP_LIMIT].
     */
    fun top(downloads: DownloadsState): List<Listen> =
        ListeningStore.ranked(listens, keptOut, downloads.items.filter { it.isStandalone }.map { it.id }.toSet())
}

@Serializable
private class SavedListening(val listens: List<Listen> = emptyList(), val keptOut: Set<String> = emptySet())

/**
 * What the listener plays, counted on the phone, and their most played songs kept on it by themselves once the listener
 * switches that on.
 *
 * One store owns the listening; [DownloadStore] stays the only owner of what is on the phone. Whenever the top list may
 * have changed, this store makes one kept playlist ("My Top 100") hold exactly that list.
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
    private val _state = MutableStateFlow(ListeningState(keepsTopDownloaded = storage.getBoolean(KEEPS_TOP_KEY) ?: false))
    val state: StateFlow<ListeningState> = _state.asStateFlow()

    val listens: List<Listen> get() = _state.value.listens
    val keptOut: Set<String> get() = _state.value.keptOut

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
        }

    private fun update(change: ListeningState.() -> ListeningState) {
        _state.value = _state.value.change()
    }

    init {
        // A file that cannot be read starts an empty store.
        val saved = try {
            file?.takeIf { it.isFile }?.let { decodeOrNull(SavedListening.serializer(), it.readText()) }
        } catch (failure: java.io.IOException) {
            null
        }
        if (saved != null) update { copy(listens = saved.listens, keptOut = saved.keptOut) }
        // No counts while the top list is still kept means they were lost: count the kept songs in falling order, the
        // last with 2 plays, so that a first play of a new song cannot take a kept one off the phone because of the loss.
        if (listens.isEmpty()) {
            val now = time.nowMillis()
            val kept = downloads.songsOf(TOP_COLLECTION_ID)
            update {
                copy(listens = kept.mapIndexed { index, item -> Listen(item.song, kept.size - index + 1, now - index * 1000L) })
            }
        }
        // At start an empty list must never remove what is kept (the rebuild above covers lost counts; this covers
        // anything it cannot).
        if (!(keepsTopDownloaded && top.isEmpty())) keepTopOnPhone()
    }

    /** Counts one play. */
    fun record(song: Song, atMillis: Long = time.nowMillis()) {
        if (song.kind == Song.Kind.EPISODE) return
        val list = listens.toMutableList()
        val index = list.indexOfFirst { it.id == song.videoId }
        val plays = if (index >= 0) list.removeAt(index).plays else 0
        list.add(0, Listen(song, plays + 1, atMillis))
        if (list.size > MOST_LISTENS) {
            val forgotten = list.sortedWith(compareBy<Listen>({ it.plays }, { it.lastPlayed }))
                .take(list.size - MOST_LISTENS).map { it.id }.toSet()
            list.removeAll { it.id in forgotten }
        }
        update { copy(listens = list) }
        didChange()
    }

    /**
     * Fills an empty store from a list of songs the listener played before (most recent first): one play each, order
     * kept. Does nothing once anything has been counted.
     */
    fun seed(songs: List<Song>, nowMillis: Long = time.nowMillis()) {
        if (listens.isNotEmpty()) return
        val seen = HashSet<String>()
        val fresh = songs.filter { it.kind != Song.Kind.EPISODE && seen.add(it.videoId) }.take(MOST_LISTENS)
        if (fresh.isEmpty()) return
        // A second apart, so that the order of the list is the order of the ties.
        update { copy(listens = fresh.mapIndexed { index, song -> Listen(song, 1, nowMillis - index * 1000L) }) }
        didChange()
    }

    /** Takes a song out of the top list (and so off the phone, unless kept otherwise). It stays counted. */
    fun keepOut(videoId: String) {
        if (videoId in keptOut) return
        update { copy(keptOut = keptOut + videoId) }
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
        update { copy(keptOut = keptOut + inTop) }
        didChange()
    }

    private fun didChange() {
        save()
        keepTopOnPhone()
    }

    /** Makes the downloads hold exactly the top list, or not hold it when keeping is off. */
    private fun keepTopOnPhone() {
        val collection = DownloadCollection(id = TOP_COLLECTION_ID, kind = DownloadCollection.Kind.PLAYLIST, title = TOP_TITLE)
        downloads.sync(if (keepsTopDownloaded) top.map { it.song } else emptyList(), collection)
    }

    /** All or nothing: the new counts go to a file beside the old one, which they then replace. */
    private fun save() {
        val target = file ?: return
        val text = BoomJson.encodeToString(SavedListening.serializer(), SavedListening(listens, keptOut))
        try {
            target.absoluteFile.parentFile?.mkdirs()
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

        /** The file stays bounded: past this many songs, the least played (oldest first) are forgotten. */
        private const val MOST_LISTENS = 2000
        private const val KEEPS_TOP_KEY = "listening.keepsTopDownloaded"

        /** The top list from the counts: what may be in it, most plays first, then most recently played. */
        fun ranked(listens: List<Listen>, keptOut: Set<String>, standalone: Set<String>): List<Listen> =
            listens.filter { it.song.isAvailable && (it.id in standalone || it.id !in keptOut) }
                .sortedWith(compareByDescending<Listen> { it.plays }.thenByDescending { it.lastPlayed })
                .take(TOP_LIMIT)
    }
}
