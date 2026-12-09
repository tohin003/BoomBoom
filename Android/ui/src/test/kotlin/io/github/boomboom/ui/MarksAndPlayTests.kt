package io.github.boomboom.ui

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.test.assert
import androidx.compose.ui.test.assertContentDescriptionEquals
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import io.github.boomboom.logic.AppServices
import io.github.boomboom.logic.RepeatMode
import io.github.boomboom.models.BrowseEndpoint
import io.github.boomboom.models.MusicItem
import io.github.boomboom.models.PlaylistItem
import io.github.boomboom.models.Shelf
import io.github.boomboom.models.Song
import io.github.boomboom.models.LibrarySection
import io.github.boomboom.ui.browse.BrowseRoute
import io.github.boomboom.ui.browse.BrowseStart
import io.github.boomboom.ui.browse.SaveToPlaylistSheet
import io.github.boomboom.ui.browse.downloads.DownloadSort
import io.github.boomboom.ui.browse.library.ListeningShelves
import io.github.boomboom.ui.design.BoomNavigator
import io.github.boomboom.ui.design.ItemActions
import io.github.boomboom.ui.design.LocalAppScope
import io.github.boomboom.ui.design.LocalAppServices
import io.github.boomboom.ui.preview.PreviewListening
import io.github.boomboom.ui.preview.PreviewMusicAPI
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

private const val ALBUM = "MPREb_harborlights"
private const val SAVED = "In a playlist"
private const val DOWNLOADED = "Downloaded"
private const val HELD = "Already saved here"

private fun albumPage(id: String = ALBUM) = BrowseStart.Page(BrowseEndpoint(id, pageType = BrowseEndpoint.PageType.ALBUM))
private fun playlistPage(id: String) = BrowseStart.Page(BrowseEndpoint(id, pageType = BrowseEndpoint.PageType.PLAYLIST))
private fun artistPage(id: String) = BrowseStart.Page(BrowseEndpoint(id, pageType = BrowseEndpoint.PageType.ARTIST))

/** The listener's own playlists in the canned data, the ones the sheet offers. */
private fun PreviewMusicAPI.myPlaylists(): List<PlaylistItem> = runBlocking { library(LibrarySection.PLAYLISTS) }
    .shelves.flatMap { it.items }.mapNotNull { it.asPlaylist }.filter { it.id.startsWith("PL") }

private fun PreviewMusicAPI.songsIn(playlist: PlaylistItem): List<Song> = runBlocking { playlist(playlist.id) }.tracks.filter { it.isAvailable }

/** The sheet's own tests need only the sheet: the app's locals around it. */
private fun ScreenTest.showSheet(services: AppServices, songs: List<Song>, onDismiss: () -> Unit = {}) {
    compose.setContent {
        CompositionLocalProvider(LocalAppServices provides services, LocalAppScope provides storeScope) {
            SaveToPlaylistSheet(songs, onDismiss)
        }
    }
    compose.waitForIdle()
}

private fun ScreenTest.sheetRow(title: String) = compose.onNode(hasTestTag("saveToPlaylist.row") and hasText(title))

@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = PHONE)
class MarksScreenshots : PlacesTest() {
    private val api = PreviewMusicAPI(delays = false)
    private val tracks get() = api.catalog.tracksByAlbum.getValue(ALBUM)

    /** An album whose first four songs are downloaded, in a playlist, both, and neither. */
    private fun markedServices(): AppServices {
        val services = build(api)
        services.downloads.download(tracks[0])
        services.playlists.noteAdded(listOf(tracks[1].videoId), "PLbb_mine")
        services.downloads.download(tracks[2])
        services.playlists.noteAdded(listOf(tracks[2].videoId), "PLbb_mine")
        return services
    }

    @Test
    fun rowsWithTheDownloadMarkThePlaylistMarkBothAndNeither() {
        showApp(markedServices(), albumPage())
        shot("marks_rows")
    }

