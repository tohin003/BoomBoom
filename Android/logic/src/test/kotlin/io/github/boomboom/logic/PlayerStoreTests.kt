package io.github.boomboom.logic

import io.github.boomboom.models.LikeStatus
import io.github.boomboom.models.Lyrics
import io.github.boomboom.models.Song
import io.github.boomboom.models.SongsContinuation
import io.github.boomboom.models.WatchEndpoint
import io.github.boomboom.models.WatchQueue
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlin.random.Random
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.milliseconds

/** A data source with just enough behaviour for the queue: every song's radio is five numbered followers. */
private class StubAPI : StubMusicAPI() {
    /** How many songs follow in a radio, and come with each request for more. */
    var radioLength = 5
    var moreLength = 3

    /** Answers that wait until the test lets them go, by their request ("more-abc", or a song's id for its radio). */
    val held = mutableMapOf<String, CompletableDeferred<Unit>>()

    override suspend fun watchQueue(endpoint: WatchEndpoint): WatchQueue {
        val seed = endpoint.videoId ?: endpoint.playlistId ?: "x"
        held[seed]?.await()
        val first = Song(videoId = seed, title = "Song $seed", duration = 200.0)
        val rest = (1..radioLength).map { Song(videoId = "$seed-r$it", title = "Radio $it", duration = 180.0) }
        return WatchQueue(
            songs = listOf(first) + rest, currentIndex = 0, continuation = "more-$seed",
            lyricsBrowseId = "lyrics-$seed", relatedBrowseId = "related-$seed",
        )
    }

    override suspend fun watchQueueContinuation(token: String): SongsContinuation {
        held[token]?.await()
        return SongsContinuation(
            (1..moreLength).map { Song(videoId = "$token-$it", title = "More $it", duration = 150.0) }, null,
        )
    }

    override suspend fun lyrics(browseId: String) = Lyrics(lines = listOf(Lyrics.Line(text = browseId)))
}

private data class Rig(val store: PlayerStore, val engine: SimulatedEngine)

/** A store whose saved settings a test can look at. */
private fun TestScope.makeStoreKeepingStorage(api: StubAPI = StubAPI()): Pair<PlayerStore, InMemoryKeyValueStore> {
    val time = virtualClock()
    val engine = SimulatedEngine(backgroundScope, time)
    engine.loadDelay = 5.milliseconds
    val storage = InMemoryKeyValueStore()
    return PlayerStore(api, engine, storage, backgroundScope, time) to storage
}

private fun song(id: String, duration: Double) = Song(videoId = id, title = id.uppercase(), duration = duration)

private fun TestScope.makeStore(api: StubAPI = StubAPI()): Rig {
    val time = virtualClock()
    val engine = SimulatedEngine(backgroundScope, time)
    engine.loadDelay = 5.milliseconds
    return Rig(PlayerStore(api, engine, InMemoryKeyValueStore(), backgroundScope, time), engine)
}

@OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
class PlayerStoreTests {
    @Test
    fun playingASongFillsTheQueueWithItsRadio() = runTest {
        val (store, _) = makeStore()
        store.play(Song(videoId = "abc", title = "Abc", duration = 200.0))
        assertEquals("abc", store.current?.videoId)
        assertEquals(PlaybackStatus.Loading, store.status)
        assertTrue(eventually { store.status == PlaybackStatus.Playing && store.queue.size == 6 })
        assertEquals(
            listOf("abc", "abc-r1", "abc-r2", "abc-r3", "abc-r4", "abc-r5"), store.queue.map { it.song.videoId },
        )
        assertEquals(QueueSource.Kind.RADIO, store.source?.kind)
        assertEquals("lyrics-abc", store.lyrics()?.lines?.first()?.text)
    }

    @Test
    fun playingAListStartsAtTheChosenSong() = runTest {
        val (store, _) = makeStore()
        store.play(songs(5), startAt = 2, source = QueueSource(QueueSource.Kind.ALBUM, "Album", "A"))
        assertEquals("v2", store.current?.videoId)
        assertTrue(store.hasPrevious && store.hasNext)
        store.next()
        assertEquals("v3", store.current?.videoId)
        store.previous()
        assertEquals("v2", store.current?.videoId)
        assertEquals(listOf("v3", "v4"), store.upNext.map { it.song.videoId })
    }

    @Test
    fun previousRestartsTheSongWhenWellIntoIt() = runTest {
        val (store, _) = makeStore()
        store.play(songs(3), startAt = 1)
        assertTrue(eventually { store.status == PlaybackStatus.Playing })
        store.seek(50.0)
        store.previous()
        assertEquals("v1", store.current?.videoId)
        assertEquals(0.0, store.clock.position)
    }

