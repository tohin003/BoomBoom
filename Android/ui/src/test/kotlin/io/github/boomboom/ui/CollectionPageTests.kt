package io.github.boomboom.ui

import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertWidthIsAtLeast
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToIndex
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.unit.dp
import io.github.boomboom.logic.AppServices
import io.github.boomboom.models.BrowseEndpoint
import io.github.boomboom.models.MusicAPI
import io.github.boomboom.models.PlaylistPage
import io.github.boomboom.ui.browse.BrowseStart
import io.github.boomboom.ui.preview.PreviewMusicAPI
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import kotlin.time.Duration.Companion.seconds

private const val PLAYLIST = "PLbb_latenightdrive"

/** A playlist of 1,000 songs, all of them loaded. */
private class ThousandSongs(private val base: PreviewMusicAPI) : MusicAPI by base {
    override suspend fun playlist(id: String): PlaylistPage {
        val page = base.playlist(id)
        return page.copy(tracks = List(1_000) { page.tracks[it % page.tracks.size] }, continuation = null)
    }
}

/** Album, playlist and artist pages: what they show before the answer is in, and how much of a long list is drawn. */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = PHONE)
class CollectionPageTests : ScreenTest() {
    private val slowPages = setOf("album", "playlist", "artist")

    private fun api(fails: Boolean = false) = PreviewMusicAPI(
        delays = false,
        delayOverride = { call, _ -> if (call in slowPages) 5.seconds else null },
        failOverride = { call, _ -> fails && call in slowPages },
    )

    private fun page(id: String, type: BrowseEndpoint.PageType) = BrowseStart.Page(BrowseEndpoint(id, pageType = type))

    /** Scrolls [list] to the first card of [kind], taps it and gives the words that were on it. */
    private fun tapCard(kind: String, list: String = "home.list"): String {
        val tag = "card.$kind"
        compose.onNodeWithTag(list).performScrollToNode(hasTestTag(tag))
        val card = compose.onAllNodesWithTag(tag).onFirst()
        val words = card.fetchSemanticsNode().config.let { config ->
            config.getOrNull(SemanticsProperties.ContentDescription).orEmpty() +
                config.getOrNull(SemanticsProperties.Text).orEmpty().map { it.text }
        }.joinToString(" ")
        card.performClick()
        compose.waitForIdle()
        return words
    }

    private fun shownText(tag: String) = compose.onNodeWithTag(tag).assertIsDisplayed()
        .fetchSemanticsNode().config[SemanticsProperties.Text].joinToString("") { it.text }

    /** The tapped card's name stands over grey rows until the answer is in; then the list is there, under the same name. */
    private fun assertArrivesWithItsCard(words: String, title: String, list: String) {
        val name = shownText(title)
        assertTrue("\"$name\" is the tapped card, which said \"$words\"", name.isNotEmpty() && name in words)
        compose.onNodeWithContentDescription("Loading").assertIsDisplayed()
        compose.onNodeWithTag(list).assertDoesNotExist()
        advance(6_000)
        compose.onNodeWithTag(list).assertIsDisplayed()
        compose.onNodeWithContentDescription("Loading").assertDoesNotExist()
        assertEquals(name, shownText(title))
    }

    @Test
    fun anAlbumShowsItsCardAtOnce() {
        showApp(services(api()))
        val words = tapCard("album")
        shot("album_arriving")
        assertArrivesWithItsCard(words, "collection.title", "album.list")
    }

    @Test
    fun aPlaylistShowsItsCardAtOnce() {
        showApp(services(api()))
        val words = tapCard("playlist")
        shot("playlist_arriving")
        assertArrivesWithItsCard(words, "collection.title", "playlist.list")
    }

    @Test
    fun anArtistShowsTheirCardAtOnce() {
        showApp(services(api()), page("UCbbjunipervale", BrowseEndpoint.PageType.ARTIST))
        advance(6_000)
        val words = tapCard("artist", "artist.list")
        shot("artist_arriving")
        assertArrivesWithItsCard(words, "artist.name", "artist.list")
    }

    @Test
    fun aPageThatCannotLoadShowsTheErrorAndNotTheCard() {
        showApp(services(api(fails = true)))
        tapCard("album")
        advance(6_000)
        compose.onNodeWithTag("error.retry").assertIsDisplayed()
        compose.onNodeWithTag("collection.title").assertDoesNotExist()
        // Trying again starts from the card once more.
        compose.onNodeWithTag("error.retry").performClick()
        compose.waitForIdle()
        compose.onNodeWithTag("collection.title").assertIsDisplayed()
    }

    @Test
    fun aPageOpenedWithoutACardShowsGreyShapesOnly() {
        showApp(services(api()), page(PLAYLIST, BrowseEndpoint.PageType.PLAYLIST))
        compose.onNodeWithContentDescription("Loading").assertIsDisplayed()
        compose.onNodeWithTag("collection.title").assertDoesNotExist()
    }

    @Test
    @Config(qualifiers = "w320dp-h640dp-xhdpi", fontScale = 1.5f)
    fun anArtistsPlayButtonIsWholeOnANarrowPhoneWithLargeText() {
        showApp(services(PreviewMusicAPI(delays = false)), page("UCbbjunipervale", BrowseEndpoint.PageType.ARTIST))
        compose.onNodeWithTag("artist.play").assertIsDisplayed().assertWidthIsAtLeast(56.dp)
    }

    @Test
    fun aPlaylistOfAThousandSongsBuildsOnlyTheRowsInView() {
        val api = PreviewMusicAPI(delays = false)
        val base = services(api)
        showApp(
            AppServices(ThousandSongs(api), base.player, base.equalizer, base.session, base.cache, base.downloads),
            page(PLAYLIST, BrowseEndpoint.PageType.PLAYLIST),
        )
        fun rows() = compose.onAllNodesWithTag("row.song").fetchSemanticsNodes().size
        assertTrue("${rows()} rows at the top", rows() in 1..20)
        compose.onNodeWithTag("playlist.list").performScrollToIndex(900)
        assertTrue("${rows()} rows far down", rows() in 5..20)
    }
}