    @Test
    fun cardsWithMarks() {
        // Recently played is a shelf of song cards: one downloaded, one in a playlist, one both, the rest neither.
        val services = build(api).also { PreviewListening.seed(it, api.catalog, keepsTop = false) }
        val recent = ListeningShelves.recentlyPlayed(services.listening.listens)!!.items.mapNotNull { it.asSong }
        services.downloads.download(recent[0])
        services.playlists.noteAdded(listOf(recent[1].videoId, recent[2].videoId), "PLbb_mine")
        services.downloads.download(recent[2])
        showApp(services)
        shot("marks_cards")
    }

    @Test
    fun saveToPlaylistWithOnePlaylistHoldingTheSong() {
        val services = build(api)
        showApp(services)
        val song = tracks[0]
        val mine = api.myPlaylists()
        services.playlists.noteAdded(listOf(song.videoId), mine[1].id)
        compose.runOnIdle { controller.open(BrowseEndpoint(ALBUM, pageType = BrowseEndpoint.PageType.ALBUM)) }
        compose.onAllNodesWithTag("row.more")[0].performClick()
        compose.onNodeWithTag("menu.saveToPlaylist").performClick()
        shot("save_to_playlist_held")
    }

    @Test
    fun saveToPlaylistSaysTheSongIsAlreadyThere() {
        val services = build(api)
        val mine = api.myPlaylists()
        showSheet(services, listOf(api.songsIn(mine[0]).first()))
        sheetRow(mine[0].title).performClick()
        shot("save_to_playlist_already_in")
    }
}

@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = PHONE)
class MarksBehaviourTests : PlacesTest() {
    private val api = PreviewMusicAPI(delays = false)
    private val tracks get() = api.catalog.tracksByAlbum.getValue(ALBUM)

    private fun row(title: String) = compose.onNode(hasTestTag("row.song") and hasText(title))

    // The mark on a row

    @Test
    fun aSavedSongsRowShowsTheMarkAndAnUnsavedOneDoesNot() {
        val services = build(api)
        showApp(services, albumPage())
        compose.onAllNodesWithTag("playlist.badge", useUnmergedTree = true).assertCountEquals(0)

        compose.runOnIdle { services.playlists.noteAdded(listOf(tracks[1].videoId), "PLbb_mine") }
        compose.waitForIdle()
        row(tracks[1].title).assert(hasContentDescription(SAVED))
        row(tracks[0].title).assert(!hasContentDescription(SAVED))
        compose.onAllNodesWithTag("playlist.badge", useUnmergedTree = true).assertCountEquals(1)
    }

    @Test
    fun theTwoMarksAreIndependentOfEachOther() {
        val services = build(api)
        services.downloads.download(tracks[0])
        services.playlists.noteAdded(listOf(tracks[1].videoId, tracks[2].videoId), "PLbb_mine")
        services.downloads.download(tracks[2])
        showApp(services, albumPage())
        row(tracks[0].title).assert(hasContentDescription(DOWNLOADED) and !hasContentDescription(SAVED))
        row(tracks[1].title).assert(!hasContentDescription(DOWNLOADED) and hasContentDescription(SAVED))
        row(tracks[2].title).assert(hasContentDescription(DOWNLOADED) and hasContentDescription(SAVED))
        row(tracks[3].title).assert(!hasContentDescription(DOWNLOADED) and !hasContentDescription(SAVED))
    }

    @Test
    fun aSavedSongsCardShowsTheMark() {
        // Home's first song cards are the recently played ones.
        val services = build(api).also { PreviewListening.seed(it, api.catalog) }
        showApp(services)
        compose.onAllNodesWithTag("playlist.badge", useUnmergedTree = true).assertCountEquals(0)
        compose.runOnIdle { services.playlists.noteAdded(api.catalog.songs.map { it.videoId }, "PLbb_mine") }
        compose.waitForIdle()
        compose.onAllNodesWithTag("card.song")[0].assert(hasContentDescription(SAVED))
    }

    // Save to playlist

    @Test
    fun savingToAPlaylistThatHoldsTheSongSendsNothingAndSaysSo() {
        val services = build(api)
        val held = api.myPlaylists()[0]
        val song = api.songsIn(held).first()
        showSheet(services, listOf(song))
        sheetRow(held.title).performClick()
        compose.onNodeWithText("Already in ${held.title}.").assertExists()
        assertEquals(emptyList<Any>(), api.playlistAdds.toList())
        // Still open, and nothing was marked that was not known.
        compose.onNodeWithTag("saveToPlaylist").assertExists()
    }

