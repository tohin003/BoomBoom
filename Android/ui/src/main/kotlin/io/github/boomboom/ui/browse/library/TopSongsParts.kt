package io.github.boomboom.ui.browse.library

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.BarChart
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import io.github.boomboom.logic.DownloadCollection
import io.github.boomboom.logic.ListeningStore
import io.github.boomboom.ui.browse.BrowseRoute
import io.github.boomboom.ui.browse.LocalShellRouter
import io.github.boomboom.ui.design.ArtworkView
import io.github.boomboom.ui.design.BoomColor
import io.github.boomboom.ui.design.BoomFont
import io.github.boomboom.ui.design.BoomMetrics
import io.github.boomboom.ui.design.LocalAppServices
import io.github.boomboom.ui.design.ShelfSongMode
import io.github.boomboom.ui.design.ShelfView

/** The cover of the automatic "My Top 100" playlist, which has no picture of its own. */
@Composable
fun TopCover(size: Dp, modifier: Modifier = Modifier) {
    Box(
        modifier
            .size(size)
            .background(
                Brush.linearGradient(listOf(BoomColor.accent, BoomColor.accentDeep)),
                RoundedCornerShape(if (size > 100.dp) BoomMetrics.cardRadius else BoomMetrics.coverRadius),
            ),
        contentAlignment = Alignment.Center,
    ) {
        Icon(Icons.Filled.BarChart, null, tint = BoomColor.onAccent, modifier = Modifier.size(size * 0.45f))
    }
}

/** A downloaded collection's cover: its own picture, or [TopCover] for the top list. */
@Composable
fun DownloadedCollectionCover(collection: DownloadCollection, width: Dp) {
    if (collection.id == ListeningStore.TOP_COLLECTION_ID) TopCover(width) else ArtworkView(collection.artwork, width = width)
}

/**
 * What the Library shows under Downloads: the "My Top 100" row, and the first of the most played as a shelf. Both come
 * from the phone, so signed in or not, with a connection or not.
 */
@Composable
fun TopSongsSection() {
    val services = LocalAppServices.current
    val router = LocalShellRouter.current
    val listening by services.listening.state.collectAsState()
    val downloads by services.downloads.state.collectAsState()
    // Worked out once for both: the list is sorted from every count.
    val top = listening.top(downloads)
    val progress = TopProgress.of(top, downloads)

    Column {
        Row(
            Modifier
                .fillMaxWidth()
                .heightIn(min = BoomMetrics.rowCover + 8.dp)
                .clickable(role = Role.Button, onClickLabel = "Open") { router.push(BrowseRoute.TopSongs) }
                .semantics(mergeDescendants = true) {}
                .testTag("library.top100")
                .padding(horizontal = BoomMetrics.margin),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(BoomMetrics.rowSpacing),
        ) {
            TopCover(BoomMetrics.rowCover)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(ListeningShelves.TOP_TITLE, style = BoomFont.itemTitle, color = BoomColor.textPrimary)
                Text(
                    progress.rowLine(listening.keepsTopDownloaded),
                    style = BoomFont.itemSubtitle.copy(fontFeatureSettings = "tnum"), color = BoomColor.textSecondary,
                    maxLines = 1, overflow = TextOverflow.Ellipsis,
                )
            }
            Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, null, tint = BoomColor.textTertiary, modifier = Modifier.size(22.dp))
        }
        ListeningShelves.mostListened(top)?.let { shelf ->
            ShelfView(
                shelf, Modifier
                    .padding(top = 20.dp, bottom = 8.dp)
                    .testTag("library.mostListened"),
                songMode = ShelfSongMode.Tracklist(ListeningShelves.mostListenedSource),
            )
        }
    }
}
