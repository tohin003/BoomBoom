package io.github.boomboom.ui

import android.content.ClipData
import android.content.ClipboardManager
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.doubleClick
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTouchInput
import io.github.boomboom.logic.AppServices
import io.github.boomboom.logic.EqualizerMode
import io.github.boomboom.logic.EqualizerPoint
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** The points on the graph, Full Sound and the import of a headphone correction. */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = PHONE)
class SoundPointsTests : PlayerTest() {
    private lateinit var services: AppServices
    private val equalizer get() = services.equalizer
    private val points get() = equalizer.settings.points

    private fun open(setUp: AppServices.() -> Unit = {}) {
        services = playerServices()
        services.setUp()
        showSound(services)
    }

    private fun tap(tag: String) {
        compose.onNodeWithTag(tag).performScrollTo().performClick()
        compose.waitForIdle()
    }

    private fun copy(text: String) {
        RuntimeEnvironment.getApplication().getSystemService(ClipboardManager::class.java)
            .setPrimaryClip(ClipData.newPlainText("", text))
    }

    @Test
    fun theSwitchChangesBetweenTheTenBandsAndThePoints() {
        open()
        compose.onNodeWithTag("sound.point.0").assertDoesNotExist()
        tap("sound.mode.parametric")
        assertEquals(EqualizerMode.PARAMETRIC, equalizer.settings.mode)
        assertEquals(5, points.size)
        compose.onNodeWithTag("sound.point.4").assertExists()
        compose.onNodeWithTag("sound.faders").assertDoesNotExist()
        tap("sound.mode.graphic")
        compose.onNodeWithTag("sound.faders").assertExists()
        compose.onNodeWithTag("sound.point.0").assertDoesNotExist()
    }

    @Test
    fun draggingADotMovesItsFrequencyAndGainAndThePageStaysPut() {
        open { equalizer.setMode(EqualizerMode.PARAMETRIC) }
        val before = points[1]
        compose.onNodeWithTag("sound.point.1").performTouchInput {
            down(center)
            repeat(6) { moveBy(Offset(10f, -10f)) }
            up()
        }
        compose.waitForIdle()
        assertTrue("higher", points[1].frequency > before.frequency)
        assertTrue("louder", points[1].gain > before.gain)
        assertEquals(before.id, points[1].id)
        assertEquals(0, soundScroll.value)
        compose.onNodeWithTag("sound.point.figures").assertExists()
    }

    @Test
    fun aDoubleTapAddsADotAndDeleteTakesItAway() {
        open { equalizer.setMode(EqualizerMode.PARAMETRIC) }
        compose.onNodeWithTag("sound.points").performTouchInput { doubleClick(Offset(width * 0.5f, height * 0.12f)) }
        compose.waitForIdle()
        assertEquals(6, points.size)
        assertTrue(points.last().gain > 6f)
        tap("sound.point.delete")
        assertEquals(5, points.size)
    }

    @Test
    fun sixteenPointsAreTheMost() {
        open { equalizer.setMode(EqualizerMode.PARAMETRIC) }
        repeat(EqualizerPoint.LIMIT - 5) { tap("sound.point.add") }
        assertEquals(EqualizerPoint.LIMIT, points.size)
        compose.onNodeWithTag("sound.point.add").assertIsNotEnabled()
    }

    @Test
    fun theFullSoundSwitchTurnsItOffAndOnAgain() {
        open()
        assertTrue(equalizer.settings.isFullSoundEnabled)
        tap("sound.full")
        assertEquals(false, equalizer.settings.isFullSoundEnabled)
        tap("sound.full")
        assertEquals(true, equalizer.settings.isFullSoundEnabled)
    }

    @Test
    fun aPastedCorrectionBecomesPoints() {
        open()
        copy("Preamp: -3.0 dB\nFilter 1: ON PK Fc 1000 Hz Gain 2.5 dB Q 1.0\nFilter 2: ON HSC Fc 8000 Hz Gain -2 dB Q 0.7")
        tap("sound.import.paste")
        assertEquals(listOf(1000.0, 8000.0), points.map { it.frequency })
        assertEquals(EqualizerMode.PARAMETRIC, equalizer.settings.mode)
        compose.onNodeWithTag("sound.import.notice").assertExists()
    }

    @Test
    fun aBrokenTextIsRefusedAndChangesNothing() {
        open()
        val before = equalizer.settings
        copy("not a correction")
        tap("sound.import.paste")
        assertEquals(before, equalizer.settings)
        compose.onNodeWithTag("sound.import.notice").assertExists()
    }

    @Test
    fun aPresetAsksBeforeItReplacesAnUnsavedSound() {
        open { equalizer.setGain(4f, 0) }
        assertNull(equalizer.selectedPresetId)
        scrollSoundTo("sound.section.presets")
        compose.onNodeWithTag("sound.preset.flat").performClick()
        compose.onNodeWithTag("sound.replace.cancel").performClick()
        assertEquals(4f, equalizer.settings.gains[0])
        compose.onNodeWithTag("sound.preset.flat").performClick()
        compose.onNodeWithTag("sound.replace.confirm").performClick()
        assertEquals(0f, equalizer.settings.gains[0])
    }
}
