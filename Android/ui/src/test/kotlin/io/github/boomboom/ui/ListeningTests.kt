package io.github.boomboom.ui

import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.assertTextEquals
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performTouchInput
import io.github.boomboom.logic.AppServices
import io.github.boomboom.logic.DownloadBackend
import io.github.boomboom.logic.DownloadEvent
import io.github.boomboom.logic.ListeningStore
import io.github.boomboom.logic.QueueSource
import io.github.boomboom.models.WatchEndpoint
import io.github.boomboom.ui.browse.BrowseRoute
import io.github.boomboom.ui.browse.BrowseStart
import io.github.boomboom.ui.browse.BrowseTab
import io.github.boomboom.ui.browse.library.TopSongsText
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
import kotlin.time.Duration.Companion.minutes

private const val TOP = ListeningStore.TOP_COLLECTION_ID
private const val FOOTER = "Songs you remove stay out of this list. Download one yourself to let it back in."

private val libraryTab = BrowseStart.Tab(BrowseTab.LIBRARY)

/**
 * The app with songs listened to ([PreviewListening]), with keeping them on the phone switched on as the listener would
 * unless [keepsTop] is false; [backend] null: downloads arrive at once.
 */
private fun PlacesTest.seeded(
    api: PreviewMusicAPI,
    keepsTop: Boolean = true,
    backend: DownloadBackend? = null,
): AppServices = build(api, downloads = backend).also { PreviewListening.seed(it, api.catalog, keepsTop) }

@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = PHONE)
class ListeningScreenshots : PlacesTest() {
    @Test
    fun homeRecentlyPlayed() {
        val api = PreviewMusicAPI(delays = false)
        showApp(seeded(api))
        shot("home_recently_played")
    }

    @Test
    fun homeRecentlyPlayedWhileTheFeedHasFailed() {
        val api = PreviewMusicAPI(delays = false, failsBrowsing = true)
        showApp(seeded(api))
        shot("home_recently_played_could_not_load")
    }

    @Test
    fun homeRecentlyPlayedWhileTheFeedLoads() {
        val api = PreviewMusicAPI(delayOverride = { _, _ -> 10.minutes })
        showApp(seeded(api))
        shot("home_recently_played_loading")
    }

    @Test
    fun libraryWithTheTop100() {
        val api = PreviewMusicAPI(delays = false)
        showApp(seeded(api), libraryTab)
        shot("library_top100")
    }

    @Test
    fun libraryWithTheTop100NotKept() {
        val api = PreviewMusicAPI(delays = false)
        showApp(seeded(api, keepsTop = false), libraryTab)
        shot("library_top100_not_kept")
    }

    @Test
    fun libraryWithTheTop100SignedOut() {
        val api = PreviewMusicAPI(delays = false, signedIn = false)
        val services = build(api, signedIn = false).also { PreviewListening.seed(it, api.catalog, keepsTop = true) }
        showApp(services, libraryTab)
        shot("library_top100_signed_out")
    }

    @Test
    fun top100WithSongs() {
        val api = PreviewMusicAPI(delays = false)
        showApp(seeded(api), BrowseStart.TopSongs)
        shot("top100_songs")
        compose.onNodeWithTag("top100.list").performScrollToNode(hasTestTag("top100.footer"))
        shot("top100_songs_end")
    }

    @Test
    fun top100NotKeptOnThePhone() {
        val api = PreviewMusicAPI(delays = false)
        showApp(seeded(api, keepsTop = false), BrowseStart.TopSongs)
        shot("top100_not_kept")
    }

    @Test
    fun top100Empty() {
        showApp(build(PreviewMusicAPI(delays = false)), BrowseStart.TopSongs)
        shot("top100_empty")
    }

    @Test
    fun top100WaitingForWiFi() {
        val api = PreviewMusicAPI(delays = false)
        val backend = HoldingDownloadBackend().apply { isOnMobileData = true }
        val services = seeded(api, backend = backend)
        val first = services.listening.top.first().id
        backend.send(DownloadEvent.Finished(first, 6_100_000, "Opus 256 kbps"))
        showApp(services, BrowseStart.TopSongs)
        shot("top100_waiting_for_wifi")
    }

    @Test
    fun top100RowMenu() {
        val api = PreviewMusicAPI(delays = false)
        showApp(seeded(api), BrowseStart.TopSongs)
        compose.onAllNodesWithTag("row.more")[1].performClick()
        compose.onNodeWithTag("menu").performScrollToNode(hasTestTag("menu.removeFromTop"))
        shot("top100_row_menu")
    }
}

