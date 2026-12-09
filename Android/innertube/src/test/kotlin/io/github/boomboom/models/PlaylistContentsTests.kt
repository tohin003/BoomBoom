package io.github.boomboom.models

import kotlinx.coroutines.runBlocking
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

/** A `MusicAPI` that serves one playlist in pages; everything else is out of scope for these tests. */
private class PagedPlaylistAPI(
    val first: PlaylistPage,
    val pages: Map<String, SongsContinuation> = emptyMap(),
    val failOn: String? = null,
) : MusicAPI {
    /** Every `addToPlaylist` call's video ids. */
    val sent = ArrayList<List<String>>()

    override suspend fun playlist(id: String) = first
    override suspend fun playlistContinuation(token: String): SongsContinuation {
        if (token == failOn) throw MusicAPIError.Network("down")
        return pages[token] ?: throw MusicAPIError.Unreadable("no page")
    }
    override suspend fun addToPlaylist(id: String, videoIds: List<String>) { sent += videoIds }

    override suspend fun searchSuggestions(input: String): List<SearchSuggestion> = emptyList()
    override suspend fun search(query: String, filter: SearchFilter?) = SearchResults(query = query)
    override suspend fun searchContinuation(token: String): SongsOrItemsContinuation = TODO()
    override suspend fun home(chip: Chip?) = BrowsePage()
    override suspend fun explore() = BrowsePage()
    override suspend fun charts(country: String?) = BrowsePage()
    override suspend fun moodsAndGenres(): List<ChipGroup> = emptyList()
    override suspend fun browse(endpoint: BrowseEndpoint) = BrowsePage()
    override suspend fun browseContinuation(token: String) = BrowsePage()
    override suspend fun album(id: String): AlbumPage = TODO()
    override suspend fun artist(id: String): ArtistPage = TODO()
    override suspend fun watchQueue(endpoint: WatchEndpoint): WatchQueue = TODO()
    override suspend fun watchQueueContinuation(token: String): SongsContinuation = TODO()
    override suspend fun lyrics(browseId: String): Lyrics = TODO()
    override suspend fun related(browseId: String): List<Shelf> = emptyList()
    override suspend fun account(): Account? = null
    override suspend fun library(section: LibrarySection) = BrowsePage()
    override suspend fun likedSongs(): PlaylistPage = TODO()
    override suspend fun history() = BrowsePage()
    override suspend fun rate(videoId: String, status: LikeStatus) {}
    override suspend fun ratePlaylist(id: String, status: LikeStatus) {}
    override suspend fun subscribe(channelId: String, subscribed: Boolean) {}
    override suspend fun sendLibraryFeedback(token: String) {}
    override suspend fun createPlaylist(title: String, description: String, privacy: PlaylistPrivacy, videoIds: List<String>) = ""
    override suspend fun deletePlaylist(id: String) {}
    override suspend fun editPlaylist(id: String, title: String?, description: String?, privacy: PlaylistPrivacy?) {}
    override suspend fun removeFromPlaylist(id: String, songs: List<Song>) {}
}

private fun songs(vararg ids: String) = ids.map { Song(videoId = it, title = it) }
private fun page(tracks: List<Song>, next: String? = null) =
    PlaylistPage(playlist = PlaylistItem(id = "PLx", title = "Mix"), tracks = tracks, continuation = next)

class PlaylistContentsTests {
    @Test
    fun onePage() = runBlocking {
        val api = PagedPlaylistAPI(page(songs("a", "b")))
        assertEquals(setOf("a", "b"), api.videoIdsInPlaylist("PLx"))
    }

    @Test
    fun severalPages() = runBlocking {
        val api = PagedPlaylistAPI(
            page(songs("a"), next = "t1"),
            mapOf("t1" to SongsContinuation(songs("b"), "t2"), "t2" to SongsContinuation(songs("c", "a"), null)),
        )
        assertEquals(setOf("a", "b", "c"), api.videoIdsInPlaylist("PLx"))
    }

    @Test
    fun loopingContinuationThrows() = runBlocking {
        val api = PagedPlaylistAPI(
            page(songs("a"), next = "t1"),
            mapOf("t1" to SongsContinuation(songs("b"), "t2"), "t2" to SongsContinuation(songs("c"), "t1")),
        )
        assertFailsWith<MusicAPIError> { api.videoIdsInPlaylist("PLx") }
        Unit
    }

    @Test
    fun endlessContinuationThrows() = runBlocking {
        // Every page names a new token: the 1000-page bound stops it.
        val endless = object : MusicAPI by PagedPlaylistAPI(page(songs("a"), next = "t0")) {
            override suspend fun playlistContinuation(token: String): SongsContinuation {
                val next = token.drop(1).toInt() + 1
                return SongsContinuation(songs("s$next"), "t$next")
            }
        }
        assertFailsWith<MusicAPIError.Unreadable> { endless.videoIdsInPlaylist("PLx") }
        Unit
    }

    @Test
    fun failedPageThrows() = runBlocking {
        val api = PagedPlaylistAPI(page(songs("a"), next = "t1"), failOn = "t1")
        assertFailsWith<MusicAPIError> { api.videoIdsInPlaylist("PLx") }
        Unit
    }

    @Test
    fun savingSongsAllInThePlaylistSendsNothing() = runBlocking {
        val api = PagedPlaylistAPI(page(songs("a"), next = "t1"), mapOf("t1" to SongsContinuation(songs("b"), null)))
        assertTrue(api.addMissing(listOf("a", "b", "a"), "PLx").isEmpty())
        assertTrue(api.sent.isEmpty())
    }

    @Test
    fun savingSendsOnlyTheMissingSongsEachOnce() = runBlocking {
        val api = PagedPlaylistAPI(page(songs("a"), next = "t1"), mapOf("t1" to SongsContinuation(songs("c"), null)))
        assertEquals(listOf("b", "d"), api.addMissing(listOf("a", "b", "b", "c", "d"), "PLx"))
        assertEquals(listOf(listOf("b", "d")), api.sent)
    }

    @Test
    fun savingToAPlaylistThatCannotBeReadSendsNothing() = runBlocking {
        val api = PagedPlaylistAPI(page(songs("a"), next = "t1"), failOn = "t1")
        assertFailsWith<MusicAPIError> { api.addMissing(listOf("b"), "PLx") }
        assertTrue(api.sent.isEmpty())
    }
}