    @Test
    fun queueEdits() = runTest {
        val (store, _) = makeStore()
        store.play(songs(4), startAt = 0)
        store.playNext(listOf(Song(videoId = "n", title = "Next")))
        store.addToQueue(listOf(Song(videoId = "z", title = "Last")))
        assertEquals(listOf("v0", "n", "v1", "v2", "v3", "z"), store.queue.map { it.song.videoId })
        store.moveQueue(listOf(5), toOffset = 1)
        assertEquals(listOf("v0", "z", "n", "v1", "v2", "v3"), store.queue.map { it.song.videoId })
        val removed = store.queue[2].id
        store.removeFromQueue(setOf(removed))
        assertEquals(listOf("v0", "z", "v1", "v2", "v3"), store.queue.map { it.song.videoId })
        // Removing the current song moves on to the next.
        store.removeFromQueue(setOf(store.queue[0].id))
        assertEquals("z", store.current?.videoId)
        store.clearUpNext()
        assertEquals(listOf("z"), store.queue.map { it.song.videoId })
    }

    @Test
    fun shuffleKeepsTheCurrentSongAndCanBeUndone() = runTest {
        val (store, _) = makeStore()
        store.play(songs(30), startAt = 3)
        val before = store.queue.map { it.song.videoId }
        store.toggleShuffle()
        assertTrue(store.isShuffled)
        assertEquals("v3", store.current?.videoId)
        assertEquals(before.take(4), store.queue.map { it.song.videoId }.take(4))
        assertEquals(before.toSet(), store.queue.map { it.song.videoId }.toSet())
        assertNotEquals(before, store.queue.map { it.song.videoId })
        store.toggleShuffle()
        assertFalse(store.isShuffled)
        assertEquals(before, store.queue.map { it.song.videoId })
    }

    @Test
    fun songsFollowOnByThemselves() = runTest {
        val (store, _) = makeStore()
        val short = (0 until 2).map { Song(videoId = "s$it", title = "S$it", duration = 0.25) }
        store.play(short, startAt = 0)
        assertTrue(eventually { store.current?.videoId == "s1" })
    }

    @Test
    fun aRadioCarriesOnPastTheEndOfAList() = runTest {
        val (store, _) = makeStore()
        val short = listOf(Song(videoId = "only", title = "Only", duration = 0.2))
        store.play(short, startAt = 0, source = QueueSource(QueueSource.Kind.ALBUM, "Album", "A"))
        assertTrue(eventually { store.current?.videoId == "only-r1" })
        assertTrue(store.queue.size > 1)
    }

    @Test
    fun likingTheCurrentSongStaysWithThatSong() = runTest {
        val (store, _) = makeStore()
        store.play(songs(3), startAt = 0)
        assertEquals(LikeStatus.INDIFFERENT, store.likeStatus)
        store.setLike(LikeStatus.LIKE)
        assertEquals(LikeStatus.LIKE, store.likeStatus)
        store.next()
        assertEquals(LikeStatus.INDIFFERENT, store.likeStatus)
        store.previous()
        assertEquals("v0", store.current?.videoId)
        assertEquals(LikeStatus.LIKE, store.likeStatus)
    }

    @Test
    fun reorderingWhileShuffledKeepsTheListenersOrder() = runTest {
        val (store, _) = makeStore()
        store.play(songs(8), startAt = 0)
        store.toggleShuffle()
        store.moveQueue(listOf(7), toOffset = 1)
        val chosen = store.queue.map { it.song.videoId }
        store.toggleShuffle()
        assertFalse(store.isShuffled)
        assertEquals(chosen, store.queue.map { it.song.videoId })
    }

    // Repeat: off, this song forever, this song once more. Nothing wraps from the last song to the first.

    /** One tap on repeat from off: the plain loop icon. The song starts over every time it ends; the next never comes. */
    @Test
    fun oneTapOnRepeatPlaysTheSongForever() = runTest {
        val (store, storage) = makeStoreKeepingStorage()
        val heard = ArrayList<String>()
        store.onListen = { heard += it.videoId }
        store.play(listOf(song("loop", 0.6), song("after", 0.6)))
        assertEquals(RepeatMode.OFF, store.repeatMode)
        store.cycleRepeatMode()
        // Saved as the plain loop icon always was.
        assertEquals("all", storage.getString("player.repeatMode"))
        assertTrue(eventually(8.0) { heard.size >= 4 })
        assertEquals(setOf("loop"), heard.toSet())
        assertEquals("loop", store.current?.videoId)
        assertEquals(RepeatMode.FOREVER, store.repeatMode)
    }

