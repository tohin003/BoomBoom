package io.github.boomboom.logic

import io.github.boomboom.models.LibrarySection
import io.github.boomboom.models.MusicAPI
import io.github.boomboom.models.MusicAPIError
import io.github.boomboom.models.MusicItem
import io.github.boomboom.models.PlaylistItem
import io.github.boomboom.models.PlaylistPage
import io.github.boomboom.models.PlaylistPrivacy
import io.github.boomboom.models.Song
import io.github.boomboom.models.WatchEndpoint
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch

/**
 * Keeps "My Top 100" the same on all of the listener's devices, through one private playlist in their own account.
 *
 * [ListeningStore] owns the counts and the list; this only reads the other devices' records from the account and writes
 * this device's own. A look that fails up to and including that writing leaves the list and the downloads as they were.
 * The playlist's songs are tidied afterwards, and nothing that happens with them undoes the exchange.
 *
 * @param scope The stores' own thread.
 */
class TopSharing(
    private val api: MusicAPI,
    private val session: SessionStore,
    private val listening: ListeningStore,
    private val scope: CoroutineScope,
    private val time: Clock = Clock.System,
) {
    /** How the sharing stands, for the page's footer. */
    sealed interface Status {
        data object Off : Status
        data object SignedOut : Status

        /** Not looked yet. */
        data object Waiting : Status
        data class Shared(val devices: Int, val checked: Long) : Status
        data class Failed(val problem: Problem) : Status
    }

    enum class Problem {
        UNREACHABLE,

        /** The service does not give our text back: nothing is written for some hours. */
        NOT_KEPT,

        /** A later version of the app wrote the list. */
        NEWER_APP,
    }

    /** The account changed, or sharing was switched off. */
    private class Changed : Exception()

    private class Stop(val problem: Problem) : Exception()

    /** The account a look began with, and the collection that names its part of the listening. */
    private data class Visit(val revision: Int, val part: String)

    /** Our playlist as it stands in the account. */
    private class Kept(val id: String, val records: List<TopRecord>, val tracks: List<Song>)

    /**
     * What a look read: our playlist (null when the account has none and one is to be made), and what the other devices
     * play, which reaches the list and the downloads only when the whole exchange went well.
     */
    private class Reading(val kept: Kept?, val others: List<TopRecord>, val songs: Map<String, Song>)

    private class Written(val playlist: String, val records: List<TopRecord>)

    private var isLooking = false
    private var didStart = false

    /** When the last look began, good or not. */
    private var lastTry: Long? = null

    /**
     * Looks at every sign-in and change of account, when sharing is switched on, and from time to time while the app
     * runs. Once.
     */
    fun start() {
        if (didStart) return
        didStart = true
        scope.launch {
            session.state.map { it.accounts }.distinctUntilChanged().collect(listening::follow)
        }
        scope.launch {
            combine(session.state, listening.state) { session, listening ->
                // An account that becomes known late is looked at then.
                listOf(session.revision, session.isSignedIn, session.account != null, listening.sharesTop, listening.topCollectionId)
            }.distinctUntilChanged().collect {
                // Not awaited: a look that runs notices the change itself and starts over.
                scope.launch { lookAndStart() }
            }
        }
        scope.launch {
            while (true) {
                delay(CLOCK_MS)
                if (isDue) lookAndStart()
            }
        }
    }

    /** At a turn of the ten-minute clock: something was played or went wrong since, or half an hour has gone by. */
    internal val isDue: Boolean
        get() {
            val last = lastTry
            return listening.hasNewsForAccount || last == null || time.nowMillis() - last >= OFTEN_ENOUGH_MS
        }

    /**
     * The app came to the front, or the page opened: looks unless that was done in the last two minutes. The look goes on
     * when the page closes.
     */
    fun lookSoon() {
        lastTry?.let { if (time.nowMillis() - it < JUST_NOW_MS) return }
        scope.launch { lookAndStart() }
    }

    private suspend fun lookAndStart() {
        look()
        startFromHistory()
    }

    /**
     * On an account's first day its list starts from its history. Only once it is known that no other device has a list
     * for it: the made-up plays would count on all of them.
     */
    internal suspend fun startFromHistory() {
        val now = session.state.value
        if (isLooking || now.account == null || listening.listens.isNotEmpty() || listening.top.isNotEmpty()) return
        when (val status = status(listening.state.value, now)) {
            Status.SignedOut, Status.Waiting -> return
            is Status.Failed -> if (status.problem == Problem.UNREACHABLE) return
            Status.Off, is Status.Shared -> Unit
        }
        val visit = visit()
        val history = try {
            api.history()
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: Exception) {
            return
        }
        if (visit() != visit) return
        listening.seed(history.shelves.flatMap { it.items }.mapNotNull { it.asSong })
        // With nothing to seed there is nothing to write either.
        if (listening.listens.isNotEmpty()) look()
    }

    /** Reads the other devices' records from the account and writes what differs. */
    suspend fun look() {
        // Before the early return: a sign-out while a look hangs must not be missed.
        listening.follow(session.state.value.accounts)
        if (isLooking) return
        isLooking = true
        try {
            do {
                val began = visit()
                lookOnce()
            } while (began != visit())
        } finally {
            isLooking = false
        }
    }

    private fun visit() = Visit(session.state.value.revision, listening.collectionId)

    private suspend fun lookOnce() {
        if (!listening.sharesTop || !session.state.value.isSignedIn) return
        lastTry = time.nowMillis()
        val revision = session.state.value.revision
        // Only a known account may be written to: what is counted here may belong to a part this phone has already.
        if (session.state.value.account == null) session.refreshAccount()
        listening.follow(session.state.value.accounts)
        val visit = visit()
        if (visit.revision != revision) return
        try {
            check(visit)
            if (session.state.value.account == null) throw Stop(Problem.UNREACHABLE)
            val reading = read(visit)
            listening.hasNewsForAccount = false
            val written = write(reading, visit)
            remember(visit) {
                copy(others = reading.others, songs = reading.songs, lookedAt = time.nowMillis(), problem = null)
            }
            if (written == null) return
            try {
                tidy(written, reading.kept, visit)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: Exception) {
                // The lists are exchanged: the songs wait for the next look.
                listening.hasNewsForAccount = true
            }
        } catch (cancelled: CancellationException) {
            listening.hasNewsForAccount = true
            throw cancelled
        } catch (failure: Exception) {
            listening.hasNewsForAccount = true
            if (failure !is Changed) {
                remember(visit) { copy(problem = (failure as? Stop)?.problem ?: Problem.UNREACHABLE) }
            }
        }
    }

    /** What a look learnt goes to the account it began with. */
    private fun remember(visit: Visit, change: SharedTop.() -> SharedTop) = listening.updateShared(visit.part, change)

    /** Before every request and after every answer: still the same account, and still wanted. */
    private fun check(visit: Visit) {
        if (!listening.sharesTop || !session.state.value.isSignedIn || visit() != visit) throw Changed()
    }

    private suspend fun <Answer> ask(visit: Visit, request: suspend () -> Answer): Answer {
        check(visit)
        val answer = request()
        check(visit)
        return answer
    }

    /** Reads everything the look needs, and remembers what the next look needs of it. */
    private suspend fun read(visit: Visit): Reading {
        var next = listening.state.value.shared
        val listed = api.ownPlaylists { check(visit) }
        val listedIds = listed.map { PlaylistIndex.plain(it.id) }.toSet()
        val pages = mutableListOf<Pair<String, PlaylistPage>>()
        var isReadable = false
        val remembered = next.playlist?.id
        val titled = listed.filter { it.title.trim() == ListeningStore.TOP_TITLE }.map { PlaylistIndex.plain(it.id) }.sorted()
        // The remembered one comes last when it was renamed, so that the devices do not stay apart.
        for (id in (titled + listOfNotNull(remembered)).distinct()) {
            val page = try {
                ask(visit) { api.playlist(id) }
            } catch (failure: MusicAPIError) {
                if (!isRefusal(failure) || (id == remembered && id in listedIds)) throw failure
                continue
            }
            if (id == remembered) isReadable = true
            if (!page.isEditable || !SharedTopText.isOurs(page.description)) continue
            if (SharedTopText.isNewer(page.description)) throw Stop(Problem.NEWER_APP)
            pages += id to page
        }

        val kept = pages.firstOrNull()?.let { (id, page) ->
            Kept(id, SharedTopText.read(page.description), allTracks(page, visit))
        }

        val found = SharedTopText.newest(pages.flatMap { SharedTopText.read(it.second.description) })
        val holdsOwn = listening.hasOwnRecord(found.filter { it.device != next.device })
        next = next.take(found, kept?.records, holdsOwn, time.nowMillis())
        kept?.records?.firstOrNull { it.device == next.device }?.let { next = next.copy(named = it.out) }
        val settled = next.settle(kept?.id, isReadable)
        next = settled.shared
        next = next.copy(ours = pages.map { it.first }.toSet() + listOfNotNull(next.playlist?.id))
        next = next.withTitles(pages.flatMap { it.second.tracks } + kept?.tracks.orEmpty(), visit)

        check(visit)
        val reading = Reading(kept, next.others, next.songs)
        val isPaused = next.pausedUntil?.let { it > time.nowMillis() } == true
        remember(visit) {
            // With nothing to write, the look ends here, and what it read counts.
            if (settled.problem == null && !isPaused) next.copy(others = others, songs = songs) else next
        }
        if (settled.problem != null) throw Stop(settled.problem)
        if (isPaused) throw Stop(Problem.NOT_KEPT)
        return reading
    }

    private suspend fun allTracks(page: PlaylistPage, visit: Visit): List<Song> {
        val tracks = page.tracks.toMutableList()
        val seen = mutableSetOf<String>()
        var token = page.continuation
        while (token != null) {
            val current: String = token
            if (!seen.add(current) || seen.size > MAX_PAGES) {
                throw MusicAPIError.Unreadable("playlist continuation does not end")
            }
            val more = ask(visit) { api.playlistContinuation(current) }
            tracks += more.songs
            token = more.continuation
        }
        return tracks
    }

    /** Titles and covers of the songs only the other devices know: from the playlist, a few more from the service. */
    private suspend fun SharedTop.withTitles(tracks: List<Song>, visit: Visit): SharedTop {
        val known = listening.listens.filter { it.song.isAvailable }.map { it.id }.toSet()
        val mentioned = others.flatMap { it.songs }.map { it.id }.toSet() - known
        val songs = songs.filterKeys { it in mentioned }.toMutableMap()
        for (track in tracks) if (track.videoId in mentioned) songs[track.videoId] = plain(track)
        val asked = asked.filterKeys { it in mentioned && it !in songs }.toMutableMap()
        val own = listening.ownRecord(others).copy(device = device)
        val unknown = SharedTopMerge.list(others + own).map { it.id }
            .filter { it in mentioned && it !in songs && (asked[it] ?: 0) < SharedTop.MAX_TRIES }
        for (id in unknown.take(MAX_SONG_QUESTIONS)) {
            val song = try {
                ask(visit) { api.watchQueue(WatchEndpoint(videoId = id)) }.songs.firstOrNull { it.videoId == id }
            } catch (failure: MusicAPIError) {
                if (!isRefusal(failure)) throw failure
                null
            }
            if (song != null) songs[id] = plain(song) else asked[id] = (asked[id] ?: 0) + 1
        }
        return copy(songs = songs, asked = asked)
    }

    /**
     * Writes the text when it differs, or makes the playlist with it. The songs come after, in [tidy]. Null when there is
     * no record at all.
     */
    private suspend fun write(reading: Reading, visit: Visit): Written? {
        val shared = listening.state.value.shared
        val copy = reading.kept?.records?.firstOrNull { it.device == shared.device }
        val fresh = listening.ownRecord(reading.others)
        val version = maxOf(time.nowMillis() / 1000, shared.tried + 1, (copy?.version ?: 0) + 1)
        val own = copy?.takeIf { it.hasSameContent(fresh) } ?: fresh.copy(version = version)
        val records = if (copy == null && !listening.hasOwnRecord(reading.others)) {
            reading.others
        } else {
            listOf(own) + reading.others
        }
        if (records.isEmpty()) return null
        val text = SharedTopText.write(records)
        val versions = records.associate { it.device to it.version }

        val kept = reading.kept
        if (kept == null) {
            remember(visit) { copy(tried = maxOf(tried, own.version)) }
            val id = PlaylistIndex.plain(
                ask(visit) { api.createPlaylist(ListeningStore.TOP_TITLE, text, PlaylistPrivacy.PRIVATE, emptyList()) },
            )
            remember(visit) { copy(playlist = SharedTop.Playlist(id, wasSeen = false), ours = ours + id, wrote = versions) }
            return Written(id, records)
        }
        if (kept.records.map { it.text }.toSet() != records.map { it.text }.toSet()) {
            remember(visit) { copy(tried = maxOf(tried, own.version)) }
            ask(visit) { api.editPlaylist(kept.id, title = null, description = text, privacy = null) }
            remember(visit) { copy(wrote = versions) }
        }
        return Written(kept.id, records)
    }

    /**
     * Sends the missing songs, then takes away what left the list. Which songs belong comes from the records alone, or two
     * devices would undo each other's work for ever.
     */
    private suspend fun tidy(written: Written, kept: Kept?, visit: Visit) {
        val wanted = SharedTopMerge.list(written.records).map { it.id }
        val tracks = kept?.tracks.orEmpty()
        // Suggested songs under a short playlist have no place in it. (Without any place given, all count as in it.)
        val placed = tracks.filter { it.setVideoId != null }
        val present = placed.ifEmpty { tracks }.map { it.videoId }.toSet()
        val missing = wanted.filter { it !in present }
        remember(visit) { copy(adds = adds.filterKeys { it in missing }) }
        add(missing, written.playlist, visit)

        // Only songs of a list go: any other track may be an official video under its other id, or put in by hand.
        // shortcut: such a video that leaves the list stays in the playlist, until we learn its other id.
        val mentioned = (written.records + kept?.records.orEmpty()).flatMap { record -> record.songs.map { it.id } + record.out }
        val known = listening.state.value.keptOut + listening.listens.map { it.id } + mentioned
        val staying = wanted.toMutableSet()
        val surplus = placed.filter { it.videoId in known && !staying.remove(it.videoId) }
        if (surplus.isNotEmpty()) ask(visit) { api.removeFromPlaylist(written.playlist, surplus) }
    }

    /**
     * Sends songs to the playlist. A batch the service refuses is halved until the refused song is alone; that one is
     * remembered and left.
     */
    private suspend fun add(ids: List<String>, playlist: String, visit: Visit) {
        val tries = listening.state.value.shared.adds
        val first = ids.filter { (tries[it] ?: 0) < SharedTop.MAX_TRIES }
        val batches = ArrayDeque(listOf(first).filter { it.isNotEmpty() })
        val sent = mutableListOf<String>()
        val refused = mutableListOf<String>()
        try {
            while (true) {
                val batch = batches.removeLastOrNull() ?: break
                try {
                    ask(visit) { api.addToPlaylist(playlist, batch) }
                    sent += batch
                } catch (failure: MusicAPIError) {
                    if (!isRefusal(failure)) throw failure
                    if (batch.size == 1) {
                        refused += batch
                        if (sent.isEmpty() && refused.size >= REFUSED_IN_A_ROW) throw failure
                    } else {
                        batches += batch.drop(batch.size / 2)
                        batches += batch.take(batch.size / 2)
                    }
                }
            }
        } finally {
            // When a request fails too: what was sent stays known. When the service refuses everything, the fault may not
            // be the songs': they get another chance.
            val strikes = if (sent.isEmpty() && first.size > 1) 1 else SharedTop.MAX_TRIES
            remember(visit) {
                val now = adds.toMutableMap()
                for (id in sent) now[id] = (now[id] ?: 0) + 1
                for (id in refused) now[id] = (now[id] ?: 0) + strikes
                copy(adds = now)
            }
        }
    }

    companion object {
        private const val MAX_SONG_QUESTIONS = 20
        private const val MAX_PAGES = 1000
        private const val REFUSED_IN_A_ROW = 5
        private const val CLOCK_MS = 600_000L
        private const val OFTEN_ENOUGH_MS = 29 * 60_000L
        private const val JUST_NOW_MS = 120_000L

        fun status(listening: ListeningState, session: SessionState): Status {
            val shared = listening.shared
            return when {
                !listening.sharesTop -> Status.Off
                !session.isSignedIn -> Status.SignedOut
                shared.problem != null -> Status.Failed(shared.problem)
                shared.lookedAt == null -> Status.Waiting
                else -> Status.Shared(shared.others.size + 1, shared.lookedAt)
            }
        }

        /** The service understood the request and said no, or has nothing there: asking again gives the same answer. */
        private fun isRefusal(failure: MusicAPIError): Boolean = when (failure) {
            is MusicAPIError.Unreadable -> true
            is MusicAPIError.Network -> "HTTP 400" in failure.detail || "HTTP 404" in failure.detail
            else -> false
        }

        /** A track without what belongs to its place in the playlist. */
        private fun plain(track: Song): Song = track.copy(setVideoId = null, playsText = null)
    }
}

/**
 * The listener's own playlists (not "Liked music" and the like), each once. Throws unless every page of the list was read,
 * so that nobody decides on a part of it.
 *
 * @param check Called around every request; what it throws ends the reading.
 */
internal suspend fun MusicAPI.ownPlaylists(check: () -> Unit = {}): List<PlaylistItem> {
    check()
    var page = library(LibrarySection.PLAYLISTS)
    check()
    val items = page.shelves.flatMap { it.items }.toMutableList()
    val tokens = HashSet<String>()
    while (true) {
        val token = page.continuation ?: break
        if (!tokens.add(token) || tokens.size > MOST_LIBRARY_PAGES) {
            throw MusicAPIError.Unreadable("library continuation does not end")
        }
        page = browseContinuation(token)
        check()
        items += page.shelves.flatMap { it.items }
    }
    return items.filterIsInstance<MusicItem.OfPlaylist>().map { it.playlist }
        .filter { PlaylistIndex.plain(it.id).startsWith("PL") }.distinctBy { PlaylistIndex.plain(it.id) }
}

private const val MOST_LIBRARY_PAGES = 1000