@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = PHONE)
class ListeningBehaviourTests : PlacesTest() {
    private val router get() = controller.router!!

    private fun chip(title: String) = compose.onNode(hasTestTag("chip") and hasText(title)).performClick()

    private fun swipeLeft(tag: String, index: Int) {
        compose.onAllNodesWithTag(tag)[index].performTouchInput {
            down(Offset(width * 0.9f, centerY))
            repeat(10) { moveBy(Offset(-width * 0.07f, 0f)) }
            up()
        }
        compose.waitForIdle()
    }

    // Home

    @Test
    fun recentlyPlayedShowsWhileTheFeedHasFailed() {
        val api = PreviewMusicAPI(delays = false, failsBrowsing = true)
        showApp(seeded(api))
        compose.onNodeWithTag("error").assertExists()
        compose.onNodeWithText("Recently played").assertIsDisplayed()
        compose.onAllNodesWithTag("card.song")[0].assertIsDisplayed()
    }

    @Test
    fun recentlyPlayedShowsWhileTheFeedLoads() {
        val api = PreviewMusicAPI(delayOverride = { _, _ -> 10.minutes })
        showApp(seeded(api))
        compose.onNodeWithText("Recently played").assertIsDisplayed()
    }

    @Test
    fun recentlyPlayedIsAboveTheFeedsShelves() {
        val api = PreviewMusicAPI(delays = false)
        showApp(seeded(api))
        val recent = compose.onNodeWithText("Recently played").fetchSemanticsNode().boundsInRoot.top
        val feed = compose.onAllNodesWithTag("shelf.header")[1].fetchSemanticsNode().boundsInRoot.top
        assertTrue("Recently played ($recent) is above the feed's first shelf ($feed)", recent < feed)
    }

    @Test
    fun noRecentlyPlayedShelfBeforeAnythingIsPlayed() {
        showApp(build(PreviewMusicAPI(delays = false)))
        compose.onNodeWithText("Recently played").assertDoesNotExist()
    }

    @Test
    fun aTapOnARecentSongPlaysThatSongWithItsOwnRadioNotTheOtherRecentSongs() {
        val api = PreviewMusicAPI(delays = false)
        val services = seeded(api)
        showApp(services)
        val recent = services.listening.listens.filter { it.song.isAvailable }.take(20).map { it.song }
        val tapped = recent[0]
        compose.onAllNodesWithTag("card.song")[0].performClick()
        compose.waitForIdle()

        val radio = runBlocking { api.watchQueue(WatchEndpoint(videoId = tapped.videoId)) }.songs
        val after = radio.drop(radio.indexOfFirst { it.videoId == tapped.videoId }.let { if (it >= 0) it + 1 else 0 })
            .filter { it.isAvailable }
        val player = services.player.state.value
        assertEquals(tapped.videoId, player.current?.videoId)
        // The song, then the service's recommendations in the service's order: nothing of the recent list is added.
        assertEquals(listOf(tapped.videoId) + after.map { it.videoId }, player.queue.map { it.song.videoId })
        assertTrue("some other recent song is not in the radio", recent.drop(1).any { r -> player.queue.none { it.song.videoId == r.videoId } })
        assertEquals(QueueSource(QueueSource.Kind.RADIO, "Radio", tapped.title), player.source)
    }

    // Library

    @Test
    fun theLibraryHasTheTop100RowAndAMostListenedShelf() {
        val api = PreviewMusicAPI(delays = false)
        val services = seeded(api)
        showApp(services, libraryTab)
        compose.onNodeWithTag("library.top100").assertIsDisplayed()
        compose.onNodeWithTag("library.top100").assertTextContains("My Top 100", substring = true)
        compose.onNodeWithTag("library.top100").assertTextContains("${services.listening.top.size} of ${services.listening.top.size} on this phone", substring = true)
        compose.onNodeWithText("Most listened").assertIsDisplayed()
        val top = services.listening.top
        compose.onAllNodesWithTag("card.song")[0].performClick()
        val player = services.player.state.value
        assertEquals(top[0].id, player.current?.videoId)
        assertEquals(top.take(10).map { it.id }, player.queue.map { it.song.videoId })
        assertEquals("Most listened", player.source?.title)
    }