    /**
     * Two taps: the loop with a 1. When the song ends it starts again once, repeat turns itself off for that extra
     * play, and then the next song follows. Nothing wraps round after the last song.
     */
    @Test
    fun twoTapsOnRepeatPlayTheSongOnceMore() = runTest {
        val (store, storage) = makeStoreKeepingStorage()
        store.isAutoplayEnabled = false
        val heard = ArrayList<String>()
        store.onListen = { heard += "${it.videoId} repeat=${store.repeatMode}" }
        store.play(listOf(song("once", 0.6), song("after", 0.6)))
        store.cycleRepeatMode()
        store.cycleRepeatMode()
        assertEquals("one", storage.getString("player.repeatMode"))
        assertTrue(eventually(8.0) { heard.size >= 3 })
        wait(1500)
        assertEquals(listOf("once repeat=ONCE", "once repeat=OFF", "after repeat=OFF"), heard)
        assertEquals("after", store.current?.videoId)
        assertEquals(RepeatMode.OFF, store.repeatMode)
        assertEquals("off", storage.getString("player.repeatMode"))
    }

    /** Three taps: off again, and songs follow on as usual. */
    @Test
    fun threeTapsTurnRepeatOff() = runTest {
        val (store, storage) = makeStoreKeepingStorage()
        store.isAutoplayEnabled = false
        val heard = ArrayList<String>()
        store.onListen = { heard += it.videoId }
        repeat(3) { store.cycleRepeatMode() }
        assertEquals(RepeatMode.OFF, store.repeatMode)
        assertEquals("off", storage.getString("player.repeatMode"))
        store.play(listOf(song("a", 0.5), song("b", 0.5)))
        assertTrue(eventually(6.0) { heard == listOf("a", "b") })
    }

    /** No mode repeats the whole list: at its last song there is no next one, and Next does not go back to the first. */
    @Test
    fun nothingWrapsToTheFirstSong() = runTest {
        for (mode in RepeatMode.entries) {
            val (store, _) = makeStoreKeepingStorage()
            store.isAutoplayEnabled = false
            store.setRepeatMode(mode)
            store.play(songs(3), startAt = 2)
            assertFalse(store.hasNext, "repeat $mode")
            store.next()
            runCurrent()
            assertEquals("v2", store.current?.videoId, "repeat $mode")
        }
    }

    /**
     * A phone that saved the plain loop icon ("all") keeps it, now meaning this song forever; one that saved the loop
     * with a 1 ("one") keeps that, now meaning once more.
     */
    @Test
    fun theSavedSettingKeepsItsIcon() = runTest {
        val time = virtualClock()
        val storage = InMemoryKeyValueStore()
        fun engine() = SimulatedEngine(backgroundScope, time).apply { loadDelay = 5.milliseconds }
        storage.putString("player.repeatMode", "all")
        val forever = PlayerStore(StubAPI(), engine(), storage, backgroundScope, time)
        val heard = ArrayList<String>()
        forever.onListen = { heard += it.videoId }
        forever.play(listOf(song("loop", 0.5), song("after", 0.5)))
        assertTrue(eventually(8.0) { heard.size >= 3 })
        assertEquals(setOf("loop"), heard.toSet())
        forever.stop()

        storage.putString("player.repeatMode", "one")
        val once = PlayerStore(StubAPI(), engine(), storage, backgroundScope, time)
        once.isAutoplayEnabled = false
        val heardOnce = ArrayList<String>()
        once.onListen = { heardOnce += it.videoId }
        once.play(listOf(song("once", 0.5), song("after", 0.5)))
        assertTrue(eventually(8.0) { heardOnce.size >= 3 })
        assertEquals(listOf("once", "once", "after"), heardOnce)
    }

    // Shuffle: the listener's setting. Up next from the service keeps the service's order (AGENTS.md, rule 8).

    /**
     * Starting another list (a tap on one of its songs) keeps shuffle on. The chosen song plays first, every other song
     * of the list follows in random order, and shuffle off puts the list's order back.
     */
    @Test
    fun shuffleStaysOnWhenAnotherListStarts() = runTest {
        val (store, _) = makeStore()
        store.play(songs(5), startAt = 0)
        store.toggleShuffle()
        val list = (0 until 30).map { song("w$it", 100.0) }
        store.play(list, startAt = 4, source = QueueSource(QueueSource.Kind.PLAYLIST, "Playlist", "W"))
        val inOrder = list.map { it.videoId }.filter { it != "w4" }
        assertTrue(store.isShuffled)
        assertEquals("w4", store.current?.videoId)
        assertEquals(inOrder.toSet(), store.upNext.map { it.song.videoId }.toSet())
        assertNotEquals(inOrder, store.upNext.map { it.song.videoId })
        store.toggleShuffle()
        assertFalse(store.isShuffled)
        assertEquals("w4", store.current?.videoId)
        assertEquals(inOrder, store.upNext.map { it.song.videoId })
    }

    /** Shuffle switched on before a tapped song's radio arrives: the radio still comes in the order the service gave. */
    @Test
    fun aRadioArrivingAfterShuffleIsOnKeepsTheServicesOrder() = runTest {
        val api = StubAPI().apply { radioLength = 30 }
        val (store, _) = makeStore(api)
        store.play(song("abc", 200.0))
        store.toggleShuffle()
        assertTrue(eventually { store.queue.size == 31 })
        val radio = (1..30).map { "abc-r$it" }
        assertTrue(store.isShuffled)
        assertEquals("abc", store.current?.videoId)
        assertEquals(radio, store.upNext.map { it.song.videoId })
        store.toggleShuffle()
        assertEquals(radio, store.upNext.map { it.song.videoId })
    }

