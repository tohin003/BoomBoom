package io.github.boomboom.ui

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.assertTextEquals
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToNode
import io.github.boomboom.logic.AppServices
import io.github.boomboom.logic.DownloadCollection
import io.github.boomboom.logic.ListeningStore
import io.github.boomboom.logic.TopSharing
import io.github.boomboom.models.BrowseEndpoint
import io.github.boomboom.models.BrowsePage
import io.github.boomboom.models.LibrarySection
import io.github.boomboom.models.MusicAPI
import io.github.boomboom.models.MusicAPIError
import io.github.boomboom.models.MusicItem
import io.github.boomboom.models.PlaylistItem
import io.github.boomboom.models.PlaylistPage
import io.github.boomboom.models.PlaylistPrivacy
import io.github.boomboom.ui.browse.BrowseRoute
import io.github.boomboom.ui.browse.BrowseStart
import io.github.boomboom.ui.browse.BrowseTab
import io.github.boomboom.ui.browse.downloads.DownloadsMath
import io.github.boomboom.ui.browse.library.TopSongsText
import io.github.boomboom.ui.browse.library.removeDownloadedCollection
import io.github.boomboom.ui.preview.PreviewListening
import io.github.boomboom.ui.preview.PreviewMusicAPI
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

private const val OWN = "Songs you remove stay out of this list. Download one yourself to let it back in."
private const val SHARED = "\n\nThe plays of all your devices count. BoomBoom keeps the list as a private playlist in your " +
    "YouTube Music account. "
private const val ALBUM = "MPREb_harborlights"

/** The canned service, with the one playlist the app makes in it: listed first, as the newest is. */
private class KeepingAPI(val preview: PreviewMusicAPI = PreviewMusicAPI(delays = false)) : MusicAPI by preview {
    var made: PlaylistItem? = null
    var text = ""
    var isReachable = true

    override suspend fun library(section: LibrarySection): BrowsePage {
        if (!isReachable) throw MusicAPIError.Unreadable("offline")
        val page = preview.library(section)
        val own = made?.takeIf { section == LibrarySection.PLAYLISTS } ?: return page
        return page.copy(shelves = page.shelves.map { it.copy(items = listOf(MusicItem.OfPlaylist(own)) + it.items) })
    }

    override suspend fun createPlaylist(title: String, description: String, privacy: PlaylistPrivacy, videoIds: List<String>): String {
        text = description
        made = PlaylistItem("PLbb_carrier", title)
        return "PLbb_carrier"
    }

    override suspend fun editPlaylist(id: String, title: String?, description: String?, privacy: PlaylistPrivacy?) {
        description?.let { text = it }
    }

    override suspend fun playlist(id: String): PlaylistPage {
        val own = made?.takeIf { it.id == id } ?: return preview.playlist(id)
        return preview.playlist(id).copy(playlist = own, description = text, tracks = emptyList(), continuation = null, isEditable = true)
    }
}

private fun PlacesTest.sharing(api: KeepingAPI, signedIn: Boolean = true): AppServices {
    val plain = build(api, signedIn = signedIn)
    val services = AppServices(
        plain.api, plain.player, plain.equalizer, plain.session, plain.cache, plain.downloads, plain.listening, plain.playlists,
        topSharing = TopSharing(api, plain.session, plain.listening, storeScope),
    )
    PreviewListening.seed(services, api.preview.catalog)
    // The preview's own songs have made-up ids, which no record takes.
    services.listening.record(services.listening.listens.first().song.copy(videoId = "harborlight"))
    return services
}

@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = PHONE)
class TopSharingScreenTests : PlacesTest() {
    private val api = KeepingAPI()

    /** The service lists the app's playlist from here on, so a page that does not show it hides it. */
    private fun look(services: AppServices) {
        services.topSharing!!.lookSoon()
        advance(1)
        val listed = runBlocking { api.library(LibrarySection.PLAYLISTS) }.shelves[0].items[0].asPlaylist
        assertEquals("PLbb_carrier", listed?.id)
    }

    private fun assertFooter(text: String) {
        compose.onNodeWithTag("top100.list").performScrollToNode(hasTestTag("top100.footer"))
        compose.onNodeWithTag("top100.footer").assertTextEquals(text)
    }

    private fun titled(tag: String) =
        compose.onAllNodes(hasText(ListeningStore.TOP_TITLE, substring = true) and hasAnyAncestor(hasTestTag(tag))).fetchSemanticsNodes().size

    @Test
    fun openingThePageLooksAndSaysHowItStands() {
        val services = sharing(api)
        showApp(services, BrowseStart.TopSongs)
        compose.onNodeWithTag("top100.share").assertIsOn().assertTextContains("Same list on all my devices")
            .assertTextContains("Makes a private playlist in your own YouTube Music account")
        shot("top100_shared")
        advance(1)
        assertEquals("PLbb_carrier", api.made?.id)
        assertFooter(OWN + SHARED + "No other device has joined yet, last checked just now.")
        shot("top100_shared_footer")
    }

    @Test
    fun switchedOffThePageSaysNothingAboutOtherDevices() {
        val services = sharing(api)
        services.listening.sharesTop = false
        showApp(services, BrowseStart.TopSongs)
        compose.onNodeWithTag("top100.share").assertIsOff()
        assertFooter(OWN)
        assertNull("nothing may be written while it is off", api.made)
        assertFalse("nothing may be asked", api.preview.log.count("history:") > 0)
    }

