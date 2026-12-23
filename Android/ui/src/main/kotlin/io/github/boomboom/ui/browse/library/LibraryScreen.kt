package io.github.boomboom.ui.browse.library

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.automirrored.outlined.QueueMusic
import androidx.compose.material.icons.outlined.Album
import androidx.compose.material.icons.outlined.BarChart
import androidx.compose.material.icons.outlined.DownloadForOffline
import androidx.compose.material.icons.outlined.History
import androidx.compose.material.icons.outlined.MusicNote
import androidx.compose.material.icons.outlined.People
import androidx.compose.material.icons.outlined.Person
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.github.boomboom.models.LibrarySection
import io.github.boomboom.models.Shelf
import io.github.boomboom.ui.browse.BrowseRoute
import io.github.boomboom.ui.browse.BrowseTab
import io.github.boomboom.ui.browse.LoadState
import io.github.boomboom.ui.browse.LocalShellRouter
import io.github.boomboom.ui.browse.PageErrorView
import io.github.boomboom.ui.browse.RefreshBox
import io.github.boomboom.ui.browse.ShellRouter
import io.github.boomboom.ui.browse.home.TopBar
import io.github.boomboom.ui.browse.rememberPageListState
import io.github.boomboom.ui.design.BoomColor
import io.github.boomboom.ui.design.BoomFont
import io.github.boomboom.ui.design.BoomMetrics
import io.github.boomboom.ui.design.LoadingStyle
import io.github.boomboom.ui.design.LoadingView
import io.github.boomboom.ui.design.LocalAppServices
import io.github.boomboom.ui.design.LocalBoomNavigator
import io.github.boomboom.ui.design.PillButton
import io.github.boomboom.ui.design.PillStyle
import io.github.boomboom.ui.design.ShelfHeader
import io.github.boomboom.ui.design.ShelfSongMode
import io.github.boomboom.ui.design.ShelfView
import kotlinx.coroutines.Job

/** The Library's data is one for the tab: its first page and the pages of its sections show the same lists. */
@Composable
internal fun rememberLibraryModel(): LibraryModel {
    val services = LocalAppServices.current
    val root = LocalShellRouter.current.stack(BrowseTab.LIBRARY).first()
    return root.keep("library") { LibraryModel(services.api, root.scope) }
}

private class Place(val title: String, val icon: ImageVector, val tag: String, val route: BrowseRoute)

private val accountPlaces = listOf(
    LibrarySection.PLAYLISTS to Icons.AutoMirrored.Outlined.QueueMusic,
    LibrarySection.ARTISTS to Icons.Outlined.Person,
    LibrarySection.ALBUMS to Icons.Outlined.Album,
    LibrarySection.SONGS to Icons.Outlined.MusicNote,
    LibrarySection.SUBSCRIPTIONS to Icons.Outlined.People,
).map { (section, icon) -> Place(section.title, icon, "library." + section.rawValue, BrowseRoute.LibraryList(section)) }

/** On the phone, so shown signed in or not. History says itself that it needs an account. */
private val phonePlaces = listOf(
    Place("Downloads", Icons.Outlined.DownloadForOffline, "library.downloads", BrowseRoute.Downloads),
    Place(ListeningShelves.TOP_TITLE, Icons.Outlined.BarChart, "library.top100", BrowseRoute.TopSongs),
    Place("History", Icons.Outlined.History, "library.history", BrowseRoute.History),
)

/**
 * The Library tab: the places the listener's music is in, then what came in last, then what is played most. Signed out
 * it keeps what is on the phone and offers to sign in.
 */