    /** More of a radio, fetched while shuffled, joins in the order the service gave, and stays so when shuffle goes off. */
    @Test
    fun moreOfARadioWhileShuffledKeepsTheServicesOrder() = runTest {
        val api = StubAPI().apply { moreLength = 30 }
        val (store, _) = makeStore(api)
        store.play(song("abc", 200.0))
        assertTrue(eventually { store.queue.size == 6 })
        store.toggleShuffle()
        // Near the end of the queue, more of the radio is asked for.
        store.jump(store.queue[4].id)
        assertTrue(eventually { store.queue.size == 36 })
        val more = (1..30).map { "more-abc-$it" }
        assertEquals(more, store.queue.takeLast(30).map { it.song.videoId })
        store.toggleShuffle()
        assertEquals(more, store.queue.takeLast(30).map { it.song.videoId })
    }

    /** The autoplay radio after a list ends, with shuffle on, joins in the order the service gave. */
    @Test
    fun theAutoplayRadioAfterAListKeepsTheServicesOrderWhileShuffled() = runTest {
        val api = StubAPI().apply { radioLength = 30 }
        val (store, _) = makeStore(api)
        store.play(listOf(song("only", 0.2)), startAt = 0, source = QueueSource(QueueSource.Kind.ALBUM, "Album", "A"), shuffled = true)
        assertTrue(store.isShuffled)
        assertTrue(eventually { store.queue.size == 31 })
        assertEquals(listOf("only") + (1..30).map { "only-r$it" }, store.queue.map { it.song.videoId })
    }

    /** A song added by hand keeps its place when shuffle goes off, ahead of songs that arrived later. */
    @Test
    fun songsAddedByHandKeepTheirPlaceWhenShuffleGoesOff() = runTest {
        val (store, _) = makeStore()
        store.play(song("abc", 200.0))
        assertTrue(eventually { store.queue.size == 6 })
        store.toggleShuffle()
        store.playNext(listOf(song("X", 100.0)))
        store.toggleShuffle()
        assertEquals("X", store.upNext.first().song.videoId)
    }

    @Test
    fun aSongAddedToTheQueueStaysBeforeLaterArrivals() = runTest {
        val (store, _) = makeStore()
        store.play(song("abc", 200.0))
        assertTrue(eventually { store.queue.size == 6 })
        store.toggleShuffle()
        store.addToQueue(listOf(song("Y", 100.0)))
        store.jump(store.queue[4].id)
        assertTrue(eventually { store.queue.size == 10 })
        store.toggleShuffle()
        assertEquals(listOf("Y", "more-abc-1", "more-abc-2", "more-abc-3"), store.queue.takeLast(4).map { it.song.videoId })
    }

    /** The artist's Shuffle button plays an endpoint with shuffle on. */
    @Test
    fun playingAnEndpointShuffledTurnsShuffleOn() = runTest {
        val (store, _) = makeStore()
        store.play(WatchEndpoint(videoId = "abc"), shuffled = true)
        assertTrue(eventually { store.queue.size == 6 })
        assertTrue(store.isShuffled)
    }

    /** A queue the service returns for an endpoint plays in the service's order with shuffle on, and stays so. */
    @Test
    fun anEndpointQueueKeepsTheServicesOrderWhileShuffleIsOn() = runTest {
        val api = StubAPI().apply { radioLength = 30 }
        val (store, _) = makeStore(api)
        store.toggleShuffle()
        assertTrue(store.isShuffled)
        store.play(WatchEndpoint(videoId = "abc"))
        assertTrue(eventually { store.queue.size == 31 })
        val order = listOf("abc") + (1..30).map { "abc-r$it" }
        assertTrue(store.isShuffled)
        assertEquals(order, store.queue.map { it.song.videoId })
        store.toggleShuffle()
        assertFalse(store.isShuffled)
        assertEquals(order, store.queue.map { it.song.videoId })
    }

    /** The artist's Shuffle button asks the service for its own shuffled mix: shuffle lights, the order is kept. */
    @Test
    fun anEndpointPlayedShuffledKeepsTheServicesOrder() = runTest {
        val api = StubAPI().apply { radioLength = 30 }
        val (store, _) = makeStore(api)
        store.play(WatchEndpoint(videoId = "abc"), shuffled = true)
        assertTrue(eventually { store.queue.size == 31 })
        val order = listOf("abc") + (1..30).map { "abc-r$it" }
        assertTrue(store.isShuffled)
        assertEquals(order, store.queue.map { it.song.videoId })
        store.toggleShuffle()
        assertEquals(order, store.queue.map { it.song.videoId })
    }

