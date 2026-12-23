package io.github.boomboom.ui

import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import io.github.boomboom.logic.AppServices
import io.github.boomboom.logic.SoundOutput
import io.github.boomboom.ui.preview.PreviewMusicAPI
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** The Sound screen at each of its parts and in its telling states, recorded as pictures. */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = PHONE)
class SoundScreenshots : PlayerTest() {
    /** A sound worth looking at: Rock, a little boost, some deep bass, Spatial on. */
    private fun shaped(): AppServices {
        val services = playerServices(PreviewMusicAPI(delays = false))
        val equalizer = services.equalizer
        equalizer.select(io.github.boomboom.logic.EqualizerStore.builtInPresets.first { it.id == "rock" })
        equalizer.setBass(2.5f)
        equalizer.setBoost(3f)
        equalizer.setDeepBass(0.35f)
        equalizer.setWidth(1.2f)
        equalizer.setCrossfeed(0.25f)
        return services
    }

    @Test
    fun top() {
        showSound(shaped())
        meter()
        shot("sound_top")
    }

    @Test
    fun faders() {
        showSound(shaped())
        meter()
        scrollSoundTo("sound.fadersBlock")
        shot("sound_faders")
    }

    @Test
    fun amplifier() {
        showSound(shaped())
        meter()
        scrollSoundTo("sound.section.amplifier")
        shot("sound_amplifier")
    }

    @Test
    fun enhanceAndStereo() {
        val services = shaped()
        services.equalizer.setSpatialEnabled(true)
        showSound(services)
        meter()
        scrollSoundTo("sound.section.enhance")
        shot("sound_enhance_stereo")
    }

    @Test
    fun outputMeters() {
        showSound(shaped())
        meter()
        scrollSoundTo("sound.section.output")
        shot("sound_output")
    }

    @Test
    fun equaliserOff() {
        val services = shaped()
        services.equalizer.setEnabled(false)
        showSound(services)
        meter()
        shot("sound_off")
    }

    private fun separation(name: String, output: SoundOutput) {
        val services = shaped()
        services.equalizer.outputChanged(output)
        showSound(services)
        meter()
        scrollSoundTo("sound.separation")
        shot(name)
    }

    @Test
    fun separationOnTheSpeaker() = separation("sound_separation", SoundOutput(SoundOutput.OWN_SPEAKER, "Phone"))

    @Test
    fun separationResting() = separation("sound_separation_resting", SoundOutput("headphones", "Headphones"))

    @Test
    fun originalHeld() {
        val services = shaped()
        showSound(services)
        meter()
        compose.onNodeWithTag("sound.original").performTouchInput { down(center) }
        meter(300)
        assertTrue(services.equalizer.isComparing)
        shot("sound_original_held")
        compose.onNodeWithTag("sound.original").performTouchInput { up() }
    }

    @Test
    fun limiterWorking() {
        val services = shaped()
        services.equalizer.setBoost(12f)
        sink.musicPeak = 0.8f
        showSound(services)
        meter()
        scrollSoundTo("sound.section.amplifier")
        shot("sound_limiter_working")
    }

    @Test
    fun clipWarning() {
        val services = shaped()
        services.equalizer.setBoost(9f)
        services.equalizer.setLimiterEnabled(false)
        sink.musicPeak = 0.8f
        showSound(services)
        meter()
        scrollSoundTo("sound.limiter")
        compose.onNodeWithTag("sound.clipWarning.clipping").assertExists()
        shot("sound_clip_warning")
    }

    @Test
    fun starredPresetFirst() {
        val services = shaped()
        services.equalizer.setFavorite(true, "jazz")
        services.equalizer.setFavorite(true, "late-night")
        services.equalizer.select(io.github.boomboom.logic.EqualizerStore.builtInPresets.first { it.id == "jazz" })
        showSound(services)
        meter()
        scrollSoundTo("sound.section.presets")
        shot("sound_starred_preset")
    }

    @Test
    fun headTrackingUnavailable() {
        val services = shaped()
        services.equalizer.setSpatialEnabled(true)
        showSound(services)
        meter()
        scrollSoundTo("sound.section.stereo")
        shot("sound_spatial_no_head_tracking")
    }

    private fun inPoints(): AppServices {
        val services = shaped()
        services.equalizer.setMode(io.github.boomboom.logic.EqualizerMode.PARAMETRIC)
        return services
    }

    private fun points(name: String) {
        showSound(inPoints())
        meter()
        shot(name)
        compose.onNodeWithTag("sound.point.1").performClick()
        compose.waitForIdle()
        scrollSoundTo("sound.pointControls")
        shot(name + "_chosen")
    }

    @Test
    fun pointsMode() = points("sound_points")

    @Test
    @Config(qualifiers = "w320dp-h640dp-xhdpi")
    fun pointsNarrow() = points("sound_points_320")

    @Test
    @Config(qualifiers = "w320dp-h640dp-xhdpi")
    fun narrow() {
        showSound(shaped())
        meter()
        shot("sound_320")
    }

    @Test
    @Config(qualifiers = PHONE, fontScale = 1.5f)
    fun pointsLargeFont() = points("sound_points_font_1.5")

    @Test
    fun presetsAndFullSound() {
        showSound(inPoints())
        meter()
        scrollSoundTo("sound.section.presets")
        shot("sound_presets")
    }

    @Test
    @Config(qualifiers = PHONE, fontScale = 1.5f)
    fun amplifierLargeFont() {
        showSound(shaped())
        meter()
        scrollSoundTo("sound.section.amplifier")
        shot("sound_amplifier_font_1.5")
    }

    @Test
    @Config(qualifiers = PHONE, fontScale = 1.3f)
    fun largeFont() {
        showSound(shaped())
        meter()
        shot("sound_font_1.3")
    }
}
