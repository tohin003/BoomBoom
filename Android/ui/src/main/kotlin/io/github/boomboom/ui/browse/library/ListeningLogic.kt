package io.github.boomboom.ui.browse.library

import io.github.boomboom.logic.AppServices
import io.github.boomboom.logic.DownloadItem
import io.github.boomboom.logic.DownloadsState
import io.github.boomboom.logic.Listen
import io.github.boomboom.logic.ListeningStore
import io.github.boomboom.logic.QueueSource
import io.github.boomboom.logic.TopSharing
import io.github.boomboom.models.MusicItem
import io.github.boomboom.models.Shelf
import io.github.boomboom.ui.design.DownloadSize

// What the listener's own listening puts on screen, kept free of Compose so it reads plainly and can be checked alone.

/** The shelves built on the phone from [ListeningStore]: no connection needed. */
object ListeningShelves {
    const val RECENT_LIMIT = 20
    const val MOST_LISTENED_LIMIT = 10

    /** The name of the automatic playlist (the same words the listening store gives its kept collection). */
    const val TOP_TITLE = ListeningStore.TOP_TITLE

    /** Where a tap on these songs says they came from. No endpoint: nothing on a server stands behind them. */
    val mostListenedSource = QueueSource(QueueSource.Kind.LIBRARY, "Library", "Most listened")
    val topSource = QueueSource(QueueSource.Kind.LIBRARY, "Playlist", TOP_TITLE)

    /** The latest songs played, newest first. Null when nothing has been counted. */
    fun recentlyPlayed(listens: List<Listen>): Shelf? =
        shelf("boom.recent", "Recently played", listens.filter { it.song.isAvailable }.take(RECENT_LIMIT))

    /** The first of the top list. Null when it is empty. */
    fun mostListened(top: List<Listen>): Shelf? = shelf("boom.mostlistened", "Most listened", top.take(MOST_LISTENED_LIMIT))

    private fun shelf(id: String, title: String, listens: List<Listen>): Shelf? {
        if (listens.isEmpty()) return null
        return Shelf(id = id, title = title, layout = Shelf.Layout.CAROUSEL, items = listens.map { MusicItem.OfSong(it.song) })
    }
}

/**
 * How far the top list has come onto the phone. [pending] counts songs waiting or downloading: a failed song is
 * neither, so it never keeps a spinner turning (the same rule as `CollectionDownloadLook.of`).
 */
data class TopProgress(val downloaded: Int, val total: Int, val bytes: Long, val pending: Int = 0) {
    /** The Top 100 screen's progress line, or null when there is nothing to report. */
    fun progressLine(keeps: Boolean): String? = when {
        total == 0 -> null
        !keeps && downloaded == 0 -> "Not kept on this phone"
        else -> "$downloaded of $total downloaded · ${DownloadSize.text(bytes)}"
    }

    companion object {
        fun of(top: List<Listen>, downloads: DownloadsState): TopProgress {
            val items = downloads.items.associateBy { it.id }
            var result = TopProgress(0, top.size, 0)
            for (listen in top) {
                val item = items[listen.id] ?: continue
                result = when (item.state) {
                    DownloadItem.State.Downloaded ->
                        result.copy(downloaded = result.downloaded + 1, bytes = result.bytes + item.bytes)
                    DownloadItem.State.Waiting, is DownloadItem.State.Downloading -> result.copy(pending = result.pending + 1)
                    is DownloadItem.State.Failed -> result
                }
            }
            return result
        }
    }
}

object TopSongsText {
    /** "1 play", "12 plays". */
    fun plays(count: Int): String = if (count == 1) "1 play" else "$count plays"

    private const val OWN = "Songs you remove stay out of this list. Download one yourself to let it back in."

    /** What stands under the list. [sharing] is null where nothing can be shared. */
    fun footer(sharing: TopSharing.Status?, now: Long): String = when (sharing) {
        null, TopSharing.Status.Off -> OWN
        TopSharing.Status.SignedOut -> "$OWN Sign in to share it with your other devices."
        TopSharing.Status.Waiting -> shared("Not checked yet.")
        is TopSharing.Status.Shared -> {
            val devices = if (sharing.devices == 1) "No other device has joined yet" else "Shared by ${sharing.devices} devices"
            shared("$devices, last checked ${ago(now - sharing.checked)}.")
        }
        is TopSharing.Status.Failed -> shared(
            when (sharing.problem) {
                TopSharing.Problem.UNREACHABLE -> "The playlist could not be reached. BoomBoom will try again."
                TopSharing.Problem.NOT_KEPT -> "YouTube Music did not keep the list as it was written. BoomBoom will try again later."
                TopSharing.Problem.NEWER_APP -> "Another device has a newer BoomBoom. Update this one to share the list again."
            },
        )
    }

    private fun shared(stand: String): String =
        "$OWN\n\nThe plays of all your devices count. BoomBoom keeps the list as a private playlist in your YouTube Music account. $stand"

    private fun ago(millis: Long): String {
        val minutes = millis / 60_000
        return when {
            minutes < 1 -> "just now"
            minutes < 60 -> count(minutes, "minute")
            minutes < 24 * 60 -> count(minutes / 60, "hour")
            else -> count(minutes / (24 * 60), "day")
        }
    }

    private fun count(number: Long, unit: String): String = "$number $unit${if (number == 1L) "" else "s"} ago"
}

/**
 * Removes a downloaded album or playlist. The active account's top list is kept by the listening store, which would
 * fetch it again at the next play, so it is switched off there instead.
 */
fun AppServices.removeDownloadedCollection(id: String) {
    if (id == listening.state.value.topCollectionId) listening.keepsTopDownloaded = false else downloads.removeCollection(id)
}

/** Removes every download. The top list would come back with the next play, so it is switched off first. */
fun AppServices.removeAllDownloads() {
    listening.keepsTopDownloaded = false
    downloads.removeAll()
}