    @Test
    fun savingSeveralSongsToAPlaylistThatHoldsThemAllSaysSo() {
        val services = build(api)
        val held = api.myPlaylists()[0]
        showSheet(services, api.songsIn(held).take(3))
        sheetRow(held.title).performClick()
        compose.onNodeWithText("All of these are already in ${held.title}.").assertExists()
        assertEquals(emptyList<Any>(), api.playlistAdds.toList())
    }

    @Test
    fun savingTwoSongsWhereOneIsHeldSendsOnlyTheOther() {
        val services = build(api)
        val mine = api.myPlaylists()
        val target = mine[0]
        val inTarget = api.songsIn(target).first()
        val inOther = api.songsIn(mine[1]).first { other -> api.songsIn(target).none { it.videoId == other.videoId } }
        var closed = false
        showSheet(services, listOf(inTarget, inOther)) { closed = true }
        sheetRow(target.title).performClick()
        compose.waitForIdle()
        assertEquals(listOf(target.id to listOf(inOther.videoId)), api.playlistAdds.toList())
        assertTrue(services.playlists.isSaved(inOther.videoId))
        assertTrue(closed)
    }

    @Test
    fun aSongListedTwiceIsSentOnce() {
        val services = build(api)
        val target = api.myPlaylists()[0]
        val outside = api.songsIn(api.myPlaylists()[1]).first { other -> api.songsIn(target).none { it.videoId == other.videoId } }
        showSheet(services, listOf(outside, outside))
        sheetRow(target.title).performClick()
        assertEquals(listOf(target.id to listOf(outside.videoId)), api.playlistAdds.toList())
    }

    @Test
    fun afterASaveTheSongsRowCarriesTheMarkAtOnce() {
        val services = build(api)
        showApp(services, albumPage())
        val song = tracks[2]
        row(song.title).assert(!hasContentDescription(SAVED))
        compose.onAllNodesWithTag("row.more")[2].performClick()
        compose.onNodeWithTag("menu.saveToPlaylist").performClick()
        val target = api.myPlaylists()[0]
        sheetRow(target.title).performClick()
        compose.waitForIdle()
        assertEquals(listOf(target.id to listOf(song.videoId)), api.playlistAdds.toList())
        assertTrue(services.playlists.playlistsHolding(song.videoId).isNotEmpty())
        row(song.title).assert(hasContentDescription(SAVED))
    }

    @Test
    fun aPlaylistThatHoldsTheSongShowsTheCheckMarkAndTheOthersDoNot() {
        val services = build(api)
        val mine = api.myPlaylists()
        val song = tracks[0]
        services.playlists.noteAdded(listOf(song.videoId), mine[1].id)
        showSheet(services, listOf(song))
        sheetRow(mine[1].title).assert(hasContentDescription(HELD))
        sheetRow(mine[0].title).assert(!hasContentDescription(HELD))
        compose.onAllNodesWithTag("saveToPlaylist.held", useUnmergedTree = true).assertCountEquals(1)
    }

    @Test
    fun theCheckMarkNeedsEverySongTheSheetWasOpenedWith() {
        val services = build(api)
        val mine = api.myPlaylists()
        val (a, b) = tracks
        services.playlists.noteAdded(listOf(a.videoId), mine[0].id)
        showSheet(services, listOf(a, b))
        compose.onAllNodesWithTag("saveToPlaylist.held", useUnmergedTree = true).assertCountEquals(0)
        compose.runOnIdle { services.playlists.noteAdded(listOf(b.videoId), mine[0].id) }
        compose.waitForIdle()
        sheetRow(mine[0].title).assert(hasContentDescription(HELD))
    }
}

/** What every Play and Shuffle button does with a list, with the listener's saved shuffle on. */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = PHONE)
class PlayAndShuffleButtonTests : PlacesTest() {
    private val api = PreviewMusicAPI(delays = false)