    /**
     * A list's own Shuffle button: the player shows shuffle on, and shuffle off puts the list's order back. Its Play
     * button plays the list in order, with shuffle off.
     */
    @Test
    fun aListsShuffleButtonTurnsShuffleOn() = runTest {
        val (store, _) = makeStore()
        val list = (0 until 30).map { song("w$it", 100.0) }
        val source = QueueSource(QueueSource.Kind.ALBUM, "Album", "W")
        // What the album, playlist, "My Top 100" and downloads screens do for their Shuffle button.
        store.play(list, startAt = list.indices.random(), source = source, shuffled = true)
        assertTrue(store.isShuffled)
        val first = store.current!!.videoId
        val others = list.map { it.videoId }.filter { it != first }
        assertEquals(others.toSet(), store.upNext.map { it.song.videoId }.toSet())
        store.toggleShuffle()
        assertEquals(first, store.current?.videoId)
        assertEquals(others, store.upNext.map { it.song.videoId })

        store.toggleShuffle()
        store.play(list, startAt = 0, source = source, shuffled = false)
        assertFalse(store.isShuffled)
        assertEquals(list.drop(1).map { it.videoId }, store.upNext.map { it.song.videoId })
    }

    /** Like repeat, shuffle is still on after the app is opened again. */
    @Test
    fun shuffleIsRememberedLikeRepeat() = runTest {
        val (store, storage) = makeStoreKeepingStorage()
        store.play(songs(5), startAt = 0)
        store.toggleShuffle()
        store.setRepeatMode(RepeatMode.FOREVER)
        val time = virtualClock()
        val reopened = PlayerStore(StubAPI(), SimulatedEngine(backgroundScope, time), storage, backgroundScope, time)
        assertEquals(RepeatMode.FOREVER, reopened.repeatMode)
        assertTrue(reopened.isShuffled)
    }

    @Test
    fun anUnplayableSongInTheQueueIsPassedOver() = runTest {
        val (store, engine) = makeStore()
        engine.unplayable = setOf("v1")
        val short = (0 until 3).map { Song(videoId = "v$it", title = "T$it", duration = 0.2) }
        store.play(short, startAt = 0)
        // v0 plays to its end, v1 fails and is passed over, v2 plays.
        assertTrue(eventually(5.0) { store.current?.videoId == "v2" && store.status == PlaybackStatus.Playing })
    }

    @Test
    fun anUnplayableSongTheListenerPickedShowsItsFailure() = runTest {
        val (store, engine) = makeStore()
        engine.unplayable = setOf("v1")
        store.play(songs(3), startAt = 1)
        assertTrue(eventually { store.status.isFailure })
        wait(1500)
        assertEquals("v1", store.current?.videoId)
        assertTrue(store.status.isFailure)
        // Trying again once it can be played works.
        engine.unplayable = emptySet()
        store.retry()
        assertTrue(eventually { store.status == PlaybackStatus.Playing })
    }

    @Test
    fun aRunOfUnplayableSongsStopsThePassingOver() = runTest {
        val (store, engine) = makeStore()
        engine.unplayable = setOf("v1", "v2", "v3", "v4", "v5")
        store.play(songs(8), startAt = 0)
        store.next()
        // Passed over v1 and v2; on the third failure in a row it stays put (most likely the network is down).
        assertTrue(eventually(6.0) { store.current?.videoId == "v3" && store.status.isFailure })
        wait(1600)
        assertEquals("v3", store.current?.videoId)
    }

    @Test
    fun sleepTimerAtEndOfSongPauses() = runTest {
        val (store, _) = makeStore()
        val short = (0 until 2).map { Song(videoId = "s$it", title = "S$it", duration = 0.25) }
        store.play(short, startAt = 0)
        store.setSleepTimer(SleepTimer.EndOfSong)
        assertTrue(eventually { store.status == PlaybackStatus.Paused && store.sleepTimer == null })
        assertNull(store.sleepTimer)
    }

    // Tests of my own: parts of the Swift store that its own tests do not reach.

    @Test
    fun anUnplayableSongThatTheQueueMovesOnToIsPassedOverAfterAPause() = runTest {
        val (store, engine) = makeStore()
        engine.unplayable = setOf("v1")
        store.play(songs(3), startAt = 0)
        assertTrue(eventually { store.status == PlaybackStatus.Playing })
        store.next()
        assertTrue(eventually { store.status.isFailure })
        assertEquals("v1", store.current?.videoId)
        // The failure is on show for a moment (1.2 seconds) before the queue moves on.
        wait(1000)
        assertEquals("v1", store.current?.videoId)
        assertTrue(eventually { store.current?.videoId == "v2" && store.status == PlaybackStatus.Playing })
    }