@Composable
fun LibraryScreen() {
    val services = LocalAppServices.current
    val router = LocalShellRouter.current
    val session by services.session.state.collectAsState()
    val listening by services.listening.state.collectAsState()
    val downloads by services.downloads.state.collectAsState()
    val model = rememberLibraryModel()
    val list = rememberPageListState()
    val mostListened = remember(listening, downloads) { ListeningShelves.mostListened(listening.top(downloads)) }

    LaunchedEffect(session.revision, session.isSignedIn) {
        model.sync(session.revision)
        if (session.isSignedIn) LibraryModel.recentSections.forEach { model.loadIfNeeded(it) }
    }
    // A tap on Library while it is shown at its root: back to the top.
    val reselect = router.reselectTick(BrowseTab.LIBRARY)
    LaunchedEffect(reselect) { if (reselect > 0) list.animateScrollToItem(0) }

    Column(Modifier.fillMaxSize()) {
        TopBar("Library")
        RefreshBox({ if (session.isSignedIn) model.refreshRecent() else Job().apply { complete() } }) {
            LazyColumn(
                Modifier
                    .fillMaxSize()
                    .testTag("library.list"),
                state = list,
                contentPadding = PaddingValues(bottom = 24.dp),
            ) {
                places(if (session.isSignedIn) accountPlaces + phonePlaces else phonePlaces, router)
                if (session.isSignedIn) {
                    recentlyAdded(model.recentlyAdded(listening.sharedPlaylists)) { model.retryRecent() }
                } else {
                    item(key = "signedOut", contentType = "signedOut") { SignInCard() }
                }
                if (mostListened != null) {
                    item(key = "mostListened", contentType = "shelf") {
                        ShelfView(
                            mostListened,
                            Modifier
                                .padding(top = BoomMetrics.shelfSpacing)
                                .testTag("library.mostListened"),
                            songMode = ShelfSongMode.Tracklist(ListeningShelves.mostListenedSource),
                        )
                    }
                }
            }
        }
    }
}

private fun LazyListScope.places(places: List<Place>, router: ShellRouter) {
    items(places.size, key = { places[it].tag }, contentType = { "place" }) { index ->
        val place = places[index]
        PlaceRow(place, showsLine = index < places.lastIndex) { router.push(place.route) }
    }
}

private fun LazyListScope.recentlyAdded(state: LoadState<LibraryContent>, retry: () -> Unit) {
    if (state is LoadState.Loaded && state.value.items.isEmpty()) return
    item(key = "recent", contentType = "recent") {
        val top = Modifier.padding(top = BoomMetrics.shelfSpacing)
        when (state) {
            LoadState.Loading -> Column(top, verticalArrangement = Arrangement.spacedBy(14.dp)) {
                ShelfHeader(RECENT_TITLE)
                LoadingView(LoadingStyle.GRID)
            }
            is LoadState.Failed -> PageErrorView(state.message, retry)
            is LoadState.Loaded -> ShelfView(
                Shelf(id = "library.recent", title = RECENT_TITLE, layout = Shelf.Layout.GRID, items = state.value.items),
                top.testTag("library.recent"),
            )
        }
    }
}

private const val RECENT_TITLE = "Recently added"

@Composable
private fun PlaceRow(place: Place, showsLine: Boolean, onClick: () -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            .heightIn(min = 54.dp)
            .clickable(role = Role.Button, onClickLabel = "Open", onClick = onClick)
            .semantics(mergeDescendants = true) {}
            .testTag(place.tag)
            .drawBehind {
                if (!showsLine) return@drawBehind
                val y = size.height - 0.5.dp.toPx()
                val start = (BoomMetrics.margin + 30.dp + 14.dp).toPx()
                drawLine(BoomColor.separator, Offset(start, y), Offset(size.width, y), strokeWidth = 0.5.dp.toPx())
            }
            .padding(horizontal = BoomMetrics.margin, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        Box(Modifier.size(30.dp), contentAlignment = Alignment.Center) {
            Icon(place.icon, null, tint = BoomColor.accent, modifier = Modifier.size(26.dp))
        }
        Text(
            place.title, style = BoomFont.headline.copy(fontWeight = FontWeight.Normal), color = BoomColor.textPrimary,
            maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f),
        )
        Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, null, tint = BoomColor.textTertiary, modifier = Modifier.size(22.dp))
    }
}

/** The quiet offer to sign in, under what the phone has by itself. */
@Composable
private fun SignInCard() {
    val navigator = LocalBoomNavigator.current
    Column(
        Modifier
            .padding(horizontal = BoomMetrics.margin)
            .padding(top = 24.dp)
            .fillMaxWidth()
            .background(BoomColor.surface, RoundedCornerShape(16.dp))
            .padding(16.dp)
            .testTag("signedOut"),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Text("Your music, all in one place", style = BoomFont.sectionTitle, color = BoomColor.textPrimary)
        Text(
            "Sign in to see your playlists, liked songs, albums and artists here.",
            style = BoomFont.itemSubtitle, color = BoomColor.textSecondary,
        )
        PillButton(
            "Sign in", { navigator.signIn() },
            Modifier
                .padding(top = 4.dp)
                .testTag("signedOut.signIn"),
            style = PillStyle.FILLED,
        )
    }
}
