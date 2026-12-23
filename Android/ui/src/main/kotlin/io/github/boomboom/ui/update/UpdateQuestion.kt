package io.github.boomboom.ui.update

import android.view.View
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import io.github.boomboom.logic.UpdateDownload
import io.github.boomboom.logic.UpdateStore
import io.github.boomboom.ui.design.BoomColor
import io.github.boomboom.ui.design.BoomFont
import io.github.boomboom.ui.design.DownloadSize
import kotlinx.coroutines.delay

/**
 * "BoomBoom 1.3 is here": what is new, the download with its progress, and the way to Android's installer. Drawn over
 * whatever the app shows, but not while the listener types: it waits until the keyboard is gone.
 *
 * @param mayInstall Whether Android lets BoomBoom hand it an app to install. When not, the question says so and
 *   [onAllow] opens the system's page for it.
 */
@Composable
fun UpdateQuestion(updates: UpdateStore, mayInstall: Boolean, onInstall: () -> Unit, onAllow: () -> Unit) {
    val state by updates.state.collectAsState()
    val view = LocalView.current
    var isInTheWay by remember { mutableStateOf(true) }
    LaunchedEffect(state.isAsking) {
        if (state.isAsking) while (isTyping(view)) delay(500)
        isInTheWay = !state.isAsking
    }
    val release = state.release
    if (!state.isAsking || isInTheWay || release == null) return

    val download = state.download
    AlertDialog(
        onDismissRequest = updates::later,
        containerColor = BoomColor.surfaceRaised,
        modifier = Modifier.testTag("update.question"),
        title = { Text("BoomBoom ${release.version} is here", style = BoomFont.sectionTitle, color = BoomColor.textPrimary) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
                Column(
                    Modifier
                        .weight(1f, fill = false)
                        .heightIn(max = 280.dp)
                        .verticalScroll(rememberScrollState()),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    for (note in release.notes) Text("•  $note", style = BoomFont.itemSubtitle, color = BoomColor.textPrimary)
                }
                Text(
                    when (download) {
                        UpdateDownload.None -> "The download is ${DownloadSize.text(release.size)}."
                        is UpdateDownload.Downloading ->
                            "Downloading ${DownloadSize.text(release.size)}: ${percent(download)}"
                        is UpdateDownload.Ready ->
                            if (mayInstall) {
                                "Ready to install. Android asks once more, and the music stops while it installs."
                            } else {
                                "Android first wants you to allow BoomBoom to install apps. Switch it on in the settings " +
                                    "and come back: the download is kept."
                            }
                        is UpdateDownload.Failed -> failureText(download.reason)
                    },
                    style = BoomFont.itemSubtitle, color = BoomColor.textSecondary, modifier = Modifier.testTag("update.status"),
                )
                if (download is UpdateDownload.Downloading) {
                    LinearProgressIndicator(
                        progress = { download.fraction }, modifier = Modifier.fillMaxWidth().testTag("update.progress"),
                        color = BoomColor.accent, trackColor = BoomColor.separator,
                    )
                }
            }
        },
        confirmButton = {
            when (download) {
                UpdateDownload.None -> Choice("Download", "update.download", updates::download)
                is UpdateDownload.Downloading -> Choice("Hide", "update.hide", updates::later)
                is UpdateDownload.Ready ->
                    if (mayInstall) Choice("Install", "update.install", onInstall) else Choice("Open settings", "update.allow", onAllow)
                is UpdateDownload.Failed -> Choice("Try again", "update.download", updates::download)
            }
        },
        dismissButton = {
            if (download is UpdateDownload.Downloading) {
                Choice("Cancel", "update.cancel", updates::cancelDownload, isMain = false)
            } else {
                Choice("Later", "update.later", updates::later, isMain = false)
            }
        },
    )
}

@Composable
private fun Choice(text: String, tag: String, onClick: () -> Unit, isMain: Boolean = true) {
    TextButton(onClick, Modifier.testTag(tag)) {
        Text(text, style = BoomFont.button, color = if (isMain) BoomColor.accent else BoomColor.textPrimary)
    }
}

/** An open keyboard, or a text field that has the focus (with a keyboard of its own there is none on the screen). */
private fun isTyping(view: View): Boolean =
    view.onCheckIsTextEditor() || ViewCompat.getRootWindowInsets(view)?.isVisible(WindowInsetsCompat.Type.ime()) == true

internal fun percent(download: UpdateDownload.Downloading): String = "${(download.fraction * 100).toInt()}%"

internal fun failureText(reason: UpdateDownload.Reason): String = when (reason) {
    UpdateDownload.Reason.CONNECTION -> "The download broke off. Check your connection and try again."
    UpdateDownload.Reason.REFUSED -> "What arrived was not the file that was promised, so nothing of it was kept."
    UpdateDownload.Reason.STORAGE -> "The phone could not keep the file. Is there enough space?"
}