    @Test
    fun theSleepTimerAtAMomentPausesThen() = runTest {
        val (store, _) = makeStore()
        store.play(songs(3), startAt = 0)
        assertTrue(eventually { store.status == PlaybackStatus.Playing })
        store.setSleepTimer(SleepTimer.At(virtualClock().nowMillis() + 30_000))
        wait(29_000)
        assertEquals(PlaybackStatus.Playing, store.status)
        wait(1_100)
        assertEquals(PlaybackStatus.Paused, store.status)
        assertNull(store.sleepTimer)
        // A timer that was cancelled does not fire.
        store.resume()
        store.setSleepTimer(SleepTimer.At(virtualClock().nowMillis() + 5_000))
        store.setSleepTimer(null)
        wait(10_000)
        assertEquals(PlaybackStatus.Playing, store.status)
    }

    @Test
    fun theClockFollowsTheEngineAndPlayAtTheEndStartsAgain() = runTest {
        val (store, _) = makeStore()
        store.play(listOf(Song(videoId = "a", title = "A", duration = 10.0)), startAt = 0)
        assertTrue(eventually { store.status == PlaybackStatus.Playing })
        wait(4_000)
        assertTrue(store.clock.position in 3.5..4.5, "position was ${store.clock.position}")
        assertEquals(10.0, store.clock.duration)
        assertTrue(store.clock.progress in 0.3..0.5)
        store.pause()
        store.seek(10.0)
        assertEquals(0.0, store.clock.remaining)
        store.resume()
        assertTrue(store.clock.position < 1.0)
    }

    @Test
    fun repeatModeAndAutoplayAreRemembered() = runTest {
        val storage = InMemoryKeyValueStore()
        val time = virtualClock()
        val first = PlayerStore(StubAPI(), SimulatedEngine(backgroundScope, time), storage, backgroundScope, time)
        first.cycleRepeatMode()
        assertEquals(RepeatMode.FOREVER, first.repeatMode)
        first.cycleRepeatMode()
        first.isAutoplayEnabled = false
        val second = PlayerStore(StubAPI(), SimulatedEngine(backgroundScope, time), storage, backgroundScope, time)
        assertEquals(RepeatMode.ONCE, second.repeatMode)
        assertFalse(second.isAutoplayEnabled)
        second.cycleRepeatMode()
        assertEquals(RepeatMode.OFF, second.repeatMode)
    }

    @Test
    fun aRefusedRatingIsPutBack() = runTest {
        val api = object : StubMusicAPI() {
            override suspend fun rate(videoId: String, status: LikeStatus) = throw io.github.boomboom.models.MusicAPIError.Unauthorized
        }
        val time = virtualClock()
        val store = PlayerStore(api, SimulatedEngine(backgroundScope, time), InMemoryKeyValueStore(), backgroundScope, time)
        store.play(songs(2), startAt = 0)
        store.setLike(LikeStatus.LIKE)
        assertEquals(LikeStatus.LIKE, store.likeStatus)
        runCurrent()
        assertEquals(LikeStatus.INDIFFERENT, store.likeStatus)
    }

    @Test
    fun playingAnEndpointReplacesTheQueueAndAFailureOnAnEmptyQueueIsShown() = runTest {
        val (store, _) = makeStore()
        store.play(WatchEndpoint(videoId = "e"), source = QueueSource(QueueSource.Kind.OTHER, "Radio", "E"))
        assertTrue(store.isLoadingQueue)
        assertTrue(eventually { store.status == PlaybackStatus.Playing })
        assertEquals("e", store.current?.videoId)
        assertEquals(6, store.queue.size)
        assertFalse(store.isLoadingQueue)

        val failing = object : StubMusicAPI() {
            override suspend fun watchQueue(endpoint: WatchEndpoint): WatchQueue =
                throw io.github.boomboom.models.MusicAPIError.Network("down")
        }
        val time = virtualClock()
        val empty = PlayerStore(failing, SimulatedEngine(backgroundScope, time), InMemoryKeyValueStore(), backgroundScope, time)
        empty.play(WatchEndpoint(videoId = "e"))
        runCurrent()
        assertEquals(PlaybackStatus.Failed("Couldn't load this. Check your connection."), empty.status)
        // Pressing play on a failure tries again.
        assertTrue(empty.state.value.status.isFailure)
    }

    @Test
    fun aSeededShuffleIsRepeatable() = runTest {
        val time = virtualClock()
        fun shuffled(seed: Int): List<String> {
            val store = PlayerStore(
                StubAPI(), SimulatedEngine(backgroundScope, time), InMemoryKeyValueStore(), backgroundScope, time,
                Random(seed),
            )
            store.play(songs(20), startAt = 0)
            store.toggleShuffle()
            return store.queue.map { it.song.videoId }
        }
        assertEquals(shuffled(7), shuffled(7))
        assertNotEquals(shuffled(7), shuffled(8))
    }

