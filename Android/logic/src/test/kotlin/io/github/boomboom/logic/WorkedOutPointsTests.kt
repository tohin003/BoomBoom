package io.github.boomboom.logic

import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import java.lang.management.ManagementFactory
import kotlin.math.abs
import kotlin.math.pow
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

// Parametric starts with the sound of the ten sliders; and the switch "Full sound".

private class LastHeard : SoundProcessing {
    var last = SoundSettings()
    override val isHeadTrackingAvailable = false
    override fun apply(settings: SoundSettings) { last = settings }
    override fun setSeparation(amount: Float) {}
    override fun takeLevels() = SoundLevels()
    override fun spectrum(bands: Int) = FloatArray(0)
}

private fun TestScope.store(storage: KeyValueStore = InMemoryKeyValueStore(), sink: SoundProcessing? = null) =
    EqualizerStore(KotlinSoundMath, storage, backgroundScope, virtualClock(), sink)

class WorkedOutPointsTests {
    private val dualBoost = listOf(6f, 5f, 4f, 2.5f, 1f, 1f, 2.5f, 4f, 5f, 6f)

    /** Parametric without a point, and a sound of the listener's own made with the sliders. */
    private fun ownSound() = InMemoryKeyValueStore().apply {
        val sound = """"preamp":6,"bass":0,"treble":0,"boost":3,"isLimiterEnabled":false,"isAutoHeadroomEnabled":false,"deepBass":0.2,"air":0,""" +
            """"balance":0,"width":1.2,"crossfeed":0,"isSpatialEnabled":false"""
        putInt("sound.settingsVersion", 2)
        putString(
            "sound.settings",
            """{"isEnabled":true,"mode":"parametric","points":[],"gains":[6,5,4,2.5,1,1,2.5,4,5,6],$sound,""" +
                """"isLoudnessNormalizationEnabled":false,"isHeadTrackingEnabled":true}""",
        )
        putString(
            "sound.customPresets",
            """[{"id":"custom-dual","name":"dual-boost","gains":[6,5,4,2.5,1,1,2.5,4,5,6],"isBuiltIn":false,"mode":"graphic",""" +
                """"points":[],"sound":{$sound}}]""",
        )
    }

    /** The most the two ways of making the sound differ, 30 Hz to 16 kHz. */
    private fun difference(settings: SoundSettings): Double {
        val places = DoubleArray(200) { 30 * (16_000 / 30.0).pow(it / 199.0) }
        val sliders = settings.copy(mode = EqualizerMode.GRAPHIC).response(places, KotlinSoundMath)
        val dots = settings.copy(mode = EqualizerMode.PARAMETRIC).response(places, KotlinSoundMath)
        return places.indices.maxOf { abs(sliders[it] - dots[it]) }
    }

    @Test
    fun parametricOpensWithTheListenersSoundAsFiveDots() = runTest {
        val heard = LastHeard()
        val storage = ownSound()
        storage.putString("sound.selectedPreset", "flat")    // A name that does not fit the sound is not shown.
        val store = store(storage, heard)
        assertEquals(EqualizerMode.PARAMETRIC, store.settings.mode)
        assertEquals(listOf(68.0, 130.0, 743.0, 4428.0, 9000.0), store.settings.points.map { it.frequency })
        assertTrue(difference(store.settings) < 0.6, "${difference(store.settings)}")
        assertTrue(heard.last == store.settings && store.settings.preamp == 6f && store.settings.boost == 3f)
        assertEquals("custom-dual", store.selectedPresetId)
        store.setMode(EqualizerMode.GRAPHIC)
        assertTrue(store.selectedPresetId == "custom-dual" && store.settings.gains == dualBoost)
        store.setMode(EqualizerMode.PARAMETRIC)
        assertEquals("custom-dual", store.selectedPresetId)
    }

    @Test
    fun everyBuiltInSoundFitsInTenDots() = runTest {
        val store = store()
        store.setMode(EqualizerMode.PARAMETRIC)
        for (preset in EqualizerStore.builtInPresets) {
            store.select(preset)
            assertTrue(store.settings.mode == EqualizerMode.PARAMETRIC && store.selectedPresetId == preset.id)
            assertTrue(store.settings.points.size in 5..10 && difference(store.settings) < 1, "${preset.name} ${difference(store.settings)}")
            store.setMode(EqualizerMode.GRAPHIC)
            assertTrue(store.selectedPresetId == preset.id && store.settings.gains == preset.gains)
            store.setMode(EqualizerMode.PARAMETRIC)
        }
    }