    @Test
    fun theLibraryRowSaysWhenTheTop100IsNotKept() {
        val api = PreviewMusicAPI(delays = false)
        val services = seeded(api, keepsTop = false)
        showApp(services, libraryTab)
        compose.onNodeWithTag("library.top100")
            .assertTextContains("${services.listening.top.size} songs · not kept on this phone", substring = true)
    }

    @Test
    fun theTop100RowLeadsToItsScreenAndWorksSignedOut() {
        val api = PreviewMusicAPI(delays = false, signedIn = false)
        val services = build(api, signedIn = false).also { PreviewListening.seed(it, api.catalog) }
        showApp(services, libraryTab)
        compose.onNodeWithTag("library.top100").performClick()
        assertEquals(listOf(BrowseRoute.TopSongs), router.path(BrowseTab.LIBRARY))
        compose.onNodeWithTag("top100.list").assertExists()
    }

    @Test
    fun anEmptyTop100SaysItFillsUpAsYouListen() {
        showApp(build(PreviewMusicAPI(delays = false)), libraryTab)
        compose.onNodeWithTag("library.top100").assertTextContains("Fills up as you listen", substring = true)
        compose.onNodeWithText("Most listened").assertDoesNotExist()
    }

    // The Top 100 screen

    @Test
    fun theTop100ListsTheSongsWithTheirPlays() {
        val api = PreviewMusicAPI(delays = false)
        val services = seeded(api)
        showApp(services, BrowseStart.TopSongs)
        val top = services.listening.top
        assertEquals(15, top[0].plays)
        assertEquals("1 play", TopSongsText.plays(1))
        val rows = compose.onAllNodesWithTag("row.song")
        rows[0].assertTextContains("15 plays", substring = true)
        rows[0].assertTextContains(top[0].song.title, substring = true)
        rows[1].assertTextContains("14 plays", substring = true)
        compose.onNodeWithTag("top100.list").performScrollToNode(hasTestTag("top100.footer"))
        compose.onNodeWithTag("top100.footer").assertTextEquals(FOOTER)
    }

    @Test
    fun aTapPlaysTheListFromThatSong() {
        val api = PreviewMusicAPI(delays = false)
        val services = seeded(api)
        showApp(services, BrowseStart.TopSongs)
        val top = services.listening.top
        compose.onAllNodesWithTag("row.song")[2].performClick()
        val player = services.player.state.value
        assertEquals(top[2].id, player.current?.videoId)
        assertEquals(top.map { it.id }, player.queue.map { it.song.videoId })
        assertEquals("My Top 100", player.source?.title)
    }

    @Test
    fun playStartsInOrderWithShuffleOffAndShuffleTurnsItOn() {
        val api = PreviewMusicAPI(delays = false)
        val services = seeded(api)
        showApp(services, BrowseStart.TopSongs)
        val top = services.listening.top.map { it.id }
        services.player.toggleShuffle()
        compose.onNodeWithTag("top100.play").performClick()
        assertEquals(top, services.player.state.value.queue.map { it.song.videoId })
        assertFalse(services.player.state.value.isShuffled)

        compose.onNodeWithTag("top100.shuffle").performClick()
        val shuffled = services.player.state.value
        assertTrue(shuffled.isShuffled)
        assertEquals(top.toSet(), shuffled.queue.map { it.song.videoId }.toSet())
        assertTrue(shuffled.current!!.videoId in top)
    }

    @Test
    fun removingASongFromTheMenuKeepsItOutAndTheRowLeaves() {
        val api = PreviewMusicAPI(delays = false)
        val services = seeded(api)
        showApp(services, BrowseStart.TopSongs)
        val first = services.listening.top[0]
        val before = services.listening.top.size
        compose.onNode(hasTestTag("row.song") and hasText(first.song.title)).assertExists()

        compose.onAllNodesWithTag("row.more")[0].performClick()
        compose.onNodeWithTag("menu").performScrollToNode(hasTestTag("menu.removeFromTop"))
        compose.onNodeWithTag("menu.removeFromTop").performClick()
        compose.waitForIdle()

        assertTrue(first.id in services.listening.keptOut)
        assertEquals(before - 1, services.listening.top.size)
        assertTrue("it stays counted", services.listening.listens.any { it.id == first.id })
        compose.onNode(hasTestTag("row.song") and hasText(first.song.title)).assertDoesNotExist()
        assertFalse(first.id in services.downloads.songsOf(TOP).map { it.id })
    }