    @Test
    fun aSlowRequestForAnEarlierQueueDoesNotHoldUpTheNewOnes() = runTest {
        val api = StubAPI().apply { radioLength = 1; held["more-a"] = CompletableDeferred() }
        val (store, _) = makeStore(api)
        store.play(WatchEndpoint(videoId = "a"))
        runCurrent()
        store.next()
        runCurrent()
        store.play(WatchEndpoint(videoId = "b"))
        runCurrent()
        store.next()
        runCurrent()
        assertEquals(listOf("b", "b-r1", "more-b-1", "more-b-2", "more-b-3"), store.queue.map { it.song.videoId })
    }

    @Test
    fun songsOfTheOldQueueDoNotJoinTheOneAnEndpointStarted() = runTest {
        val api = StubAPI().apply {
            radioLength = 1
            held["more-a"] = CompletableDeferred()
            held["b"] = CompletableDeferred()
            held["more-b"] = CompletableDeferred()
        }
        val (store, _) = makeStore(api)
        store.play(WatchEndpoint(videoId = "a"))
        runCurrent()
        // The old queue asks for more while the new one is still on its way.
        store.play(WatchEndpoint(videoId = "b"))
        store.next()
        runCurrent()
        api.held.getValue("b").complete(Unit)
        runCurrent()
        assertEquals(listOf("b", "b-r1"), store.queue.map { it.song.videoId })
        api.held.getValue("more-a").complete(Unit)
        runCurrent()
        assertEquals(listOf("b", "b-r1"), store.queue.map { it.song.videoId })
        assertFalse(store.isLoadingQueue)
    }
}

/** An engine whose time moves only when a test moves it, in steps a ticking player would report. */
private class ManualEngine : PlaybackEngine {
    override var delegate: PlaybackEngineDelegate? = null
    override var position = 0.0
    override var duration = 0.0
    override val bufferedFraction: Double get() = 1.0
    private var isPlaying = false

    /** What the player asked of the engine, in order: "load a", "prepare b", "prepare nil". */
    val calls = ArrayList<String>()

    override fun load(song: Song, autoplay: Boolean, startAt: Double) {
        calls += "load ${song.videoId}"
        position = startAt
        duration = song.duration ?: 0.0
        isPlaying = true
        delegate?.engineDidChange(this, EngineState.Playing)
    }

    override fun prepareNext(song: Song?) {
        calls += "prepare ${song?.videoId ?: "nil"}"
    }

    override fun play() {
        isPlaying = true
        delegate?.engineDidChange(this, EngineState.Playing)
    }

    override fun pause() {
        isPlaying = false
        delegate?.engineDidChange(this, EngineState.Paused)
    }

    override fun seek(seconds: Double) {
        position = seconds
    }

    override fun stop() {}

    /** Plays on for [seconds], half a second at a time. */
    fun advance(seconds: Double) {
        var left = seconds
        while (left > 0) {
            val step = minOf(0.5, left)
            position += step
            left -= step
            delegate?.engineDidChange(this, if (isPlaying) EngineState.Playing else EngineState.Paused)
        }
    }
}

@OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
class ListenCountingTests {
    /** [heard] lets the store's thread take its next turn first, which is when a play is reported. */
    private data class Manual(val store: PlayerStore, val engine: ManualEngine, val heard: () -> List<String>)

    private fun TestScope.makeManual(): Manual {
        val engine = ManualEngine()
        val time = virtualClock()
        val store = PlayerStore(StubAPI(), engine, InMemoryKeyValueStore(), backgroundScope, time)
        val heard = ArrayList<String>()
        store.onListen = { heard += it.videoId }
        return Manual(store, engine) {
            runCurrent()
            heard.toList()
        }
    }

    @Test
    fun aSongCountsAfterThirtySecondsOfPlaying() = runTest {
        val (store, engine, heard) = makeManual()
        store.play(listOf(song("long", 200.0)))
        engine.advance(29.0)
        assertTrue(heard().isEmpty())
        engine.advance(1.5)
        assertEquals(listOf("long"), heard())
        engine.advance(100.0)
        assertEquals(listOf("long"), heard())
    }

    @Test
    fun seekingForwardIsNotHearing() = runTest {
        val (store, engine, heard) = makeManual()
        store.play(listOf(song("long", 200.0)))
        engine.advance(10.0)
        store.seek(120.0)
        engine.advance(10.0)
        // A jump the player did not make through the store is not hearing either.
        engine.position += 40
        engine.advance(5.0)
        assertTrue(heard().isEmpty())
        engine.advance(6.0)
        assertEquals(listOf("long"), heard())
    }

    @Test
    fun halfOfAShortSongCounts() = runTest {
        val (store, engine) = makeStore()
        engine.loadDelay = 1.milliseconds
        val heard = ArrayList<String>()
        store.onListen = { heard += it.videoId }
        store.play(listOf(song("short", 1.2)))
        wait(300)
        assertTrue(heard.isEmpty())
        assertTrue(eventually { heard == listOf("short") })
    }