    @Test
    fun dotsFollowTheSlidersUntilTheListenerMovesOne() = runTest {
        val store = store(ownSound())
        store.setMode(EqualizerMode.GRAPHIC)
        store.setGain(-6f, band = 0)
        store.setMode(EqualizerMode.PARAMETRIC)
        assertTrue(store.settings.points.size >= 5)
        assertTrue(store.settings.points[0].gain < 0 && difference(store.settings) < 1)
        // Writing back what is there is no change.
        store.setPoint(store.settings.points[2])
        assertFalse(store.settings.hasOwnPoints)
        store.setPoint(store.settings.points[2].with(gain = 7f))
        val own = store.settings.points
        assertTrue(store.settings.hasOwnPoints)
        assertNull(store.selectedPresetId)
        store.setMode(EqualizerMode.GRAPHIC)
        store.setGain(3f, band = 4)
        store.setMode(EqualizerMode.PARAMETRIC)
        assertTrue(store.settings.points == own && store.settings.hasOwnPoints)
        store.startAgainFromBands()
        assertTrue(!store.settings.hasOwnPoints && store.settings.points != own && difference(store.settings) < 1)
    }

    @Test
    fun theSoundComesBackByNameAfterStartingAgain() = runTest {
        val store = store(ownSound())
        store.removePoint(store.settings.points[4].id)
        assertNull(store.selectedPresetId)
        store.startAgainFromBands()
        assertTrue(store.selectedPresetId == "custom-dual" && store.settings.points.size == 5)
    }

    @Test
    fun ownDotsSurviveARestartAndUntouchedOnesSaveAsBands() = runTest {
        val storage = ownSound()
        val store = store(storage)
        store.setBoost(1f)
        assertEquals(EqualizerMode.GRAPHIC, store.saveCurrentAsPreset("Softer").mode)
        assertEquals(store.settings, store(storage).settings)
        assertEquals("Softer", store(storage).presets.last().name)
        store.addPoint(EqualizerPoint(frequency = 300.0, gain = 3f))
        assertEquals(EqualizerMode.PARAMETRIC, store.saveCurrentAsPreset("Mine").mode)
        val again = store(storage)
        assertTrue(again.settings == store.settings && again.settings.hasOwnPoints && again.presets.last().points.size == 6)
    }

    @Test
    fun anOutputLeftWithoutDotsGetsThem() = runTest {
        val storage = ownSound()
        storage.putBoolean("sound.keepsPerOutput", true)
        storage.putString("sound.output.buds", """{"settings":${storage.getString("sound.settings")}}""")
        val store = store(storage)
        store.reset()
        store.setFullSoundEnabled(false)
        store.outputChanged(SoundOutput(id = "buds", name = "Buds"))
        assertTrue(store.settings.points.size == 5 && store.settings.gains == dualBoost && store.selectedPresetId == "custom-dual")
        assertFalse(store.settings.isFullSoundEnabled)
    }

    /** A finger does not wait for it. The thread's own time and not the clock's, as other programs take the processor meanwhile. */
    @Test
    fun workingThemOutIsQuick() {
        val threads = ManagementFactory.getThreadMXBean()
        val slowest = EqualizerStore.builtInPresets.maxOf { preset ->
            (0 until 5).minOf {
                val start = threads.currentThreadCpuTime
                WorkedOutPoints.points(preset.gains)
                threads.currentThreadCpuTime - start
            }
        }
        println("slowest sound worked out in ${slowest / 1_000_000} ms of processor time")
        assertTrue(slowest < 100_000_000, "$slowest ns")
    }

    @Test
    fun fullSoundIsOnFromTheStartAndIndependentOfTheMasterSwitch() = runTest {
        val heard = LastHeard()
        val storage = InMemoryKeyValueStore()
        val store = store(storage, heard)
        fun reachesTheEngine() = heard.last.profile(KotlinSoundMath).isFullSound
        assertTrue(store.settings.isFullSoundEnabled && !store.settings.isEnabled && !store.settings.isTransparent)
        assertTrue(reachesTheEngine())
        store.setComparing(true)
        assertTrue(heard.last.isTransparent && store.settings.isFullSoundEnabled)
        store.setComparing(false)
        assertTrue(reachesTheEngine())
        store.setFullSoundEnabled(false)
        assertTrue(store.settings.isTransparent && !store.settings.isEnabled)
        store.select(EqualizerStore.builtInPresets[7])
        store.reset()
        assertTrue(!store.settings.isFullSoundEnabled && !store(storage).settings.isFullSoundEnabled)
        assertTrue(BoomJson.decodeFromString(SoundSettings.serializer(), """{"isEnabled":true}""").isFullSoundEnabled)
    }
}
