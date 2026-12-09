package io.github.boomboom.logic

import io.github.boomboom.models.Song
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import java.io.File
import java.nio.file.Files
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

private fun song(id: String, title: String? = null, kind: Song.Kind = Song.Kind.SONG, available: Boolean = true) =
    Song(videoId = id, title = title ?: "Song $id", kind = kind, isAvailable = available)

private const val START = 1_800_000_000_000L

/** Seconds after [START]. */
private fun at(seconds: Int) = START + seconds * 1000L

@OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
class ListeningStoreTests {
    /**
     * Downloads with nothing behind them: songs "arrive" at once, so what is on the phone is `items`. Keeping the top
     * list on the phone is switched on, as the listener would, unless [keepsTop] is false.
     */
    private fun TestScope.makeStores(
        storage: KeyValueStore = InMemoryKeyValueStore(),
        file: File? = null,
        keepsTop: Boolean = true,
    ): Pair<ListeningStore, DownloadStore> {
        val downloads = DownloadStore(backend = null, storage = storage, scope = backgroundScope, time = virtualClock())
        return ListeningStore(downloads, storage, file, virtualClock()).apply { keepsTopDownloaded = keepsTop } to downloads
    }

    private fun onPhone(downloads: DownloadStore): Set<String> = downloads.items.map { it.id }.toSet()

    private fun topSongs(downloads: DownloadStore): List<String> =
        downloads.songsOf(ListeningStore.TOP_COLLECTION_ID).map { it.id }

    private fun tempFile(): File = Files.createTempDirectory("boom-listening").toFile().resolve("l.json")

    @Test
    fun rankingIsMostPlayedThenMostRecent() {
        val listens = listOf(
            Listen(song("a"), 2, START),
            Listen(song("b"), 5, START),
            Listen(song("c"), 2, at(60)),
            Listen(song("d", available = false), 9, START),
        )
        assertEquals(listOf("b", "c", "a"), ListeningStore.ranked(listens, emptySet(), emptySet()).map { it.id })
    }

    @Test
    fun theTopListHoldsAtMostAHundred() {
        val listens = (0 until 150).map { Listen(song("s$it"), it, START) }
        val top = ListeningStore.ranked(listens, emptySet(), emptySet())
        assertEquals(ListeningStore.TOP_LIMIT, top.size)
        assertTrue(top.first().id == "s149" && top.last().id == "s50")
    }

    @Test
    fun playsAreCountedAndTheTopIsKeptOnThePhone() = runTest {
        val (store, downloads) = makeStores()
        store.record(song("a"), START)
        store.record(song("b"), at(1))
        store.record(song("a"), at(2))
        store.record(song("ep", kind = Song.Kind.EPISODE), at(3))
        assertEquals(listOf("a", "b"), store.listens.map { it.id })
        assertEquals(listOf(2, 1), store.listens.map { it.plays })
        assertEquals(listOf("a", "b"), store.top.map { it.id })
        val kept = downloads.collections.firstOrNull { it.id == ListeningStore.TOP_COLLECTION_ID }
        assertEquals(listOf("a", "b"), kept?.songIds)
        assertTrue(kept?.kind == DownloadCollection.Kind.PLAYLIST && kept.title == "My Top 100")
        assertEquals(DownloadItem.State.Downloaded, downloads.stateOf("a"))
    }

    /** 100 songs played once, then a new one played twice: the oldest of the once-played falls out. */
    private fun pushOut(store: ListeningStore) {
        for (index in 0 until 100) store.record(song("s$index"), at(index))
        store.record(song("new"), at(200))
        store.record(song("new"), at(201))
    }

    @Test
    fun aSongPushedOutOfTheTopComesOffThePhone() = runTest {
        val (store, downloads) = makeStores()
        pushOut(store)
        assertTrue(store.top.size == 100 && store.top.first().id == "new")
        assertTrue(store.top.none { it.id == "s0" })
        assertTrue("s0" !in onPhone(downloads) && "s1" in onPhone(downloads))
        assertEquals(100, topSongs(downloads).size)
    }

    @Test
    fun aSongPushedOutStaysWhenKeptOnItsOwn() = runTest {
        val (store, downloads) = makeStores()
        downloads.download(song("s0"))
        pushOut(store)
        assertTrue(store.top.none { it.id == "s0" })
        assertTrue("s0" in onPhone(downloads))
    }