    @Test
    fun swipingASongAwayKeepsItOut() {
        val api = PreviewMusicAPI(delays = false)
        val services = seeded(api)
        showApp(services, BrowseStart.TopSongs)
        val second = services.listening.top[1]
        swipeLeft("top100.swipe", 1)
        assertTrue(second.id in services.listening.keptOut)
        assertNotEquals(second.id, services.listening.top[1].id)
        assertEquals(null, services.player.state.value.current)
    }

    @Test
    fun aSongDownloadedOnItsOwnCannotBeRemovedFromTheList() {
        val api = PreviewMusicAPI(delays = false)
        val services = seeded(api)
        val first = services.listening.top[0]
        services.downloads.download(first.song)
        assertTrue(services.downloads.isStandalone(first.id))
        showApp(services, BrowseStart.TopSongs)
        swipeLeft("top100.swipe", 0)
        assertFalse(first.id in services.listening.keptOut)
        compose.onAllNodesWithTag("row.more")[0].performClick()
        compose.onNodeWithTag("menu.removeFromTop").assertDoesNotExist()
    }

    @Test
    fun theKeepSwitchReachesTheStoreAndTheKeptCollectionFollows() {
        val api = PreviewMusicAPI(delays = false)
        val services = seeded(api)
        showApp(services, BrowseStart.TopSongs)
        assertTrue(services.downloads.collections.any { it.id == TOP })

        compose.onNodeWithTag("top100.keep").performClick()
        assertFalse(services.listening.keepsTopDownloaded)
        assertTrue(services.downloads.collections.none { it.id == TOP })
        compose.onNodeWithTag("top100.progress").assertTextContains("Not kept on this phone", substring = true)

        compose.onNodeWithTag("top100.keep").performClick()
        assertTrue(services.listening.keepsTopDownloaded)
        assertTrue(services.downloads.collections.any { it.id == TOP })
    }

    @Test
    fun aFreshInstallKeepsNothingAndUsesNoMobileDataUntilTheListenerSwitchesThemOn() {
        val api = PreviewMusicAPI(delays = false)
        val services = build(api).also { it.listening.seed(api.catalog.songs.take(30)) }
        showApp(services, BrowseStart.TopSongs)
        assertFalse(services.listening.keepsTopDownloaded)
        assertFalse(services.downloads.isMobileDataAllowed)
        assertTrue(services.downloads.items.isEmpty())
        compose.onNodeWithTag("top100.subtitle").assertTextEquals("Your most played songs.")
        compose.onNodeWithTag("top100.progress").assertTextContains("Not kept on this phone", substring = true)

        compose.onNodeWithTag("top100.keep").performClick()
        assertTrue(services.listening.keepsTopDownloaded)
        assertTrue(services.downloads.collections.any { it.id == TOP })
        compose.onNodeWithTag("top100.subtitle").assertTextEquals("Your most played songs, kept on this phone.")

        compose.onNodeWithTag("top100.mobileData").performClick()
        assertTrue(services.downloads.isMobileDataAllowed)
        compose.onNodeWithTag("top100.mobileData").performClick()
        assertFalse(services.downloads.isMobileDataAllowed)
    }

    @Test
    fun waitingForWiFiShowsTheNoticeWithoutItsOwnMobileDataButton() {
        val api = PreviewMusicAPI(delays = false)
        val backend = HoldingDownloadBackend().apply { isOnMobileData = true }
        showApp(seeded(api, backend = backend), BrowseStart.TopSongs)
        compose.onNodeWithTag("downloads.wifi").assertIsDisplayed()
        compose.onNodeWithTag("downloads.mobileData").assertDoesNotExist()
        compose.onNodeWithTag("top100.mobileData").assertIsDisplayed()
    }

    @Test
    fun theTop100SpinnerTurnsOnlyWhileASongIsWaitingOrDownloading() {
        val api = PreviewMusicAPI(delays = false)
        val backend = HoldingDownloadBackend()
        val services = seeded(api, backend = backend)
        val ids = services.listening.top.map { it.id }
        ids.drop(2).forEach { backend.send(DownloadEvent.Finished(it, 1_000_000, "Opus 256 kbps")) }
        backend.send(DownloadEvent.Failed(ids[0], "No connection"))
        showApp(services, BrowseStart.TopSongs)
        // One song failed, one still waits: it is in progress.
        compose.onNodeWithTag("top100.spinner").assertExists()

        backend.send(DownloadEvent.Progress(ids[1], 0.5))
        compose.onNodeWithTag("top100.spinner").assertExists()

        backend.send(DownloadEvent.Finished(ids[1], 1_000_000, "Opus 256 kbps"))
        compose.onNodeWithTag("top100.spinner").assertDoesNotExist()
        compose.onNodeWithTag("top100.progress").assertTextContains("${ids.size - 1} of ${ids.size} downloaded", substring = true)
    }

