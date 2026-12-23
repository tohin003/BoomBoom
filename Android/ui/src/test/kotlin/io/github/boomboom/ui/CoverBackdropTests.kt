package io.github.boomboom.ui

import io.github.boomboom.ui.design.CoverBackdrop
import io.github.boomboom.ui.design.CoverPalette
import io.github.boomboom.ui.design.Swatch
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** The picture behind Now Playing: words stay readable on it whatever the cover, and it keeps the cover's colours. */
class CoverBackdropTests {
    private fun cover(vararg colors: Long) = IntArray(48 * 48) { colors[it * colors.size / (48 * 48)].toInt() }

    private fun swatch(pixel: Int) =
        Swatch((pixel shr 16 and 0xFF) / 255.0, (pixel shr 8 and 0xFF) / 255.0, (pixel and 0xFF) / 255.0)

    /** The least contrast that white words at [alpha] have anywhere on the picture. */
    private fun leastContrast(pixels: IntArray, alpha: Double): Double = pixels.minOf { pixel ->
        val back = swatch(pixel)
        fun over(part: Double) = alpha + part * (1 - alpha)
        (Swatch(over(back.red), over(back.green), over(back.blue)).luminance + 0.05) / (back.luminance + 0.05)
    }

    private fun picture(vararg colors: Long) = CoverBackdrop.pixels(CoverPalette.colors(cover(*colors)))

    @Test
    fun quietWordsAreReadableOnEveryCover() {
        val covers = mapOf(
            "white" to picture(0xFFFFFFFF),
            "black" to picture(0xFF000000),
            "yellow" to picture(0xFFFFE600),
            "cyan and white" to picture(0xFF00FFFF, 0xFFFFFFFF),
            "red, green and blue" to picture(0xFFFF0000, 0xFF00FF00, 0xFF0000FF),
            "no cover" to CoverBackdrop.pixels(CoverPalette.colors(IntArray(48 * 48))),
        )
        for ((name, pixels) in covers) {
            val contrast = leastContrast(pixels, alpha = 0.7)
            assertTrue("$name: $contrast", contrast >= 4.5)
        }
    }

    @Test
    fun aCoverKeepsItsOwnColour() {
        val red = swatch(picture(0xFFD01010)[0])
        assertTrue("$red", red.red > 2 * red.blue && red.red > 2 * red.green)
        val blue = swatch(picture(0xFF1030D0)[0])
        assertTrue("$blue", blue.blue > 1.5 * blue.red)
    }

    @Test
    fun aCoverWithoutColourStaysGrey() {
        for (pixel in picture(0xFFFFFFFF, 0xFF808080, 0xFF000000)) {
            val tone = swatch(pixel)
            assertEquals(tone.red, tone.blue, 0.02)
        }
    }
}