    @Test
    fun aSongPushedOutStaysWhenAnotherCollectionHoldsIt() = runTest {
        val (store, downloads) = makeStores()
        downloads.download(
            listOf(song("s0"), song("x")), DownloadCollection(id = "VLPL1", kind = DownloadCollection.Kind.PLAYLIST, title = "Mine"),
        )
        pushOut(store)
        assertTrue("s0" in onPhone(downloads))
        assertEquals(listOf("s0", "x"), downloads.collections.firstOrNull { it.id == "VLPL1" }?.songIds)
    }

    /** Android has no Bengali rule (the owner's decision of 10 December 2026): such a song ranks like any other. */
    @Test
    fun aBengaliSongIsRankedLikeAnyOther() = runTest {
        val (store, downloads) = makeStores()
        val bengali = song("bn", title = "আমার সোনার বাংলা")
        for (second in 0 until 5) store.record(bengali, at(second))
        store.record(song("en", title = "Best BANGLA songs"), at(10))
        assertEquals(listOf("bn", "en"), store.top.map { it.id })
        assertEquals(listOf("bn", "en"), topSongs(downloads))
        assertEquals(setOf("bn", "en"), onPhone(downloads))
    }

    @Test
    fun aSongKeptOutLeavesTheTopAndThePhone() = runTest {
        val (store, downloads) = makeStores()
        store.record(song("a"), START)
        store.record(song("b"), at(1))
        store.keepOut("a")
        assertTrue(store.top.map { it.id } == listOf("b") && store.keptOut == setOf("a"))
        assertFalse("a" in onPhone(downloads))
        // Still counted, still "recently played".
        assertEquals(listOf("b", "a"), store.listens.map { it.id })
        // Downloaded by the listener, it is let back in.
        downloads.download(song("a"))
        assertEquals(listOf("b", "a"), store.top.map { it.id })
    }

    @Test
    fun keepingOutTheOnlyTopSongTakesItOffThePhone() = runTest {
        val (store, downloads) = makeStores()
        store.record(song("a"), START)
        assertEquals(setOf("a"), onPhone(downloads))
        store.keepOut("a")
        assertTrue(onPhone(downloads).isEmpty())
        assertTrue(topSongs(downloads).isEmpty())
    }

    @Test
    fun withKeepingOffARemovedDownloadStaysInTheTopList() = runTest {
        val (store, downloads) = makeStores()
        store.keepsTopDownloaded = false
        downloads.download(song("a"))
        store.record(song("a"), START)
        store.removeDownloads(setOf("a"))
        assertTrue(onPhone(downloads).isEmpty() && store.keptOut.isEmpty() && store.top.map { it.id } == listOf("a"))
    }

    @Test
    fun removingATopSongsDownloadKeepsItOffThePhone() = runTest {
        val (store, downloads) = makeStores()
        downloads.download(song("own"))
        store.record(song("a"), START)
        store.record(song("own"), at(1))
        downloads.download(song("x"))
        store.removeDownloads(setOf("a", "own", "x"))
        assertTrue(onPhone(downloads).isEmpty())
        // The next counted plays bring none of them back.
        store.record(song("a"), at(2))
        store.record(song("own"), at(3))
        store.record(song("b"), at(4))
        assertEquals(setOf("b"), onPhone(downloads))
        // Only songs the top list held are kept out of it.
        assertEquals(setOf("a", "own"), store.keptOut)
        // Downloaded by the listener again, a song is let back in.
        downloads.download(song("a"))
        assertTrue(store.top.any { it.id == "a" })
    }

    @Test
    fun seedingFillsOnlyAnEmptyStoreAndSkipsEpisodes() = runTest {
        val (store, downloads) = makeStores()
        store.seed(listOf(song("x"), song("ep", kind = Song.Kind.EPISODE), song("y"), song("x"), song("z")), START)
        assertTrue(store.listens.map { it.id } == listOf("x", "y", "z") && store.listens.all { it.plays == 1 })
        assertEquals(listOf("x", "y", "z"), store.top.map { it.id })
        assertEquals(listOf("x", "y", "z"), topSongs(downloads))
        store.seed(listOf(song("w")), START)
        assertEquals(listOf("x", "y", "z"), store.listens.map { it.id })

        val (counted, _) = makeStores()
        counted.record(song("a"), START)
        counted.seed(listOf(song("w")), START)
        assertEquals(listOf("a"), counted.listens.map { it.id })
    }

