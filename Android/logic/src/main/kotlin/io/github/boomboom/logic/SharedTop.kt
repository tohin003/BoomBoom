package io.github.boomboom.logic

import io.github.boomboom.models.Song
import kotlinx.serialization.Serializable

/** What this phone remembers of one account's shared list. Only [TopSharing] changes it. */
@Serializable
data class SharedTop(
    /** This phone's name in the text. */
    val device: String = "",
    /** The highest version of the own record that was sent, whether it arrived or not. */
    val tried: Long = 0,
    /** The playlist this phone writes to. */
    val playlist: Playlist? = null,
    /** Every playlist of the account that holds the shared list. */
    val ours: Set<String> = emptySet(),
    /** The other devices' records, the newest first. */
    val others: List<TopRecord> = emptyList(),
    /** The songs only the other devices know. */
    val songs: Map<String, Song> = emptyMap(),
    /** How often a song was sent to the playlist and is still not in it. */
    val adds: Map<String, Int> = emptyMap(),
    /** How often a song's title was asked for in vain. */
    val asked: Map<String, Int> = emptyMap(),
    /** The version of each record in the last text that was sent, until a look has read it back. */
    val wrote: Map<String, Long> = emptyMap(),
    /** How many texts in a row were not kept. */
    val unkept: Int = 0,
    /** Nothing is written until then (milliseconds). */
    val pausedUntil: Long? = null,
    /** When the last look that went well ended (milliseconds). */
    val lookedAt: Long? = null,
    /** Why the last look failed. */
    val problem: TopSharing.Problem? = null,
    /**
     * The kept-out songs this phone's record named when it was last read. They stay named: the other devices cut such
     * songs first, and one that nobody names any more would come back with them.
     */
    val named: List<String> = emptyList(),
) {
    @Serializable
    data class Playlist(
        val id: String,
        /** Whether it came back with our text in it. */
        val wasSeen: Boolean,
        /** How many looks in a row did not find it. */
        val missed: Int = 0,
    )

    /** What [settle] decided, and why nothing may be written now. */
    internal class Settled(val shared: SharedTop, val problem: TopSharing.Problem?)

    /**
     * Takes in the records a look found. One that is missing, damaged or older never removes what is remembered.
     *
     * @param inPlaylist The records of the playlist this device writes to, null when it was not found.
     * @param holdsOwn Whether this device has a record of its own to write, beside the others.
     */
    internal fun take(found: List<TopRecord>, inPlaylist: List<TopRecord>?, holdsOwn: Boolean, now: Long): SharedTop {
        var next = this
        if (inPlaylist != null && wrote.isNotEmpty()) {
            val there = inPlaylist.associate { it.device to it.version }
            val isKept = wrote.all { (device, version) -> (there[device] ?: -1) >= version }
            // Another device that wrote over ours is not the service's doing.
            val isAnothers = there.any { (device, version) -> (wrote[device] ?: -1) < version }
            val inARow = if (isKept || isAnothers) 0 else unkept + 1
            next = next.copy(wrote = emptyMap(), unkept = inARow)
            if (inARow >= 2) next = next.copy(unkept = 0, pausedUntil = now + PAUSE_MS)
        }
        // A record of mine that I never wrote: this phone's data is a copy of another device's.
        val mine = found.firstOrNull { it.device == next.device }
        if (mine != null && mine.version > next.tried) next = next.copy(device = newDevice())
        val limit = if (holdsOwn) SharedTopText.MAX_OTHERS else SharedTopText.MAX_OTHERS + 1
        var newest = SharedTopText.newest(found.filter { it.device != next.device } + others).take(limit)
        // A text can be so full that there is no room for this device: the oldest record gives way.
        val own = if (holdsOwn) SharedTopText.NEWCOMER else 0
        while (newest.isNotEmpty() && SharedTopText.write(newest).length + own > SharedTopText.MAX_LENGTH) newest = newest.dropLast(1)
        return next.copy(others = newest)
    }

    /**
     * Settles which playlist is written to. Without one of ours a new one may be made when this gives no problem and no
     * playlist; a playlist this device made or saw may only be hidden for a while, so it is waited for.
     *
     * @param found The smallest id of the account's playlists that are ours.
     * @param isReadable Whether the remembered playlist is there, ours or not.
     */
    internal fun settle(found: String?, isReadable: Boolean): Settled {
        if (found != null) return Settled(copy(playlist = Playlist(found, wasSeen = true)), null)
        val waited = (playlist ?: return Settled(this, null)).let { it.copy(missed = it.missed + 1) }
        // Ours never came back with its marker: the service does not keep it, and another one would fare no better.
        val isUseless = isReadable && !waited.wasSeen
        if (waited.missed >= 2 && !isUseless) return Settled(copy(playlist = null, wrote = emptyMap()), null)
        return Settled(
            copy(playlist = waited),
            if (isUseless) TopSharing.Problem.NOT_KEPT else TopSharing.Problem.UNREACHABLE,
        )
    }

    internal companion object {
        const val MAX_TRIES = 3
        private const val PAUSE_MS = 6 * 3_600_000L
        private const val NAME_LETTERS = "abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789"

        fun newDevice(): String = String(CharArray(8) { NAME_LETTERS.random() })
    }
}
