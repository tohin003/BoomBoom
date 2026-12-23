package io.github.boomboom.ui.update

import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import io.github.boomboom.logic.UpdateDownload
import io.github.boomboom.logic.UpdateLook
import io.github.boomboom.logic.UpdateStore
import io.github.boomboom.ui.browse.settings.RowDivider
import io.github.boomboom.ui.browse.settings.SettingsRow
import io.github.boomboom.ui.design.BoomColor
import io.github.boomboom.ui.design.DownloadSize

/** Settings' rows about newer versions: the one on offer with its download, and "Check for updates". */
@Composable
internal fun UpdateRows(updates: UpdateStore) {
    val state by updates.state.collectAsState()
    val look = state.look
    state.release?.let { release ->
        val size = DownloadSize.text(release.size)
        val download = state.download
        val (detail, action) = when (download) {
            UpdateDownload.None -> size to "Download"
            is UpdateDownload.Downloading -> "Downloading $size" to percent(download)
            is UpdateDownload.Ready -> "Downloaded" to "Install"
            is UpdateDownload.Failed -> failureText(download.reason) to "Try again"
        }
        SettingsRow(
            "BoomBoom ${release.version} is here", Modifier.testTag("settings.update"), detail = detail, value = action,
            valueColor = BoomColor.accent,
        ) {
            if (download == UpdateDownload.None || download is UpdateDownload.Failed) updates.download() else updates.ask()
        }
        RowDivider()
    }
    SettingsRow(
        "Check for updates", Modifier.testTag("settings.checkForUpdates"),
        detail = when {
            look is UpdateLook.Checking && look.byHand -> "Checking…"
            look == UpdateLook.UpToDate -> "You have the newest version"
            look == UpdateLook.Failed -> "Could not check. Try again later."
            else -> null
        },
    ) { updates.check() }
    RowDivider()
}