    @Test
    fun theSwitchTurnsTheSharingOff() {
        val services = sharing(api)
        showApp(services, BrowseStart.TopSongs)
        compose.onNodeWithTag("top100.share").performClick()
        compose.onNodeWithTag("top100.share").assertIsOff()
        assertFalse(services.listening.sharesTop)
        assertFooter(OWN)
    }

    @Test
    fun signedOutThePageOffersToShare() {
        showApp(sharing(api, signedIn = false), BrowseStart.TopSongs)
        assertFooter("$OWN Sign in to share it with your other devices.")
        assertNull(api.made)
    }

    @Test
    fun aLookThatFailsIsSaidAndLeavesTheList() {
        api.isReachable = false
        val services = sharing(api)
        val before = services.listening.top
        showApp(services, BrowseStart.TopSongs)
        assertFooter(OWN + SHARED + "The playlist could not be reached. BoomBoom will try again.")
        assertEquals(before, services.listening.top)
    }

    @Test
    fun withoutAnySharingThePageStaysAsItWas() {
        showApp(build(api).also { PreviewListening.seed(it, api.preview.catalog) }, BrowseStart.TopSongs)
        compose.onNodeWithTag("top100.share").assertDoesNotExist()
        assertFooter(OWN)
    }

    @Test
    fun theFooterHasAWordForEveryState() {
        fun footer(status: TopSharing.Status?) = TopSongsText.footer(status, 100_000_000L)
        fun shared(devices: Int, ago: Long) = footer(TopSharing.Status.Shared(devices, 100_000_000L - ago))
        assertEquals(OWN, footer(null))
        assertEquals(OWN + SHARED + "Not checked yet.", footer(TopSharing.Status.Waiting))
        assertEquals(OWN + SHARED + "Shared by 2 devices, last checked 5 minutes ago.", shared(2, 5 * 60_000L))
        assertEquals(OWN + SHARED + "Shared by 2 devices, last checked just now.", shared(2, 59_999L))
        assertEquals(OWN + SHARED + "Shared by 6 devices, last checked 1 minute ago.", shared(6, 60_000L))
        assertEquals(OWN + SHARED + "Shared by 6 devices, last checked 2 hours ago.", shared(6, 7_300_000L))
        assertEquals(OWN + SHARED + "Shared by 6 devices, last checked 1 day ago.", shared(6, 90_000_000L))
        assertEquals("a clock that was set back", OWN + SHARED + "Shared by 6 devices, last checked just now.", shared(6, -5_000L))
        assertEquals(
            OWN + SHARED + "YouTube Music did not keep the list as it was written. BoomBoom will try again later.",
            footer(TopSharing.Status.Failed(TopSharing.Problem.NOT_KEPT)),
        )
        assertEquals(
            OWN + SHARED + "Another device has a newer BoomBoom. Update this one to share the list again.",
            footer(TopSharing.Status.Failed(TopSharing.Problem.NEWER_APP)),
        )
    }

    @Test
    fun thePlaylistThatCarriesTheListIsNoOrdinaryPlaylist() {
        val services = sharing(api)
        look(services)

        showApp(services, BrowseStart.Tab(BrowseTab.LIBRARY))
        compose.onNodeWithTag("library.list").performScrollToNode(hasTestTag("library.recent"))
        assertEquals("not among what was added last", 0, titled("library.recent"))
        compose.onNodeWithTag("library.list").performScrollToNode(hasTestTag("library.playlists"))
        openSection(LibrarySection.PLAYLISTS)
        compose.onNodeWithTag("library.section").assertIsDisplayed()
        assertEquals("not in the list of playlists", 0, titled("library.section"))
    }

    @Test
    fun noSongIsSavedToThePlaylistThatCarriesTheList() {
        val services = sharing(api)
        look(services)
        showApp(services, BrowseStart.Page(BrowseEndpoint(ALBUM, pageType = BrowseEndpoint.PageType.ALBUM)))
        compose.onAllNodesWithTag("row.more")[0].performClick()
        compose.onNodeWithTag("menu.saveToPlaylist").performClick()
        val offered = compose.onAllNodesWithTag("saveToPlaylist.row")
        assertTrue("the listener's own are offered", offered.fetchSemanticsNodes().isNotEmpty())
        assertEquals(
            0, compose.onAllNodes(hasTestTag("saveToPlaylist.row") and hasText(ListeningStore.TOP_TITLE)).fetchSemanticsNodes().size,
        )
    }

    @Test
    fun theTopListOfAnotherAccountIsAnOrdinaryDownload() {
        val services = sharing(api)
        services.listening.keepsTopDownloaded = true
        val others = DownloadCollection("${ListeningStore.TOP_COLLECTION_ID}.other", DownloadCollection.Kind.PLAYLIST, "My Top 100 · @other")
        services.downloads.download(api.preview.catalog.tracksByAlbum.getValue(ALBUM), others)
        assertNull("nothing on a server stands behind it", DownloadsMath.source(others).endpoint)

        showApp(services, BrowseStart.Downloads)
        compose.runOnIdle { controller.router!!.push(BrowseRoute.DownloadedCollection(others.id)) }
        compose.onNodeWithTag("downloadedCollection.list").assertIsDisplayed()
        compose.onNodeWithTag("top100.list").assertDoesNotExist()

        compose.runOnIdle { services.removeDownloadedCollection(others.id) }
        assertTrue("this account's list is still kept", services.listening.keepsTopDownloaded)
        assertEquals(listOf(ListeningStore.TOP_COLLECTION_ID), services.downloads.collections.map { it.id })
        compose.runOnIdle { services.removeDownloadedCollection(ListeningStore.TOP_COLLECTION_ID) }
        assertFalse(services.listening.keepsTopDownloaded)
    }
}
