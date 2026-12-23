package io.github.boomboom.ui.design

import android.content.Context
import android.graphics.Bitmap
import android.util.LruCache
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.graphics.asImageBitmap
import coil3.SingletonImageLoader
import coil3.request.ImageRequest
import coil3.request.SuccessResult
import coil3.request.allowHardware
import coil3.toBitmap
import io.github.boomboom.models.Artwork
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sin

/** One colour, as sRGB components in 0..1. */
internal data class Swatch(val red: Double, val green: Double, val blue: Double) {
    /** Relative luminance (WCAG), 0 for black and 1 for white. */
    val luminance: Double get() = 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)

    /** The colour with its hue kept and no more light than [most]. */
    fun darkened(most: Double): Swatch {
        val share = min(1.0, most / luminance.coerceAtLeast(0.0001))
        return Swatch(encoded(linear(red) * share), encoded(linear(green) * share), encoded(linear(blue) * share))
    }

    companion object {
        private fun linear(c: Double) = if (c <= 0.04045) c / 12.92 else ((c + 0.055) / 1.055).pow(2.4)
        private fun encoded(c: Double) = if (c <= 0.0031308) c * 12.92 else 1.055 * c.pow(1 / 2.4) - 0.055

        fun hsv(hue: Double, saturation: Double, value: Double): Swatch {
            val sector = (hue % 360 + 360) % 360 / 60
            val fraction = sector - sector.toInt()
            val p = value * (1 - saturation)
            val q = value * (1 - saturation * fraction)
            val t = value * (1 - saturation * (1 - fraction))
            return when (sector.toInt()) {
                0 -> Swatch(value, t, p)
                1 -> Swatch(q, value, p)
                2 -> Swatch(p, value, t)
                3 -> Swatch(p, q, value)
                4 -> Swatch(t, p, value)
                else -> Swatch(value, p, q)
            }
        }
    }
}

/** The colours a cover is made of, the one that fills most of it first (the iPhone app's CoverPalette). */
internal object CoverPalette {
    private const val BINS = 72

    /** The hues are averaged as vectors, so reds either side of 0° meet at 0°, not at 180°. */
    private class Mean {
        var weight = 0.0
        private var x = 0.0
        private var y = 0.0
        private var saturations = 0.0

        fun add(hue: Double, saturation: Double, by: Double) {
            weight += by
            x += cos(hue * PI / 180) * saturation * by
            y += sin(hue * PI / 180) * saturation * by
            saturations += saturation * by
        }

        fun merge(other: Mean) {
            weight += other.weight
            x += other.x
            y += other.y
            saturations += other.saturations
        }

        val hue: Double get() = (atan2(y, x) * 180 / PI).let { if (it < 0) it + 360 else it }
        val saturation: Double get() = if (weight > 0) saturations / weight else 0.0
    }

    /** One to five colours of [pixels] (ARGB). None when there is nothing to see in them. */
    fun colors(pixels: IntArray): List<Swatch> {
        val tint = Mean()
        var light = 0.0
        val bins = Array(BINS) { Mean() }
        var seen = 0
        for (pixel in pixels) {
            if (pixel ushr 24 < 128) continue
            seen += 1
            val red = (pixel shr 16 and 0xFF) / 255.0
            val green = (pixel shr 8 and 0xFF) / 255.0
            val blue = (pixel and 0xFF) / 255.0
            val value = maxOf(red, green, blue)
            val range = value - minOf(red, green, blue)
            val saturation = if (value > 0) range / value else 0.0
            val hue = when {
                range == 0.0 -> 0.0
                value == red -> ((green - blue) / range * 60 + 360) % 360
                value == green -> (2 + (blue - red) / range) * 60
                else -> (4 + (red - green) / range) * 60
            }
            // From a trace of colour to a clear one; a tint and what noise leaves in black stay out.
            val color = if (saturation < 0.18) 0.0 else ((saturation * value - 0.05) / 0.08).coerceIn(0.0, 1.0)
            if (color > 0) bins[(hue / 360 * BINS).toInt() % BINS].add(hue, saturation, color)
            if (color < 1 && value >= 0.3) {
                light += 1 - color
                tint.add(hue, saturation, 1 - color)
            }
        }
        if (seen == 0) return emptyList()
        val colored = bins.sumOf { it.weight }
        val white = Swatch.hsv(tint.hue, min(tint.saturation, 0.15), 0.98)
        if (colored < 0.01 * seen || colored < 0.05 * light) {
            return listOf(white, Swatch.hsv(tint.hue, min(tint.saturation, 0.15), 0.8))
        }
        val groups = clusters(bins)
        val found = groups.mapTo(ArrayList()) { lifted(it.hue, it.saturation) }
        // Beside real colours white counts only where it is most of what is seen.
        if (light > 2.5 * colored) found.add(0, white)
        // One hue only: a paler shade of it keeps the page from being flat.
        if (found.size == 1) found += Swatch.hsv(groups[0].hue, min(groups[0].saturation, 0.92) * 0.5, 1.0)
        return found.take(5)
    }

