package io.github.boomboom.logic

import io.github.boomboom.models.LibrarySection
import io.github.boomboom.models.MusicAPI
import io.github.boomboom.models.MusicAPIError
import io.github.boomboom.models.MusicItem
import io.github.boomboom.models.playlistContents
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.SetSerializer
import kotlinx.serialization.builtins.serializer
import java.io.File
import java.nio.file.Files
import java.nio.file.StandardCopyOption

/**
 * Which of the listener's own playlists hold which songs, so that a song already saved can be marked and a second add
 * refused.
 *
 * Observe [state] (song id to the ids of the playlists that hold it); [isSaved] and [playlistsHolding] read it.
 *
 * @param file Where what is known is kept between launches, as JSON. Null keeps it in memory only.
 */
class PlaylistIndex(private val api: MusicAPI, private val file: File? = null) {
    private val _state = MutableStateFlow<Map<String, Set<String>>>(emptyMap())
    val state: StateFlow<Map<String, Set<String>>> = _state.asStateFlow()

    /** Goes up with every refresh and every [clear]: a refresh applies its result only if nothing came after it. */
    private var generation = 0

    /** What [noteAdded] marked since the latest refresh began, which that refresh's reads may have missed. */
    private var notedSinceRefresh: Map<String, Set<String>> = emptyMap()

    private class Read(val holders: Map<String, Set<String>>, val unread: Set<String>)

    init {
        // A file that cannot be read starts empty.
        val saved = try {
            file?.takeIf { it.isFile }?.let { decodeOrNull(SAVED, it.readText()) }
        } catch (failure: java.io.IOException) {
            null
        }
        if (saved != null) _state.value = saved
    }

    /** True when at least one of the listener's own playlists holds the song. */
    fun isSaved(videoId: String): Boolean = _state.value[videoId]?.isNotEmpty() == true

    /** The ids of the listener's own playlists that hold the song. */
    fun playlistsHolding(videoId: String): Set<String> = _state.value[videoId] ?: emptySet()

    /** Reads the listener's own playlists again. */
    suspend fun refresh() {
        generation += 1
        val mine = generation
        notedSinceRefresh = emptyMap()
        val read = try {
            readAll()
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (signedOut: MusicAPIError.SignedOut) {
            if (mine == generation) replace(emptyMap())
            return
        } catch (failure: Exception) {
            // The list of playlists could not be read in full: what was known stays.
            return
        }
        if (mine != generation) return
        val fresh = read.holders.toMutableMap()
        // A playlist whose songs could not be read this time keeps what was known of it.
        for ((videoId, playlists) in _state.value) {
            val kept = playlists intersect read.unread
            if (kept.isNotEmpty()) fresh[videoId] = (fresh[videoId] ?: emptySet()) + kept
        }
        for ((videoId, playlists) in notedSinceRefresh) fresh[videoId] = (fresh[videoId] ?: emptySet()) + playlists
        replace(fresh)
    }

    /** The app itself just added these songs to a playlist: mark them at once, without waiting for a refresh. */
    fun noteAdded(videoIds: List<String>, playlistId: String) {
        val id = plain(playlistId)
        val holders = _state.value.toMutableMap()
        val noted = notedSinceRefresh.toMutableMap()
        for (videoId in videoIds) {
            holders[videoId] = (holders[videoId] ?: emptySet()) + id
            noted[videoId] = (noted[videoId] ?: emptySet()) + id
        }
        notedSinceRefresh = noted
        replace(holders)
    }

    /** Forgets everything (the account changed). */
    fun clear() {
        generation += 1
        notedSinceRefresh = emptyMap()
        replace(emptyMap())
    }

    /**
     * Every song in every playlist the listener owns and can edit, and the playlists whose songs could not be read.
     * Throws unless every page of the list of playlists was read.
     */
    private suspend fun readAll(): Read {
        var page = api.library(LibrarySection.PLAYLISTS)
        val items = page.shelves.flatMap { it.items }.toMutableList()
        val tokens = HashSet<String>()
        while (true) {
            val token = page.continuation ?: break
            if (!tokens.add(token) || tokens.size > MOST_LIBRARY_PAGES) {
                throw MusicAPIError.Unreadable("library continuation does not end")
            }
            page = api.browseContinuation(token)
            items += page.shelves.flatMap { it.items }
        }
        // Only the listener's own playlists: not "Liked music" and the like.
        val ids = items.filterIsInstance<MusicItem.OfPlaylist>().map { plain(it.playlist.id) }
            .filter { it.startsWith("PL") }.distinct()
        val read = HashMap<String, Set<String>>()
        val unread = HashSet<String>()
        for (id in ids) {
            val contents = try {
                api.playlistContents(id)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (signedOut: MusicAPIError.SignedOut) {
                // Signed out is the whole account, not this playlist.
                throw signedOut
            } catch (failure: Exception) {
                unread += id
                continue
            }
            if (!contents.page.isEditable) continue
            for (videoId in contents.videoIds) read[videoId] = (read[videoId] ?: emptySet()) + id
        }
        return Read(read, unread)
    }

    private fun replace(fresh: Map<String, Set<String>>) {
        _state.value = fresh
        save()
    }

    /** All or nothing: the new record goes to a file beside the old one, which it then replaces. */
    private fun save() {
        val target = file ?: return
        val text = BoomJson.encodeToString(SAVED, _state.value)
        try {
            target.absoluteFile.parentFile?.mkdirs()
            val partial = File(target.absoluteFile.parentFile, target.name + ".tmp")
            partial.writeText(text)
            Files.move(partial.toPath(), target.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
        } catch (failure: java.io.IOException) {
            // The next change writes it again.
        }
    }

    companion object {
        private const val MOST_LIBRARY_PAGES = 1000
        private val SAVED = MapSerializer(String.serializer(), SetSerializer(String.serializer()))

        /** A playlist id without the "VL" that browse ids put in front of it. */
        fun plain(id: String): String = if (id.startsWith("VL")) id.drop(2) else id
    }
}