    /** A pause longer than the song needs: nothing counts during it or on resuming, only once enough more has played. */
    @Test
    fun timePausedDoesNotCount() = runTest {
        val (store, engine, heard) = makeManual()
        store.play(listOf(song("short", 2.0)))
        engine.advance(0.5)
        store.pause()
        wait(1500)
        assertTrue(heard().isEmpty())
        store.resume()
        assertTrue(heard().isEmpty())
        engine.advance(0.5)
        assertEquals(listOf("short"), heard())
    }

    /** The engine moves on to the prepared song by itself, with no gap: that song is a new play too. */
    @Test
    fun theSongAfterAGaplessHandOverIsCounted() = runTest {
        val (store, engine, heard) = makeManual()
        store.play(listOf(song("a", 200.0), song("b", 200.0)))
        engine.advance(31.0)
        engine.position = 0.0
        store.engineDidAdvanceToPreparedSong(engine)
        assertEquals("b", store.current?.videoId)
        engine.advance(31.0)
        assertEquals(listOf("a", "b"), heard())
    }

    /**
     * "This song once more": the song after the extra play is prepared during it, so it joins on without a gap and is
     * not loaded afresh.
     */
    @Test
    fun theSongAfterTheExtraPlayOfRepeatOnceIsThePreparedOne() = runTest {
        val (store, engine) = makeManual()
        store.play(listOf(song("a", 200.0), song("b", 200.0)))
        store.cycleRepeatMode()
        store.cycleRepeatMode()
        assertEquals(RepeatMode.ONCE, store.repeatMode)
        engine.calls.clear()
        store.engineDidFinishSong(engine)
        assertEquals(RepeatMode.OFF, store.repeatMode)
        assertEquals("prepare b", engine.calls.last())
        assertTrue("load a" in engine.calls)
        engine.position = 0.0
        store.engineDidAdvanceToPreparedSong(engine)
        assertEquals("b", store.current?.videoId)
        assertFalse("load b" in engine.calls)
    }

    /** A song that ended with nothing after it, played again from its end, is a second play. */
    @Test
    fun playingAFinishedSongAgainCountsAgain() = runTest {
        val (store, engine, heard) = makeManual()
        store.isAutoplayEnabled = false
        store.play(listOf(song("a", 40.0)))
        engine.advance(40.0)
        store.engineDidFinishSong(engine)
        assertTrue(store.status == PlaybackStatus.Paused && heard() == listOf("a"))
        store.resume()
        engine.advance(31.0)
        assertEquals(listOf("a", "a"), heard())
    }

    /** Trying a song again after a failure is the same play: counted once, before or after the failure. */
    @Test
    fun aRetryNeverCountsAPlayTwice() = runTest {
        val (store, engine, heard) = makeManual()
        store.play(listOf(song("a", 200.0)))
        engine.advance(31.0)
        store.engineDidChange(engine, EngineState.Failed("lost"))
        store.retry()
        engine.advance(60.0)
        assertEquals(listOf("a"), heard())

        val other = makeManual()
        other.store.play(listOf(song("b", 200.0)))
        other.engine.advance(10.0)
        other.store.engineDidChange(other.engine, EngineState.Failed("lost"))
        other.store.retry()
        other.engine.advance(31.0)
        assertEquals(listOf("b"), other.heard())
    }

    @Test
    fun aSongOnRepeatCountsEachTimeRound() = runTest {
        val (store, _) = makeStore()
        val heard = ArrayList<String>()
        store.onListen = { heard += it.videoId }
        store.setRepeatMode(RepeatMode.FOREVER)
        store.play(listOf(song("loop", 0.8)))
        assertTrue(eventually(6.0) { heard.size >= 3 })
        assertEquals(setOf("loop"), heard.toSet())
    }

    /** Counted on the next turn of the store's thread, never inside the engine's callback that heard it. */
    @Test
    fun theAppCountsWhatThePlayerHears() = runTest {
        val engine = ManualEngine()
        val time = virtualClock()
        val storage = InMemoryKeyValueStore()
        val api = StubAPI()
        val player = PlayerStore(api, engine, storage, backgroundScope, time)
        val services = AppServices(
            api = api, player = player, equalizer = EqualizerStore(KotlinSoundMath, storage, backgroundScope, time),
            session = SessionStore.preview(api, backgroundScope, null, emptyList()),
            cache = CacheStore(backend = null, storage = storage),
            downloads = DownloadStore(backend = null, storage = storage, scope = backgroundScope, time = time),
        )
        player.play(listOf(song("a", 200.0)))
        engine.advance(31.0)
        assertTrue(services.listening.listens.isEmpty())
        runCurrent()
        assertEquals(listOf("a"), services.listening.listens.map { it.id })
    }
}