    /**
     * Up to five groups of hues around the fullest parts of the circle, the largest first. Every coloured pixel belongs
     * to the nearest; a group under a twentieth of them joins its neighbours.
     */
    private fun clusters(bins: Array<Mean>): List<Mean> {
        fun distance(a: Int, b: Int) = min(abs(a - b), BINS - abs(a - b))
        // 35° at a time, so that a hue spread over several bins is not split.
        val fullness = bins.indices.map { index -> (-3..3).sumOf { bins[(index + it + BINS) % BINS].weight } }
        val peaks = ArrayList<Int>()
        for (index in bins.indices.sortedByDescending { fullness[it] }) {
            if (peaks.size < 5 && fullness[index] > 0 && peaks.all { distance(it, index) >= 8 }) peaks += index
        }
        val total = bins.sumOf { it.weight }
        while (true) {
            val groups = peaks.map { Mean() }
            for (index in bins.indices) groups[peaks.indices.minBy { distance(peaks[it], index) }].merge(bins[index])
            val smallest = groups.indices.minBy { groups[it].weight }
            if (groups.size == 1 || groups[smallest].weight >= 0.05 * total) return groups.sortedByDescending { it.weight }
            peaks.removeAt(smallest)
        }
    }

    /** The hue at full brightness, then paler until it reads as light on black (a pure blue is too dark to glow). */
    private fun lifted(hue: Double, saturation: Double): Swatch {
        var own = min(saturation, 0.92)
        var swatch = Swatch.hsv(hue, own, 0.98)
        while (swatch.luminance < 0.18 && own > 0.3) {
            own -= 0.05
            swatch = Swatch.hsv(hue, own, 0.98)
        }
        return swatch
    }
}

/**
 * The still picture behind a page, made of its cover's own colours: a few dark tones that run into each other, worked
 * out once per cover off the main thread and then only stretched.
 */
internal object CoverBackdrop {
    /**
     * The most light (WCAG luminance) each of the nine tones may have, row by row: darker towards the foot, where the
     * controls are. White at 70% keeps 4.5:1 up to 0.09, and at 60% up to 0.06.
     */
    private val mostLight = doubleArrayOf(0.07, 0.06, 0.07, 0.055, 0.05, 0.055, 0.03, 0.025, 0.03)
    private val grey = Swatch(0.5, 0.5, 0.53)
    const val WIDTH = 24
    const val HEIGHT = 48

    /** What shows without a cover, or before its colours are known: greys, since yellow means "on". */
    val plain: ImageBitmap by lazy { bitmap(emptyList()) }

    private val made = LruCache<String, ImageBitmap>(12)

    /** The picture for [artwork] if it was worked out before. */
    fun ready(artwork: Artwork?): ImageBitmap? = artwork?.url(PIXELS)?.let { made[it] }

    /** The picture for [artwork]; [plain] when there is no cover or it cannot be fetched. */
    suspend fun load(context: Context, artwork: Artwork?): ImageBitmap {
        val url = artwork?.url(PIXELS) ?: return plain
        made[url]?.let { return it }
        val cover = PreviewArt.bitmap(url)?.asAndroidBitmap() ?: fetch(context, url) ?: return plain
        return withContext(Dispatchers.Default) {
            val small = Bitmap.createScaledBitmap(cover, 48, 48, true)
            val pixels = IntArray(48 * 48)
            small.getPixels(pixels, 0, 48, 0, 0, 48, 48)
            bitmap(CoverPalette.colors(pixels))
        }.also { made.put(url, it) }
    }

    private suspend fun fetch(context: Context, url: String): Bitmap? = try {
        val request = ImageRequest.Builder(context).data(url).allowHardware(false).build()
        (SingletonImageLoader.get(context).execute(request) as? SuccessResult)?.image?.toBitmap()
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (failure: Exception) {
        null
    }

    private fun bitmap(palette: List<Swatch>): ImageBitmap =
        Bitmap.createBitmap(pixels(palette), WIDTH, HEIGHT, Bitmap.Config.ARGB_8888).asImageBitmap()

    /** The palette's first three colours spread over nine points, each darkened, and blended smoothly in between. */
    fun pixels(palette: List<Swatch>): IntArray {
        val colors = palette.ifEmpty { listOf(grey) }
        val (a, b, c) = List(3) { colors[it % colors.size] }
        val tones = listOf(a, b, a, b, c, a, c, a, b).mapIndexed { index, tone -> tone.darkened(mostLight[index]) }
        return IntArray(WIDTH * HEIGHT) { index ->
            val x = 2.0 * (index % WIDTH) / (WIDTH - 1)
            val y = 2.0 * (index / WIDTH) / (HEIGHT - 1)
            val column = min(x.toInt(), 1)
            val row = min(y.toInt(), 1)
            val across = smooth(x - column)
            val down = smooth(y - row)
            fun blend(part: (Swatch) -> Double): Int {
                val top = part(tones[row * 3 + column]) * (1 - across) + part(tones[row * 3 + column + 1]) * across
                val below = part(tones[row * 3 + column + 3]) * (1 - across) + part(tones[row * 3 + column + 4]) * across
                return ((top * (1 - down) + below * down) * 255).roundToInt().coerceIn(0, 255)
            }
            0xFF shl 24 or (blend(Swatch::red) shl 16) or (blend(Swatch::green) shl 8) or blend(Swatch::blue)
        }
    }

    private fun smooth(t: Double) = t * t * (3 - 2 * t)

    private const val PIXELS = 96
}