    private fun AppServices.queue() = player.state.value.queue.map { it.song.videoId }
    private val AppServices.isShuffled get() = player.state.value.isShuffled

    /** The services with the saved shuffle setting on, as the listener may have left it. */
    private fun shuffleOn(): AppServices = build(api).also { it.player.toggleShuffle(); assertTrue(it.isShuffled) }

    private fun assertShuffled(services: AppServices, songs: List<String>) {
        assertTrue("shuffle is lit", services.isShuffled)
        assertEquals(songs.toSet(), services.queue().toSet())
        assertTrue(services.player.state.value.current!!.videoId in songs)
    }

    @Test
    fun anAlbumsPlayStartsInOrderAndItsShuffleShufflesEvenWithShuffleSavedOn() {
        val services = shuffleOn()
        showApp(services, albumPage())
        val expected = api.catalog.tracksByAlbum.getValue(ALBUM).filter { it.isAvailable }.map { it.videoId }
        compose.onNodeWithTag("collection.play").performClick()
        assertEquals(expected, services.queue())
        assertFalse(services.isShuffled)
        assertEquals(0, services.player.currentIndex)

        compose.onNodeWithContentDescription("Shuffle").performClick()
        assertShuffled(services, expected)
    }

    @Test
    fun aPlaylistsPlayStartsInOrderAndItsShuffleShuffles() {
        val services = shuffleOn()
        val playlist = api.myPlaylists()[0]
        showApp(services, playlistPage(playlist.id))
        val expected = runBlocking { api.playlist(playlist.id) }.tracks.filter { it.isAvailable }.map { it.videoId }
        compose.onNodeWithTag("collection.play").performClick()
        assertEquals(expected, services.queue())
        assertFalse(services.isShuffled)

        compose.onNodeWithContentDescription("Shuffle").performClick()
        assertShuffled(services, expected)
    }

    @Test
    fun anArtistsPlayStartsItsTopSongsInOrderAndItsShuffleShuffles() {
        val services = shuffleOn()
        val artist = api.catalog.artists.first()
        showApp(services, artistPage(artist.id))
        val top = runBlocking { api.artist(artist.id) }.shelves.first { it.layout == Shelf.Layout.LIST }
            .items.mapNotNull { it.asSong }.filter { it.isAvailable }.map { it.videoId }
        compose.onNodeWithTag("artist.play").performClick()
        assertEquals(top, services.queue())
        assertFalse(services.isShuffled)

        compose.onNodeWithContentDescription("Shuffle").performClick()
        assertTrue("shuffle is lit", services.isShuffled)
        assertTrue(services.queue().isNotEmpty())
    }

    @Test
    fun theDownloadsPlayStartsInOrderAndItsShuffleShuffles() {
        val services = shuffleOn()
        downloadAlbum(services, api, ALBUM)
        showApp(services, BrowseStart.Downloads)
        val expected = DownloadSort.RECENT.sorted(services.downloads.state.value.items).filter { it.isDownloaded }.map { it.id }
        compose.onNodeWithTag("downloads.play").performClick()
        assertEquals(expected, services.queue())
        assertFalse(services.isShuffled)

        compose.onNodeWithTag("downloads.shuffle").performClick()
        assertShuffled(services, expected)
    }

    @Test
    fun aDownloadedCollectionsPlayStartsInOrderAndItsShuffleShuffles() {
        val services = shuffleOn()
        downloadAlbum(services, api, ALBUM)
        showApp(services, BrowseStart.Downloads)
        compose.runOnIdle { controller.router!!.push(BrowseRoute.DownloadedCollection(ALBUM)) }
        val expected = services.downloads.state.value.songsOf(ALBUM).filter { it.isDownloaded }.map { it.id }
        compose.onNodeWithTag("downloadedCollection.play").performClick()
        assertEquals(expected, services.queue())
        assertFalse(services.isShuffled)

        compose.onNodeWithText("Shuffle").performClick()
        assertShuffled(services, expected)
    }

