package io.github.boomboom.ui.sound

import android.content.ClipData
import android.content.ClipboardManager
import android.net.Uri
import android.provider.OpenableColumns
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import io.github.boomboom.logic.EqualizerStore
import io.github.boomboom.logic.EqualizerText
import io.github.boomboom.ui.design.BoomColor
import io.github.boomboom.ui.design.BoomFont

private data class Notice(val title: String, val text: String?)

/** A headphone correction in (AutoEq's ParametricEq text, from a file or the clipboard) and the points out. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun SoundImport(equalizer: EqualizerStore, hasPoints: Boolean) {
    val context = LocalContext.current
    var notice by remember { mutableStateOf<Notice?>(null) }
    fun clipboard() = context.getSystemService(ClipboardManager::class.java)
    fun read(data: ByteArray, fileName: String?) {
        notice = try {
            val result = equalizer.importPreset(data, fileName)
            Notice("Imported “${result.preset.name}”", result.note)
        } catch (failure: EqualizerText.Failure) {
            Notice("This could not be imported", failure.message)
        }
    }
    val files = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri: Uri? ->
        if (uri == null) return@rememberLauncherForActivityResult
        val content = context.contentResolver
        val data = runCatching {
            // A correction is a few hundred bytes; a film picked by mistake is not read whole.
            content.openInputStream(uri)?.use { it.readNBytesCompat(64 * 1024) }
        }.getOrNull()
        val name = runCatching {
            content.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { if (it.moveToFirst()) it.getString(0) else null }
        }.getOrNull()
        if (data == null) notice = Notice("This could not be imported", "The file could not be read.") else read(data, name)
    }

    Column(Modifier.fillMaxWidth()) {
        FlowRow(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            TextButton({ files.launch(arrayOf("text/*", "application/octet-stream")) }, Modifier.testTag("sound.import.file")) {
                Text("Import from a file", style = BoomFont.button)
            }
            TextButton(
                {
                    val text = clipboard()?.primaryClip?.getItemAt(0)?.coerceToText(context)?.toString()
                    if (text.isNullOrBlank()) {
                        notice = Notice("This could not be imported", "Copy the text of a ParametricEq file first.")
                    } else {
                        read(text.toByteArray(), null)
                    }
                },
                Modifier.testTag("sound.import.paste"),
            ) { Text("Paste", style = BoomFont.button) }
            if (hasPoints) {
                TextButton(
                    { clipboard()?.setPrimaryClip(ClipData.newPlainText("ParametricEQ", equalizer.pointsAsText)) },
                    Modifier.testTag("sound.export.copy"),
                ) { Text("Copy as text", style = BoomFont.button) }
            }
        }
        Text(
            "Headphone corrections: Equalizer APO ParametricEq files, as autoeq.app gives them.",
            style = BoomFont.caption, color = BoomColor.textTertiary,
        )
    }

    notice?.let { shown ->
        AlertDialog(
            onDismissRequest = { notice = null },
            containerColor = BoomColor.surfaceRaised,
            title = { Text(shown.title, style = BoomFont.sectionTitle) },
            text = shown.text?.let { { Text(it, style = BoomFont.itemSubtitle) } },
            confirmButton = {
                TextButton({ notice = null }, Modifier.testTag("sound.import.ok")) { Text("OK") }
            },
            modifier = Modifier.testTag("sound.import.notice"),
        )
    }
}

private fun java.io.InputStream.readNBytesCompat(limit: Int): ByteArray {
    val buffer = ByteArray(limit)
    var size = 0
    while (size < limit) {
        val read = read(buffer, size, limit - size)
        if (read < 0) break
        size += read
    }
    return buffer.copyOf(size)
}

@Composable
internal fun ReplaceSoundDialog(name: String, onSave: () -> Unit, onReplace: () -> Unit, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = BoomColor.surfaceRaised,
        title = { Text("Your sound is not saved", style = BoomFont.sectionTitle) },
        text = { Text("“$name” would take its place, and nothing would bring it back.", style = BoomFont.itemSubtitle) },
        confirmButton = {
            Column {
                TextButton(onSave, Modifier.testTag("sound.replace.save")) { Text("Save it first") }
                TextButton(onReplace, Modifier.testTag("sound.replace.confirm")) { Text("Replace it", color = BoomColor.destructive) }
                TextButton(onDismiss, Modifier.testTag("sound.replace.cancel")) { Text("Cancel") }
            }
        },
        modifier = Modifier.testTag("sound.replace"),
    )
}
