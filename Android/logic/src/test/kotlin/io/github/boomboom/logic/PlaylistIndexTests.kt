package io.github.boomboom.logic

import io.github.boomboom.models.BrowsePage
import io.github.boomboom.models.LibrarySection
import io.github.boomboom.models.MusicAPIError
import io.github.boomboom.models.MusicItem
import io.github.boomboom.models.PlaylistItem
import io.github.boomboom.models.PlaylistPage
import io.github.boomboom.models.Shelf
import io.github.boomboom.models.Song
import io.github.boomboom.models.SongsContinuation
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.runTest
import java.nio.file.Files
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/** A library of playlists, each served in pages; everything else is out of scope for these tests. */
private class LibraryAPI : StubMusicAPI() {
    /** Playlist id to its pages of song ids. A playlist not listed here fails to load. */
    var playlists: MutableMap<String, List<List<String>>> = mutableMapOf()

    /** What the library lists, in order (defaults to every playlist). */
    var listed: List<String>? = null
    var readOnly: Set<String> = emptySet()
    var libraryError: MusicAPIError? = null
    var failingPlaylist: String? = null

    /** How [failingPlaylist] fails. */
    var playlistError: MusicAPIError = MusicAPIError.Network("down")

    /** What the library's second page lists, when it has one. */
    var secondPage: List<String>? = null

    /** When true, the second page points on to itself, as a library whose pages never end. */
    var loopingLibrary = false

    /** How long the library read takes (virtual time), so two refreshes can overlap. */
    var libraryDelayMillis = 0L

    override suspend fun library(section: LibrarySection): BrowsePage {
        val error = libraryError
        val ids = listed ?: playlists.keys.sorted()
        val second = secondPage
        delay(libraryDelayMillis)
        if (error != null) throw error
        return BrowsePage(shelves = listOf(shelf(ids)), continuation = if (second == null) null else "library#2")
    }

    override suspend fun browseContinuation(token: String): BrowsePage {
        val second = secondPage
        if (token != "library#2" || second == null) throw MusicAPIError.Unreadable("no page")
        return BrowsePage(shelves = listOf(shelf(second)), continuation = if (loopingLibrary) token else null)
    }

    private fun shelf(ids: List<String>) = Shelf(
        id = "playlists", title = "Playlists", layout = Shelf.Layout.LIST,
        items = ids.map { MusicItem.OfPlaylist(PlaylistItem(id = it, title = it)) },
    )

    override suspend fun playlist(id: String): PlaylistPage {
        if (id == failingPlaylist) throw playlistError
        val pages = playlists[id] ?: throw MusicAPIError.Network("down")
        return PlaylistPage(
            playlist = PlaylistItem(id = id, title = id), tracks = songs(pages[0]),
            continuation = if (pages.size > 1) "$id#1" else null, isEditable = id !in readOnly,
        )
    }

    override suspend fun playlistContinuation(token: String): SongsContinuation {
        val (id, number) = token.split("#")
        val pages = playlists[id] ?: throw MusicAPIError.Unreadable("")
        val index = number.toInt()
        return SongsContinuation(songs(pages[index]), if (index + 1 < pages.size) "$id#${index + 1}" else null)
    }

    private fun songs(ids: List<String>) = ids.map { Song(videoId = it, title = it) }
}

@OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
class PlaylistIndexTests {
    private val api = LibraryAPI()

    @Test
    fun onlyTheListenersOwnPlaylistsAreIndexed() = runTest {
        api.playlists = mutableMapOf("PLmine" to listOf(listOf("a")), "PLtheirs" to listOf(listOf("b")), "LM" to listOf(listOf("c")), "RDmix" to listOf(listOf("d")))
        api.readOnly = setOf("PLtheirs")
        val index = PlaylistIndex(api)
        index.refresh()
        assertTrue(index.isSaved("a") && index.playlistsHolding("a") == setOf("PLmine"))
        assertTrue(!index.isSaved("b") && !index.isSaved("c") && !index.isSaved("d"))
    }

    @Test
    fun aPlaylistOverSeveralPagesIsReadToTheEnd() = runTest {
        api.playlists = mutableMapOf("PLlong" to listOf(listOf("a"), listOf("b"), listOf("c")), "PLshort" to listOf(listOf("c")))
        val index = PlaylistIndex(api)
        index.refresh()
        assertTrue(index.isSaved("a") && index.isSaved("b"))
        assertEquals(setOf("PLlong", "PLshort"), index.playlistsHolding("c"))
    }

    @Test
    fun aLibraryThatCannotBeListedKeepsWhatWasKnown() = runTest {
        api.playlists = mutableMapOf("PL1" to listOf(listOf("a")))
        val index = PlaylistIndex(api)
        index.refresh()
        api.playlists = mutableMapOf("PL1" to listOf(listOf("x")))
        api.libraryError = MusicAPIError.Network("down")
        index.refresh()
        assertTrue(index.isSaved("a") && !index.isSaved("x"))
    }

    @Test
    fun everyPageOfTheLibraryIsRead() = runTest {
        api.playlists = mutableMapOf("PL1" to listOf(listOf("a")), "PL2" to listOf(listOf("b")))
        api.listed = listOf("PL1")
        api.secondPage = listOf("PL2")
        val index = PlaylistIndex(api)
        index.refresh()
        assertTrue(index.playlistsHolding("a") == setOf("PL1") && index.playlistsHolding("b") == setOf("PL2"))

        // Pages that never end are not a library read in full: what was known stays.
        api.playlists = mutableMapOf("PL1" to listOf(listOf("x")), "PL2" to listOf(listOf("y")))
        api.loopingLibrary = true
        index.refresh()
        assertTrue(index.isSaved("a") && index.isSaved("b") && !index.isSaved("x"))
    }