    @Test
    fun theStoreReadsBackWhatItWrote() = runTest {
        val file = tempFile()
        try {
            val (first, _) = makeStores(file = file)
            first.record(song("a"), START)
            first.record(song("a"), at(1))
            first.record(song("b"), at(2))
            first.keepOut("b")

            val (second, downloads) = makeStores(file = file)
            assertTrue(second.listens == first.listens && second.keptOut == setOf("b"))
            assertEquals(listOf("a"), topSongs(downloads))

            file.writeText("not json")
            val (third, _) = makeStores(file = file)
            assertTrue(third.listens.isEmpty() && third.keptOut.isEmpty())
        } finally {
            file.parentFile.deleteRecursively()
        }
    }

    private val lostKept = listOf("a", "d", "c", "b")

    /** The top list keeps four songs, then the counts file becomes unreadable: the store that starts next. */
    private fun TestScope.restartedWithLostCounts(file: File): Pair<ListeningStore, DownloadStore> {
        val storage = InMemoryKeyValueStore()
        val (first, downloads) = makeStores(storage, file)
        first.record(song("a"), START)
        listOf("a", "b", "c", "d").forEachIndexed { index, id -> first.record(song(id), at(index + 1)) }
        assertEquals(lostKept, topSongs(downloads))
        file.writeText("not json")
        return ListeningStore(downloads, storage, file, virtualClock()) to downloads
    }

    @Test
    fun lostCountsLeaveTheKeptSongsOnThePhone() = runTest {
        val file = tempFile()
        try {
            val (restarted, downloads) = restartedWithLostCounts(file)
            // Counted again from what the top list keeps: falling from the first song, the last with 2 plays.
            assertEquals(lostKept, restarted.listens.map { it.id })
            assertEquals(listOf(5, 4, 3, 2), restarted.listens.map { it.plays })
            assertEquals(lostKept, topSongs(downloads))
            assertEquals(lostKept.toSet(), onPhone(downloads))
        } finally {
            file.parentFile.deleteRecursively()
        }
    }

    @Test
    fun aPlayAfterLostCountsTakesNoKeptSongOffThePhone() = runTest {
        val file = tempFile()
        try {
            val (restarted, downloads) = restartedWithLostCounts(file)
            restarted.record(song("new"), at(100))
            assertEquals((lostKept + "new").toSet(), onPhone(downloads))
            assertEquals(1, restarted.listens.firstOrNull { it.id == "new" }?.plays)
            assertEquals((lostKept + "new").toSet(), topSongs(downloads).toSet())
        } finally {
            file.parentFile.deleteRecursively()
        }
    }

    @Test
    fun aFirstPlayAfterLostCountsOnAFullListTakesNoKeptSongOffThePhone() = runTest {
        val file = tempFile()
        try {
            val storage = InMemoryKeyValueStore()
            val (first, downloads) = makeStores(storage, file)
            for (index in 0 until 100) first.record(song("s$index"), at(index))
            val kept = topSongs(downloads)
            assertEquals(100, kept.size)
            file.writeText("not json")
            val restarted = ListeningStore(downloads, storage, file, virtualClock())
            restarted.record(song("new"), at(200))
            assertEquals(kept.toSet(), onPhone(downloads))
            assertEquals(1, restarted.listens.firstOrNull { it.id == "new" }?.plays)
            // The ordinary rule is back: a second play ties the last kept song's two plays and wins on recency.
            restarted.record(song("new"), at(201))
            assertEquals((kept.dropLast(1) + "new").toSet(), onPhone(downloads))
        } finally {
            file.parentFile.deleteRecursively()
        }
    }

    @Test
    fun theFirstDaySeedAfterLostCountsTakesNoKeptSongOffThePhone() = runTest {
        val file = tempFile()
        try {
            val (restarted, downloads) = restartedWithLostCounts(file)
            restarted.seed(listOf(song("h1"), song("h2"), song("b")), at(100))
            assertTrue(onPhone(downloads).containsAll(lostKept))
            assertTrue(topSongs(downloads).containsAll(lostKept))
        } finally {
            file.parentFile.deleteRecursively()
        }
    }

