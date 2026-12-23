package io.github.boomboom.ui.sound

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.systemGestureExclusion
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.setProgress
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import io.github.boomboom.logic.EqualizerMode
import io.github.boomboom.logic.EqualizerPoint
import io.github.boomboom.logic.EqualizerStore
import io.github.boomboom.ui.design.BoomColor
import io.github.boomboom.ui.design.BoomFont
import java.util.Locale
import java.util.UUID
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.hypot
import kotlin.math.ln
import kotlin.math.log10
import kotlin.math.pow
import kotlin.math.roundToInt

internal fun kindName(kind: EqualizerPoint.Kind): String = when (kind) {
    EqualizerPoint.Kind.BELL -> "Bell"
    EqualizerPoint.Kind.LOW_SHELF -> "Low shelf"
    EqualizerPoint.Kind.HIGH_SHELF -> "High shelf"
    EqualizerPoint.Kind.LOW_CUT -> "Low cut"
    EqualizerPoint.Kind.HIGH_CUT -> "High cut"
    EqualizerPoint.Kind.NOTCH -> "Notch"
}

internal fun hertz(frequency: Double): String =
    if (frequency < 999.5) "${frequency.roundToInt()} Hz" else "%.1f kHz".format(Locale.ROOT, frequency / 1000)

/** The graph's reach in decibels: 12, or the next six that holds the curve and every dot. */
internal fun graphRange(curve: List<Double>, points: List<EqualizerPoint>): Double {
    val most = maxOf(curve.maxOfOrNull { abs(it) } ?: 0.0, points.maxOfOrNull { abs(shownGain(it)).toDouble() } ?: 0.0)
    return (ceil(most / 6 - 0.01) * 6).coerceIn(GraphScale.RANGE, 24.0)
}

private fun shownGain(point: EqualizerPoint): Float = if (point.kind.hasGain) point.gain else 0f

@Composable
internal fun ModeSwitch(mode: EqualizerMode, onMode: (EqualizerMode) -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            .background(BoomColor.surface, RoundedCornerShape(14.dp))
            .padding(3.dp),
    ) {
        for ((value, label) in listOf(EqualizerMode.GRAPHIC to "Ten bands", EqualizerMode.PARAMETRIC to "Points")) {
            val isOn = value == mode
            Box(
                Modifier
                    .weight(1f)
                    .heightIn(min = 48.dp)
                    .background(if (isOn) BoomColor.accent else BoomColor.surface, RoundedCornerShape(12.dp))
                    .selectable(isOn, role = Role.Tab) { onMode(value) }
                    .testTag("sound.mode.${value.name.lowercase()}"),
                contentAlignment = Alignment.Center,
            ) { Text(label, style = BoomFont.button, color = if (isOn) BoomColor.onAccent else BoomColor.textPrimary) }
        }
    }
}

/**
 * The points on the graph. A finger that lands on a dot drags it (and the page stays put); anywhere else is left to the
 * page, where a tap lets the chosen dot go and a double tap puts a new one.
 *
 * @param onDrag True while a dot is held, so the graph keeps its scale under the finger.
 */