    @Test
    fun anUnreadablePlaylistKeepsWhatWasKnownOfItAlone() = runTest {
        api.playlists = mutableMapOf(
            "PL1" to listOf(listOf("a")), "PL2" to listOf(listOf("b", "shared")), "PL3" to listOf(listOf("c", "shared")),
        )
        val index = PlaylistIndex(api)
        index.refresh()

        api.playlists = mutableMapOf("PL1" to listOf(listOf("x")), "PL2" to listOf(listOf("y")), "PL3" to listOf(listOf("z")))
        api.failingPlaylist = "PL2"
        index.refresh()
        assertTrue(index.playlistsHolding("x") == setOf("PL1") && index.playlistsHolding("z") == setOf("PL3"))
        assertTrue(!index.isSaved("a") && !index.isSaved("c"))
        // PL2 keeps its earlier songs, and only its own mark on them.
        assertTrue(index.playlistsHolding("b") == setOf("PL2") && index.playlistsHolding("shared") == setOf("PL2"))
        assertFalse(index.isSaved("y"))

        // A playlist never read before that cannot be read now adds nothing, and the rest is read as usual.
        api.failingPlaylist = "PL4"
        api.listed = listOf("PL1", "PL2", "PL3", "PL4")
        index.refresh()
        assertTrue(index.playlistsHolding("y") == setOf("PL2") && !index.isSaved("b") && !index.isSaved("shared"))
        assertTrue(index.playlistsHolding("x") == setOf("PL1") && index.playlistsHolding("z") == setOf("PL3"))
    }

    @Test
    fun signedOutEmptiesIt() = runTest {
        api.playlists = mutableMapOf("PL1" to listOf(listOf("a")))
        val index = PlaylistIndex(api)
        index.refresh()
        api.libraryError = MusicAPIError.SignedOut
        index.refresh()
        assertFalse(index.isSaved("a"))

        // Signed out while reading one playlist is the whole account, not that playlist.
        api.libraryError = null
        index.refresh()
        assertTrue(index.isSaved("a"))
        api.failingPlaylist = "PL1"
        api.playlistError = MusicAPIError.SignedOut
        index.refresh()
        assertFalse(index.isSaved("a"))
    }

    @Test
    fun noteAddedMarksAtOnceAndSurvivesARefreshThatMissedIt() = runTest {
        api.playlists = mutableMapOf("PL1" to listOf(listOf("a")))
        val index = PlaylistIndex(api)
        index.noteAdded(listOf("b", "c"), "VLPL1")
        assertTrue(index.playlistsHolding("b") == setOf("PL1") && index.isSaved("c"))

        // An add made while a refresh is reading may be missing from what it read.
        api.libraryDelayMillis = 100
        val refreshing = launch { index.refresh() }
        wait(20)
        index.noteAdded(listOf("d"), "PL1")
        refreshing.join()
        assertTrue(index.isSaved("a") && index.isSaved("d"))
        assertFalse(index.isSaved("b"))
    }

    @Test
    fun clearForgetsEverythingAndARefreshFromBeforeItIsDropped() = runTest {
        api.playlists = mutableMapOf("PL1" to listOf(listOf("a")))
        val index = PlaylistIndex(api)
        index.refresh()
        index.clear()
        assertFalse(index.isSaved("a"))

        api.libraryDelayMillis = 100
        val old = launch { index.refresh() }
        wait(20)
        index.clear()
        old.join()
        assertFalse(index.isSaved("a"))
    }

    @Test
    fun twoRefreshesAtOnceKeepTheLaterOne() = runTest {
        api.playlists = mutableMapOf("PL1" to listOf(listOf("old")))
        api.libraryDelayMillis = 150
        val index = PlaylistIndex(api)
        val first = launch { index.refresh() }
        wait(20)
        api.listed = listOf("PL2")
        api.playlists["PL2"] = listOf(listOf("new"))
        api.libraryDelayMillis = 0
        index.refresh()
        first.join()
        assertTrue(index.isSaved("new") && !index.isSaved("old"))
    }

    @Test
    fun theIndexReadsBackWhatItWrote() = runTest {
        val file = Files.createTempDirectory("boom-playlists").toFile().resolve("p.json")
        try {
            api.playlists = mutableMapOf("PL1" to listOf(listOf("a")))
            val first = PlaylistIndex(api, file)
            first.refresh()
            first.noteAdded(listOf("b"), "PL2")

            val second = PlaylistIndex(api, file)
            assertTrue(second.playlistsHolding("a") == setOf("PL1") && second.playlistsHolding("b") == setOf("PL2"))

            file.writeText("not json")
            assertFalse(PlaylistIndex(api, file).isSaved("a"))
        } finally {
            file.parentFile.deleteRecursively()
        }
    }

    @Test
    fun theVLFormOfAPlaylistMatches() = runTest {
        // The library hands out the "VL" form; the playlist is read and kept by its plain id.
        api.listed = listOf("VLPL1")
        api.playlists = mutableMapOf("PL1" to listOf(listOf("a")))
        val index = PlaylistIndex(api)
        index.refresh()
        assertEquals(setOf("PL1"), index.playlistsHolding("a"))
        index.noteAdded(listOf("b"), "VLPL1")
        index.noteAdded(listOf("b"), "PL1")
        assertEquals(setOf("PL1"), index.playlistsHolding("b"))
    }
}
