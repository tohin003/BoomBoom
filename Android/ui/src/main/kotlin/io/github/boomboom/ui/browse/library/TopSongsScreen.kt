package io.github.boomboom.ui.browse.library

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.BarChart
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Shuffle
import androidx.compose.material.icons.outlined.RemoveCircleOutline
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import io.github.boomboom.logic.TopSharing
import io.github.boomboom.models.MusicItem
import io.github.boomboom.models.Song
import io.github.boomboom.ui.browse.PageFrame
import io.github.boomboom.ui.browse.PageTitle
import io.github.boomboom.ui.browse.downloads.SwipeToRemove
import io.github.boomboom.ui.browse.downloads.WiFiBanner
import io.github.boomboom.ui.browse.rememberPageListState
import io.github.boomboom.ui.browse.scrolledPast
import io.github.boomboom.ui.design.BoomColor
import io.github.boomboom.ui.design.BoomFont
import io.github.boomboom.ui.design.BoomMetrics
import io.github.boomboom.ui.design.ItemRow
import io.github.boomboom.ui.design.LocalAppServices
import io.github.boomboom.ui.design.MenuExtra
import io.github.boomboom.ui.design.MessageView
import io.github.boomboom.ui.design.PillButton
import io.github.boomboom.ui.design.PillStyle
import io.github.boomboom.ui.design.PlayContext
import io.github.boomboom.ui.design.RowLeading
import io.github.boomboom.ui.sound.SoundSwitchKnob

private const val REMOVE_LABEL = "Remove from Top 100"

/**
 * "My Top 100": the songs the listener plays most, ranked, and kept on the phone by themselves once the listener
 * switches that on. The list is counted on the phone, so it opens with no connection and signed out; the listener's
 * other devices are asked for their plays when it opens.
 */
@Composable
fun TopSongsScreen() {
    val services = LocalAppServices.current
    val listening by services.listening.state.collectAsState()
    val downloads by services.downloads.state.collectAsState()
    val list = rememberPageListState()
    val isTitleShown by list.scrolledPast(40.dp)
    val top = remember(listening, downloads) { listening.top(downloads) }
    val songs = top.map { it.song }
    // A song the listener downloaded themselves stays in the list whatever is kept out.
    val standalone = downloads.items.filter { it.isStandalone }.map { it.id }.toSet()

    LaunchedEffect(services) { services.topSharing?.lookSoon() }

    PageFrame(ListeningShelves.TOP_TITLE, isTitleShown) {
        LazyColumn(
            Modifier
                .fillMaxSize()
                .testTag("top100.list"),
            state = list,
            contentPadding = PaddingValues(bottom = 24.dp),
        ) {
            item(key = "header") { Header(songs, TopProgress.of(top, downloads)) }
            if (top.isEmpty()) {
                item(key = "empty") {
                    MessageView(
                        "Nothing here yet", message = "Play some songs and your top 100 builds itself.",
                        icon = Icons.Filled.BarChart, modifier = Modifier.padding(top = 0.dp),
                    )
                }
            } else {
                itemsIndexed(top, key = { _, listen -> "song:" + listen.id }, contentType = { _, _ -> "song" }) { index, listen ->
                    // Not `downloads.remove`: the next play would bring the song back. Kept out, it stays out.
                    val removal: (() -> Unit)? = if (listen.id in standalone) null else ({ services.listening.keepOut(listen.id) })
                    SwipeToRemove(
                        enabled = removal != null, onRemove = { removal?.invoke() }, label = REMOVE_LABEL,
                        modifier = Modifier
                            .animateItem(fadeInSpec = null)
                            .testTag("top100.swipe"),
                    ) {
                        ItemRow(
                            MusicItem.OfSong(listen.song.copy(playsText = TopSongsText.plays(listen.plays))),
                            leading = RowLeading.Rank(index + 1),
                            context = PlayContext.InList(songs, ListeningShelves.topSource),
                            showsKind = false,
                            menuExtras = removal?.let {
                                listOf(MenuExtra(REMOVE_LABEL, Icons.Outlined.RemoveCircleOutline, "menu.removeFromTop", isDestructive = true, action = it))
                            } ?: emptyList(),
                        )
                    }
                }
            }
            item(key = "footer") {
                val session by services.session.state.collectAsState()
                Text(
                    TopSongsText.footer(services.topSharing?.let { TopSharing.status(listening, session) }, System.currentTimeMillis()),
                    style = BoomFont.caption, color = BoomColor.textTertiary,
                    modifier = Modifier
                        .padding(horizontal = BoomMetrics.margin, vertical = 20.dp)
                        .testTag("top100.footer"),
                )
            }
        }
    }
}