@Composable
internal fun PointLayer(
    points: List<EqualizerPoint>,
    chosen: UUID?,
    range: Double,
    equalizer: EqualizerStore,
    onChoose: (UUID?) -> Unit,
    onDrag: (Boolean) -> Unit,
) {
    val latestPoints by rememberUpdatedState(points)
    val latestRange by rememberUpdatedState(range)
    val latestChoose by rememberUpdatedState(onChoose)
    val latestDrag by rememberUpdatedState(onDrag)
    val haptics = rememberSoundHaptics()

    BoxWithConstraints(
        Modifier
            .fillMaxSize()
            .systemGestureExclusion()
            .pointerInput(Unit) {
                var lastTap = Long.MIN_VALUE / 2
                var lastTapped: UUID? = null
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false)
                    val scale = GraphScale(size.width.toFloat(), size.height.toFloat(), 10.dp.toPx(), latestRange)
                    fun distance(point: EqualizerPoint) = hypot(
                        scale.x(point.frequency) - down.position.x, scale.y(shownGain(point).toDouble()) - down.position.y,
                    )
                    val held = latestPoints.minByOrNull(::distance)?.takeIf { distance(it) <= 26.dp.toPx() }
                    if (held != null) {
                        down.consume()
                        latestChoose(held.id)
                        latestDrag(true)
                    }
                    var moved = false
                    try {
                        while (true) {
                            val change = awaitPointerEvent().changes.firstOrNull { it.id == down.id } ?: break
                            val by = change.position - down.position
                            if (hypot(by.x, by.y) > viewConfiguration.touchSlop) moved = true
                            if (!change.pressed) {
                                // A lift somebody else consumed is the page's scroll ending, not a tap.
                                if (!moved && (held != null || !change.isConsumed)) {
                                    val isDouble = lastTapped == held?.id &&
                                        change.uptimeMillis - lastTap < viewConfiguration.doubleTapTimeoutMillis
                                    lastTap = if (isDouble) Long.MIN_VALUE / 2 else change.uptimeMillis
                                    lastTapped = held?.id
                                    if (held != null) {
                                        if (isDouble) equalizer.setPoint(held.with(gain = 0f))
                                    } else if (isDouble) {
                                        val span = GraphScale.MAX_FREQUENCY / GraphScale.MIN_FREQUENCY
                                        val frequency = GraphScale.MIN_FREQUENCY * span.pow((down.position.x / size.width).toDouble())
                                        val half = size.height / 2f
                                        val gain = (half - down.position.y) / (half - 10.dp.toPx()) * latestRange
                                        equalizer.addPoint(EqualizerPoint(frequency = frequency, gain = gain.toFloat()))
                                            ?.let { latestChoose(it.id) }
                                    } else {
                                        latestChoose(null)
                                    }
                                }
                                if (held != null) change.consume()
                                break
                            }
                            if (held != null && moved) {
                                change.consume()
                                val span = ln(GraphScale.MAX_FREQUENCY / GraphScale.MIN_FREQUENCY)
                                val frequency = held.frequency * kotlin.math.exp(by.x / size.width * span)
                                var gain = held.gain - by.y / (size.height / 2f - 10.dp.toPx()) * latestRange.toFloat()
                                gain = if (abs(gain) < 0.25f) 0f else (gain * 10).roundToInt() / 10f
                                val now = latestPoints.firstOrNull { it.id == held.id } ?: break
                                if (held.kind.hasGain && gain == 0f && now.gain != 0f) haptics.detent()
                                equalizer.setPoint(now.with(frequency = frequency, gain = if (held.kind.hasGain) gain else now.gain))
                            }
                        }
                    } finally {
                        if (held != null) latestDrag(false)
                    }
                }
            }
            .testTag("sound.points"),
    ) {
        val width = constraints.maxWidth.toFloat()
        val height = constraints.maxHeight.toFloat()
        val scale = with(androidx.compose.ui.platform.LocalDensity.current) { GraphScale(width, height, 10.dp.toPx(), range) }
        points.forEachIndexed { index, point ->
            val isChosen = point.id == chosen
            fun move(octaves: Double) = equalizer.setPoint(point.with(frequency = point.frequency * 2.0.pow(octaves)))
            Box(
                Modifier
                    .offset {
                        val half = 24.dp.roundToPx()
                        IntOffset(
                            scale.x(point.frequency).roundToInt() - half,
                            scale.y(shownGain(point).toDouble()).roundToInt() - half,
                        )
                    }
                    .size(48.dp)
                    .semantics {
                        contentDescription = "Point ${index + 1}, ${kindName(point.kind)}, ${hertz(point.frequency)}" +
                            if (point.isEnabled) "" else ", off"
                        if (point.kind.hasGain) {
                            stateDescription = "${faderReadout(point.gain)} dB"
                            progressBarRangeInfo = ProgressBarRangeInfo(point.gain, EqualizerPoint.GAIN_RANGE, steps = 71)
                            setProgress { equalizer.setPoint(point.with(gain = (it * 2).roundToInt() / 2f)); true }
                        }
                        onClick("Choose") { onChoose(point.id); true }
                        customActions = listOf(
                            CustomAccessibilityAction("Higher frequency") { move(1.0 / 6); true },
                            CustomAccessibilityAction("Lower frequency") { move(-1.0 / 6); true },
                            CustomAccessibilityAction("Delete") { equalizer.removePoint(point.id); true },
                        )
                    }
                    .testTag("sound.point.$index"),
                contentAlignment = Alignment.Center,
            ) {
                val tint = if (point.isEnabled) BoomColor.accent else BoomColor.textTertiary
                if (isChosen) Box(Modifier.size(28.dp).background(tint.copy(alpha = 0.25f), RoundedCornerShape(50)))
                Box(
                    Modifier.size(if (isChosen) 16.dp else 12.dp).background(tint, RoundedCornerShape(50)),
                )
            }
        }
    }
}