    @Test
    fun anEmptyTop100SaysSoAndHasNothingToPlay() {
        showApp(build(PreviewMusicAPI(delays = false)), BrowseStart.TopSongs)
        compose.onNodeWithText("Nothing here yet").assertIsDisplayed()
        compose.onNodeWithTag("top100.play").assertIsNotEnabled()
        compose.onNodeWithTag("top100.shuffle").assertIsNotEnabled()
        compose.onNodeWithTag("top100.footer").assertTextEquals(FOOTER)
    }

    @Test
    fun nothingTheListenerReadsMentionsBengaliSongs() {
        val api = PreviewMusicAPI(delays = false)
        showApp(seeded(api), BrowseStart.TopSongs)
        compose.onNodeWithText("Bengali", substring = true).assertDoesNotExist()
        compose.onNodeWithTag("top100.play").assertIsEnabled()
    }

    // Downloads

    @Test
    fun myTop100InDownloadsOpensItsOwnScreen() {
        val api = PreviewMusicAPI(delays = false)
        showApp(seeded(api), BrowseStart.Downloads)
        chip("Albums & playlists")
        compose.onNodeWithTag("downloads.collection").performClick()
        assertEquals(listOf(BrowseRoute.Downloads, BrowseRoute.DownloadedCollection(TOP)), router.path(BrowseTab.LIBRARY))
        compose.onNodeWithTag("top100.list").assertExists()
        compose.onNodeWithTag("downloadedCollection.list").assertDoesNotExist()
    }

    @Test
    fun swipingMyTop100AwayInDownloadsSwitchesKeepingOffAfterAsking() {
        val api = PreviewMusicAPI(delays = false)
        val services = seeded(api)
        showApp(services, BrowseStart.Downloads)
        chip("Albums & playlists")
        swipeLeft("downloads.collection", 0)
        compose.onNodeWithTag("downloads.removeCollection").assertIsDisplayed()
        assertTrue(services.listening.keepsTopDownloaded)
        compose.onNodeWithTag("downloads.removeCollection.confirm").performClick()

        assertFalse(services.listening.keepsTopDownloaded)
        assertEquals(0, services.downloads.collections.size)
        assertEquals(0, services.downloads.items.size)
        // The next play does not bring it back.
        services.listening.record(api.catalog.songs[60])
        assertEquals(0, services.downloads.collections.size)
    }

    @Test
    fun deletingMyTop100ThroughASelectionSwitchesKeepingOff() {
        val api = PreviewMusicAPI(delays = false)
        val services = seeded(api)
        showApp(services, BrowseStart.Downloads)
        chip("Albums & playlists")
        compose.onNodeWithTag("downloads.select").performClick()
        compose.onNodeWithTag("downloads.collection").performClick()
        compose.onNodeWithTag("downloads.selected").assertTextEquals("1 album or playlist selected")
        compose.onNodeWithTag("downloads.delete").performClick()
        compose.onNodeWithTag("downloads.deleteQuestion.confirm").performClick()
        compose.waitForIdle()

        assertFalse(services.listening.keepsTopDownloaded)
        assertEquals(0, services.downloads.collections.size)
        services.listening.record(api.catalog.songs[60])
        assertEquals(0, services.downloads.collections.size)
    }

    @Test
    fun removingEveryDownloadSwitchesKeepingOffToo() {
        val api = PreviewMusicAPI(delays = false)
        val services = seeded(api)
        showApp(services, BrowseStart.Downloads)
        compose.onNodeWithTag("downloads.list").performScrollToNode(hasTestTag("downloads.removeAll"))
        compose.onNodeWithTag("downloads.removeAll").performClick()
        compose.onNodeWithTag("downloads.removeAllQuestion.confirm").performClick()
        compose.onNodeWithTag("downloads.removeAllAgain.confirm").performClick()
        compose.waitForIdle()

        assertFalse(services.listening.keepsTopDownloaded)
        assertEquals(0, services.downloads.items.size)
        services.listening.record(api.catalog.songs[60])
        assertEquals(0, services.downloads.items.size)
    }
}