@Composable
private fun Header(songs: List<Song>, progress: TopProgress) {
    val services = LocalAppServices.current
    val listening by services.listening.state.collectAsState()
    val downloads by services.downloads.state.collectAsState()
    val keeps = listening.keepsTopDownloaded
    val hasSongs = songs.isNotEmpty()
    val side = Modifier.padding(horizontal = BoomMetrics.margin)

    Column(Modifier.fillMaxWidth().padding(top = 4.dp, bottom = 12.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        PageTitle(ListeningShelves.TOP_TITLE)
        Text(
            if (keeps) "Your most played songs, kept on this phone." else "Your most played songs.",
            style = BoomFont.itemSubtitle, color = BoomColor.textSecondary, modifier = side.testTag("top100.subtitle"),
        )
        Row(side, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            PillButton(
                "Play", { services.player.play(songs, startAt = 0, source = ListeningShelves.topSource, shuffled = false) },
                Modifier.testTag("top100.play"), style = PillStyle.FILLED, icon = Icons.Filled.PlayArrow, enabled = hasSongs,
            )
            PillButton(
                "Shuffle",
                {
                    services.player.play(
                        songs, startAt = songs.indices.randomOrNull() ?: 0, source = ListeningShelves.topSource, shuffled = true,
                    )
                },
                Modifier.testTag("top100.shuffle"), style = PillStyle.TONAL, icon = Icons.Filled.Shuffle, enabled = hasSongs,
            )
        }
        Column(
            side
                .fillMaxWidth()
                .background(BoomColor.surface, RoundedCornerShape(BoomMetrics.cardRadius))
                .padding(horizontal = 14.dp),
        ) {
            TopSwitch("Keep on this phone", null, "top100.keep", keeps) { services.listening.keepsTopDownloaded = it }
            if (services.topSharing != null) {
                HorizontalDivider(thickness = 0.5.dp, color = BoomColor.separator)
                TopSwitch(
                    "Same list on all my devices", "Makes a private playlist in your own YouTube Music account",
                    "top100.share", listening.sharesTop,
                ) { services.listening.sharesTop = it }
            }
            HorizontalDivider(thickness = 0.5.dp, color = BoomColor.separator)
            TopSwitch(
                "Download over mobile data", "The same setting as in Settings. It applies to all downloads, not only this list.",
                "top100.mobileData", downloads.isMobileDataAllowed,
            ) { services.downloads.isMobileDataAllowed = it }
        }
        progress.progressLine(keeps)?.let { line ->
            Row(
                side
                    .semantics(mergeDescendants = true) {}
                    .testTag("top100.progress"),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                if (keeps && progress.pending > 0 && !downloads.isWaitingForWiFi) {
                    CircularProgressIndicator(
                        color = BoomColor.accent, strokeWidth = 2.dp, modifier = Modifier.size(12.dp).testTag("top100.spinner"),
                    )
                }
                Text(line, style = BoomFont.itemSubtitle.copy(fontFeatureSettings = "tnum"), color = BoomColor.textSecondary)
            }
        }
        if (keeps && downloads.isWaitingForWiFi) Column(side) { WiFiBanner(null) }
    }
}

/** A row of the switches card: a title, an optional line under it, and the drawn switch. */
@Composable
private fun TopSwitch(title: String, detail: String?, tag: String, isOn: Boolean, onChange: (Boolean) -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            .toggleable(isOn, role = Role.Switch, onValueChange = onChange)
            .testTag(tag)
            .padding(vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, style = BoomFont.itemTitle, color = BoomColor.textPrimary)
            if (detail != null) Text(detail, style = BoomFont.caption, color = BoomColor.textTertiary)
        }
        SoundSwitchKnob(isOn)
    }
}