    @Test
    fun turningKeepingOffRemovesTheListAndLeavesSongsKeptOnTheirOwn() = runTest {
        val storage = InMemoryKeyValueStore()
        val (store, downloads) = makeStores(storage)
        assertTrue(store.keepsTopDownloaded)
        downloads.download(song("b"))
        store.record(song("a"), START)
        store.record(song("b"), at(1))
        store.keepsTopDownloaded = false
        assertTrue(downloads.collections.none { it.id == ListeningStore.TOP_COLLECTION_ID })
        assertEquals(setOf("b"), onPhone(downloads))
        assertFalse(ListeningStore(downloads, storage).keepsTopDownloaded)
        store.keepsTopDownloaded = true
        assertEquals(listOf("b", "a"), topSongs(downloads))
    }

    /** Android keeps nothing by itself (the lead's choice of 10 December 2026): a new install counts but downloads nothing. */
    @Test
    fun aFreshInstallKeepsNothingOnThePhoneUntilTheListenerSwitchesItOn() = runTest {
        val storage = InMemoryKeyValueStore()
        val downloads = DownloadStore(backend = null, storage = storage, scope = backgroundScope, time = virtualClock())
        val store = ListeningStore(downloads, storage, time = virtualClock())
        assertFalse(store.keepsTopDownloaded)
        assertFalse(downloads.isMobileDataAllowed)
        store.seed(listOf(song("x"), song("y")), START)
        store.record(song("a"), at(1))
        assertEquals(listOf("a", "x", "y"), store.top.map { it.id })
        assertTrue(downloads.items.isEmpty() && downloads.collections.isEmpty())
        store.keepsTopDownloaded = true
        assertEquals(listOf("a", "x", "y"), topSongs(downloads))
        // The listener's choice wins over the default at the next start.
        assertTrue(ListeningStore(downloads, storage, time = virtualClock()).keepsTopDownloaded)
    }

    @Test
    fun aFailedTopSongIsNotFetchedAgainByEveryPlay() = runTest {
        val folder = Files.createTempDirectory("boom-listening").toFile()
        try {
            val storage = InMemoryKeyValueStore()
            val index = folder.resolve("downloads.json")
            val backend = FakeDownloads()
            val downloads = DownloadStore(backend, storage, backgroundScope, index, virtualClock())
            val store = ListeningStore(downloads, storage, time = virtualClock())
            store.keepsTopDownloaded = true
            store.record(song("a"), START)
            store.record(song("b"), at(1))
            backend.finish("b")
            val full = "There is not enough room on this phone."
            backend.onDownloadEvent?.invoke(DownloadEvent.Failed("a", full))
            backend.started.clear()

            // Plays that change the list fetch only the song new to it; a play, a song kept out and a removed download.
            store.record(song("c"), at(2))
            store.record(song("b"), at(3))
            store.record(song("d"), at(4))
            store.keepOut("d")
            store.record(song("e"), at(5))
            store.removeDownloads(setOf("e"))
            assertEquals(listOf("c", "d", "e"), backend.started)
            assertEquals(DownloadItem.State.Failed(full), downloads.stateOf("a"))
            assertTrue("a" in topSongs(downloads))

            // Asked for by the listener, it is tried again.
            downloads.retryFailed()
            assertEquals("a", backend.started.last())
            backend.onDownloadEvent?.invoke(DownloadEvent.Failed("a", full))
            // Switching keeping off and on tries it again.
            store.keepsTopDownloaded = false
            backend.started.clear()
            store.keepsTopDownloaded = true
            assertTrue("a" in backend.started)
            backend.onDownloadEvent?.invoke(DownloadEvent.Failed("a", full))
            downloads.saveNow()

            // So does the next start of the app, once.
            val later = FakeDownloads()
            val reopened = DownloadStore(later, storage, backgroundScope, index, virtualClock())
            assertEquals(DownloadItem.State.Failed(full), reopened.stateOf("a"))
            val again = ListeningStore(reopened, storage, time = virtualClock())
            assertTrue("a" in later.started)
            later.onDownloadEvent?.invoke(DownloadEvent.Failed("a", full))
            later.started.clear()
            again.record(song("f"), at(6))
            assertEquals(listOf("f"), later.started)
        } finally {
            folder.deleteRecursively()
        }
    }

    @Test
    fun theCountsStayBounded() = runTest {
        val (store, _) = makeStores()
        store.keepsTopDownloaded = false
        store.record(song("loved"), START)
        store.record(song("loved"), START)
        for (index in 0 until 2000) store.record(song("o$index"), at(index + 1))
        assertEquals(2000, store.listens.size)
        assertTrue(store.listens.any { it.id == "loved" })
        assertTrue(store.listens.none { it.id == "o0" } && store.listens.first().id == "o1999")
    }
}