/** Under the graph: what can be done with the chosen dot, and with the dots as a whole. */
@Composable
internal fun PointControls(
    points: List<EqualizerPoint>,
    chosen: UUID?,
    hasOwnPoints: Boolean,
    equalizer: EqualizerStore,
    onChoose: (UUID?) -> Unit,
) {
    val index = points.indexOfFirst { it.id == chosen }
    Column(Modifier.fillMaxWidth().testTag("sound.pointControls"), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (index < 0) {
            Text(
                "Drag a dot to shape the sound. Tap it for its settings, or double tap the graph to add one.",
                style = BoomFont.caption, color = BoomColor.textSecondary,
            )
        } else {
            ChosenPoint(index, points[index], equalizer, onChoose)
        }
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            TextButton(
                { equalizer.addPoint()?.let { onChoose(it.id) } },
                Modifier.testTag("sound.point.add"), enabled = points.size < EqualizerPoint.LIMIT,
            ) { Text("Add point", style = BoomFont.button) }
            Text(
                "${points.size} of ${EqualizerPoint.LIMIT}", style = BoomFont.caption, color = BoomColor.textTertiary,
                textAlign = TextAlign.End, modifier = Modifier.weight(1f).testTag("sound.point.count"),
            )
        }
        if (hasOwnPoints) {
            TextButton({ onChoose(null); equalizer.startAgainFromBands() }, Modifier.testTag("sound.startAgain")) {
                Text("Start again from the sliders", style = BoomFont.button)
            }
        }
    }
}

@Composable
private fun ChosenPoint(index: Int, point: EqualizerPoint, equalizer: EqualizerStore, onChoose: (UUID?) -> Unit) {
    var isPickingKind by remember { mutableStateOf(false) }
    val figures = hertz(point.frequency) + if (point.kind.hasGain) " · ${faderReadout(point.gain)} dB" else ""
    Column(Modifier.fillMaxWidth().background(BoomColor.surface, RoundedCornerShape(16.dp)).padding(horizontal = 12.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Box {
                Text(
                    "${kindName(point.kind)} ▾", style = BoomFont.button, color = BoomColor.accent,
                    modifier = Modifier
                        .clickable(role = Role.DropdownList) { isPickingKind = true }
                        .heightIn(min = 48.dp)
                        .padding(vertical = 14.dp)
                        .testTag("sound.point.kind"),
                )
                DropdownMenu(isPickingKind, { isPickingKind = false }) {
                    for (kind in EqualizerPoint.Kind.entries) {
                        DropdownMenuItem(
                            text = { Text(kindName(kind)) },
                            onClick = { isPickingKind = false; equalizer.setPoint(point.with(kind = kind)) },
                            modifier = Modifier.testTag("sound.point.kind.${kind.name}"),
                        )
                    }
                }
            }
            Text(
                figures, style = BoomFont.itemSubtitle, color = BoomColor.textPrimary, textAlign = TextAlign.End,
                modifier = Modifier.weight(1f).testTag("sound.point.figures"),
            )
        }
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            val q = "%.2f".format(Locale.ROOT, point.q)
            Text("Q $q", style = BoomFont.caption, color = BoomColor.textSecondary)
            Slider(
                value = log10(point.q),
                onValueChange = { equalizer.setPoint(point.with(q = 10f.pow(it))) },
                valueRange = log10(EqualizerPoint.Q_RANGE.start)..log10(EqualizerPoint.Q_RANGE.endInclusive),
                colors = SliderDefaults.colors(thumbColor = BoomColor.accent, activeTrackColor = BoomColor.accent, inactiveTrackColor = BoomColor.surfaceRaised),
                modifier = Modifier
                    .weight(1f)
                    .padding(start = 12.dp)
                    .semantics { contentDescription = "Width, Q"; stateDescription = "Q $q" }
                    .testTag("sound.point.q"),
            )
        }
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text("On", style = BoomFont.button, color = BoomColor.textPrimary)
            Switch(
                point.isEnabled, { equalizer.setPoint(point.with(isEnabled = it)) },
                colors = SwitchDefaults.colors(checkedTrackColor = BoomColor.accent, checkedThumbColor = BoomColor.textPrimary),
                modifier = Modifier.padding(start = 12.dp).testTag("sound.point.on"),
            )
            Box(Modifier.weight(1f))
            TextButton(
                { onChoose(null); equalizer.removePoint(point.id) },
                Modifier.testTag("sound.point.delete"),
            ) { Text("Delete point ${index + 1}", style = BoomFont.button, color = BoomColor.destructive) }
        }
    }
}
