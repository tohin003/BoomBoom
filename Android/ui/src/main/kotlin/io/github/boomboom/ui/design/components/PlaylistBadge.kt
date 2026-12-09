package io.github.boomboom.ui.design

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.PlaylistAddCheck
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

/**
 * The small sign that a song is already in one of the listener's own playlists. Sits where [DownloadBadge] sits, the
 * same size, but is a list glyph in plain grey: the download mark is a yellow circle. Nothing when the song is not in
 * a playlist.
 */
@Composable
fun PlaylistBadge(isSaved: Boolean, modifier: Modifier = Modifier, size: Dp = 14.dp) {
    if (!isSaved) return
    Box(
        modifier
            .size(size + 1.dp)
            .testTag("playlist.badge")
            .semantics { contentDescription = "In a playlist" },
        contentAlignment = Alignment.Center,
    ) {
        Icon(Icons.AutoMirrored.Filled.PlaylistAddCheck, null, tint = BoomColor.textSecondary, modifier = Modifier.size(size + 3.dp))
    }
}

/**
 * Both marks of a song, side by side: where it stands in the downloads, and whether it is in one of the listener's
 * playlists. Put it directly in a row: it adds its marks as the row's own children, so a song with neither takes no
 * room.
 */
@Composable
fun SongMarks(videoId: String, size: Dp = 14.dp) {
    val services = LocalAppServices.current
    val downloads by services.downloads.state.collectAsState()
    val playlists by services.playlists.state.collectAsState()
    DownloadBadge(downloads.stateOf(videoId), size = size)
    PlaylistBadge(playlists[videoId]?.isNotEmpty() == true, size = size)
}
