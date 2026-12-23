package io.github.boomboom.ui.browse.library

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.BarChart
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import io.github.boomboom.logic.DownloadCollection
import io.github.boomboom.logic.ListeningStore
import io.github.boomboom.ui.design.ArtworkView
import io.github.boomboom.ui.design.BoomColor
import io.github.boomboom.ui.design.BoomMetrics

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
    if (ListeningStore.isTop(collection.id)) TopCover(width) else ArtworkView(collection.artwork, width = width)
}