    @Test
    fun theTopResultsPlayAndShuffleGoThroughTheSameTwoCalls() {
        val services = shuffleOn()
        val album = api.catalog.albums.first { it.id == ALBUM }
        val actions = ItemActions(services, BoomNavigator(), storeScope)
        val expected = api.catalog.tracksByAlbum.getValue(ALBUM).filter { it.isAvailable }.map { it.videoId }
        actions.play(MusicItem.OfAlbum(album))
        assertEquals(expected, services.queue())
        assertFalse(services.isShuffled)

        actions.play(MusicItem.OfAlbum(album), shuffled = true)
        assertShuffled(services, expected)
    }

    @Test
    fun aListShuffledStartsAtARandomSongNotAlwaysTheFirst() {
        val services = build(api)
        val songs = api.catalog.tracksByAlbum.getValue(ALBUM).filter { it.isAvailable }
        val actions = ItemActions(services, BoomNavigator(), storeScope)
        val starts = (1..40).map {
            actions.playList(songs, shuffled = true, source = null)
            services.player.state.value.current!!.videoId
        }.toSet()
        assertNotEquals(1, starts.size)
    }
}

/** The repeat button in the full player. */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = PHONE)
class RepeatButtonTests : PlayerTest() {
    private val api = PreviewMusicAPI(delays = false)

    @Test
    fun threeTapsShowThreeLabelsInOrderAndTheFourthIsOffAgain() {
        val services = playerServices(api)
        showPlayerApp(services)
        playList(services, api.catalog.tracksByAlbum.values.first { it.size >= 8 }, 2)
        expand()
        val button = compose.onNodeWithTag("player.repeat")
        button.assertContentDescriptionEquals("Repeat off")
        button.performClick()
        button.assertContentDescriptionEquals("Repeat this song")
        assertEquals(RepeatMode.FOREVER, services.player.repeatMode)
        button.performClick()
        button.assertContentDescriptionEquals("Repeat once")
        assertEquals(RepeatMode.ONCE, services.player.repeatMode)
        button.performClick()
        button.assertContentDescriptionEquals("Repeat off")
        assertEquals(RepeatMode.OFF, services.player.repeatMode)
    }

    @Test
    fun aMarkedSongCarriesTheMarkInThePlayerAndInUpNext() {
        val services = playerServices(api)
        val album = api.catalog.tracksByAlbum.values.first { it.size >= 8 }
        services.playlists.noteAdded(listOf(album[2].videoId, album[4].videoId), "PLbb_mine")
        showPlayerApp(services)
        playList(services, album, startAt = 2)
        expand()
        // The playing song's mark sits with its artist under the title.
        compose.onAllNodesWithTag("playlist.badge", useUnmergedTree = true).assertCountEquals(1)
        compose.onNodeWithTag("player.tab.upNext").performClick()
        // In the queue the playing song and the one two places on carry one each.
        compose.onAllNodes(hasTestTag("playlist.badge") and hasAnyAncestor(hasTestTag("queue.list")), useUnmergedTree = true)
            .assertCountEquals(2)
    }
}

/** The player's repeat button in its three states, and a marked song in the player and in Up next. */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = PHONE)
class RepeatAndMarkScreenshots : PlayerTest() {
    private val api = PreviewMusicAPI(delays = false)
    private val album get() = api.catalog.tracksByAlbum.values.first { it.size >= 8 }

    private fun playing(): AppServices {
        val services = playerServices(api)
        services.playlists.noteAdded(listOf(album[2].videoId, album[4].videoId), "PLbb_mine")
        services.downloads.download(album[3])
        services.downloads.download(album[4])
        showPlayerApp(services)
        playList(services, album, startAt = 2)
        advance(30_000)
        expand()
        return services
    }

    @Test
    fun playerRepeatOffThisSongAndOnce() {
        playing()
        shot("player_repeat_off")
        compose.onNodeWithTag("player.repeat").performClick()
        shot("player_repeat_this_song")
        compose.onNodeWithTag("player.repeat").performClick()
        shot("player_repeat_once")
    }

    @Test
    fun upNextWithMarkedSongs() {
        playing()
        compose.onNodeWithTag("player.tab.upNext").performClick()
        shot("panel_queue_marked")
    }
}
