package io.github.boomboom.logic

import io.github.boomboom.logic.EqualizerPoint.Kind
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import kotlin.math.abs
import kotlin.math.pow
import kotlin.random.Random
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

// The parametric equaliser as the screens see it: points, presets, the text it is exchanged in, a sound per output.

private class Heard : SoundProcessing {
    val all = mutableListOf<SoundSettings>()
    var levels = SoundLevels()
    override val isHeadTrackingAvailable = false
    override fun apply(settings: SoundSettings) { all += settings }
    override fun setSeparation(amount: Float) {}
    override fun takeLevels() = levels
    override fun spectrum(bands: Int) = FloatArray(bands) { -90f }
}

private fun TestScope.store(storage: KeyValueStore = InMemoryKeyValueStore(), sink: SoundProcessing? = null) =
    EqualizerStore(KotlinSoundMath, storage, backgroundScope, virtualClock(), sink)

private fun EqualizerStore.at(hertz: Double) = response(doubleArrayOf(hertz))[0]

private fun content(points: List<EqualizerPoint>) = points.map { "${it.kind} ${it.frequency} ${it.gain} ${it.q} ${it.isEnabled}" }

@OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
class ParametricEqualizerTests {
    // Points

    @Test
    fun aPointKeepsItsValuesInRange() {
        val point = EqualizerPoint(frequency = 3.0, gain = 40f, q = 0f)
        assertEquals(listOf("BELL 20.0 18.0 0.1 true"), content(listOf(point)))
        val moved = point.with(frequency = 90_000.0, gain = Float.NEGATIVE_INFINITY, q = Float.NaN)
        assertEquals(listOf("BELL 20000.0 18.0 0.1 true"), content(listOf(moved)))
        assertEquals(point.id, moved.id)
        val saved = """{"id":"${point.id}","kind":"notch","isEnabled":true,"frequency":1e300,"gain":-99,"q":500}"""
        val loaded = BoomJson.decodeFromString(EqualizerPoint.serializer(), saved)
        assertEquals(listOf("NOTCH 20000.0 -18.0 12.0 true"), content(listOf(loaded)))
    }

    @Test
    fun pointsAndSlidersAreKeptApart() = runTest {
        val store = store()
        store.setGain(6f, band = 5)
        val point = assertNotNull(store.addPoint(EqualizerPoint(frequency = 1000.0, gain = -9f, q = 2f)))
        assertTrue(store.settings.mode == EqualizerMode.PARAMETRIC && store.settings.isEnabled)
        assertTrue(abs(store.at(1000.0) + 9) < 0.01)
        store.setMode(EqualizerMode.GRAPHIC)
        assertTrue(abs(store.at(1000.0) - 6) < 0.01)
        store.setMode(EqualizerMode.PARAMETRIC)
        assertEquals(listOf(point), store.settings.points)
        assertEquals(6f, store.settings.gains[5])
        store.setPoint(point.with(gain = 4f))
        assertTrue(abs(store.at(1000.0) - 4) < 0.01)
        store.setAutoHeadroomEnabled(true)
        assertTrue(abs(store.headroom - 4) < 0.11)
        store.removePoint(point.id)
        store.setFullSoundEnabled(false)
        assertTrue(store.settings.points.isEmpty() && store.settings.isTransparent)
        store.setGain(3f, band = 0)
        assertEquals(EqualizerMode.GRAPHIC, store.settings.mode)
    }

    @Test
    fun thereAreNeverMoreThanSixteenPoints() = runTest {
        val storage = InMemoryKeyValueStore()
        val store = store(storage)
        repeat(16) { assertNotNull(store.addPoint()) }
        assertNull(store.addPoint())
        assertEquals(16, store.settings.points.size)
        // Nor from what is stored: too many, one twice, and one of a kind this version does not know.
        val points = List(20) { EqualizerPoint(frequency = 100.0 + it) }
        val settings = SoundSettings(mode = EqualizerMode.PARAMETRIC, points = listOf(points[0]) + points)
        storage.putString("sound.settings", BoomJson.encodeToString(SoundSettings.serializer(), settings).replaceFirst("\"bell\"", "\"tilt\""))
        val loaded = store(storage).settings
        assertEquals(EqualizerMode.PARAMETRIC, loaded.mode)
        assertEquals(points.take(16), loaded.points)
    }

    @Test
    fun everythingIsSetInOneGo() = runTest {
        val heard = Heard()
        val store = store(sink = heard)
        store.addPoint(EqualizerPoint(gain = 6f))
        store.setBoost(6f)
        val mine = store.saveCurrentAsPreset("Mine")
        store.select(EqualizerStore.builtInPresets[1])
        val before = heard.all.size
        store.select(mine)
        assertEquals(before + 1, heard.all.size)
        assertEquals(mine.points, heard.all.last().points)
        assertEquals(6f, heard.all.last().boost)
    }

    // Presets

    @Test
    fun anUntouchedSoundIsFlatNotCustom() = runTest {
        val storage = InMemoryKeyValueStore()
        val store = store(storage)
        assertEquals("flat", store.selectedPresetId)
        store.setGain(5f, band = 1)
        assertNull(store.selectedPresetId)
        assertNull(store(storage).selectedPresetId)
    }

    @Test
    fun aPresetKeepsItsModeAndPoints() = runTest {
        val storage = InMemoryKeyValueStore()
        val rock = EqualizerStore.builtInPresets[7]
        val store = store(storage)
        store.setGain(5f, band = 1)
        store.addPoint(EqualizerPoint(kind = Kind.LOW_SHELF, frequency = 90.0, gain = 5f))
        val mine = store.saveCurrentAsPreset("Mine")
        assertEquals(mine.id, store.selectedPresetId)
        store.setMode(EqualizerMode.GRAPHIC)
        store.select(rock)
        assertEquals(EqualizerMode.GRAPHIC, store.settings.mode)
        assertEquals(mine.points, store.settings.points)

        val again = store(storage)
        assertEquals(mine, again.presets.last())
        again.select(again.presets.last())
        assertEquals(EqualizerMode.PARAMETRIC, again.settings.mode)
        assertEquals(mine.points, again.settings.points)
        // The sliders stay where Rock had put them.
        assertEquals(rock.gains, again.settings.gains)
        assertEquals(mine.id, again.selectedPresetId)
        again.setMode(EqualizerMode.GRAPHIC)
        assertEquals(rock.id, again.selectedPresetId)
        again.overwritePreset(mine.id)
        assertTrue(again.presets.last().mode == EqualizerMode.GRAPHIC && again.presets.last().points.isEmpty())
    }

    @Serializable
    private class OldPreset(val id: String, val name: String, val gains: List<Float>, val isBuiltIn: Boolean)

    @Serializable
    private class OldSettings(val isEnabled: Boolean, val gains: List<Float>, val boost: Float, val isLimiterEnabled: Boolean)

    /** Word for word what version 1.1 writes for a sound of the listener's own. */
    private fun savedByVersionOne() = InMemoryKeyValueStore().apply {
        val rest = """"preamp":1.5,"bass":-3.0,"treble":2.0,"boost":7.0,"isLimiterEnabled":false,"isAutoHeadroomEnabled":true"""
        val room = """"deepBass":0.25,"air":0.5,"crossfeed":0.4,"isSpatialEnabled":true"""
        putInt("sound.settingsVersion", 2)
        putString(
            "sound.settings",
            """{"isEnabled":true,"gains":[1.0,2.0,3.0,4.0,5.0,6.0,7.0,8.0,9.0,10.0],$rest,""" +
                """"isLoudnessNormalizationEnabled":true,"balance":-0.5,"width":1.5,$room,"isHeadTrackingEnabled":false}""",
        )
        putString(
            "sound.customPresets",
            """[{"id":"custom-1","name":"Old","gains":[1.0,2.0,3.0,4.0,5.0,6.0,7.0,8.0,9.0,10.0],"isBuiltIn":false,""" +
                """"sound":{$rest,"deepBass":0.25,"air":0.5,"balance":-0.5,"width":1.5,"crossfeed":0.4,"isSpatialEnabled":true}}]""",
        )
        putString("sound.selectedPreset", "custom-1")
        putString("sound.favoritePresets", """["custom-1","rock"]""")
    }

    @Test
    fun whatVersionOneSavedLoadsAndItCanReadWhatIsSavedNow() = runTest {
        val storage = savedByVersionOne()
        val store = store(storage)
        val gains = (1..10).map { it.toFloat() }
        val expected = SoundSettings(
            isEnabled = true, gains = gains, preamp = 1.5f, bass = -3f, treble = 2f, boost = 7f, isLimiterEnabled = false,
            isAutoHeadroomEnabled = true, isLoudnessNormalizationEnabled = true, balance = -0.5f, width = 1.5f,
            deepBass = 0.25f, air = 0.5f, crossfeed = 0.4f, isSpatialEnabled = true, isHeadTrackingEnabled = false,
        )
        assertEquals(expected, store.settings)
        assertTrue(store.settings.mode == EqualizerMode.GRAPHIC && store.settings.points.isEmpty())
        assertEquals(EqualizerPreset("custom-1", "Old", gains, false, sound = EqualizerPreset.Sound.of(expected)), store.presets.last())
        assertEquals("custom-1", store.selectedPresetId)
        assertEquals(listOf("custom-1", "rock"), store.favoritePresetIds)

        store.addPoint(EqualizerPoint(gain = 3f))
        store.saveCurrentAsPreset("New")
        // The older version takes these keys and ignores the others.
        val presets = BoomJson.decodeFromString(ListSerializer(OldPreset.serializer()), storage.getString("sound.customPresets")!!)
        assertEquals(listOf("Old", "New"), presets.map { it.name })
        assertTrue(presets.all { it.gains.size == 10 })
        val settings = BoomJson.decodeFromString(OldSettings.serializer(), storage.getString("sound.settings")!!)
        assertTrue(settings.gains == gains && settings.boost == 7f)
    }

    @Test
    fun whatIsDamagedOrNewerCostsOnlyItself() = runTest {
        val storage = savedByVersionOne()
        val good = storage.getString("sound.customPresets")!!.trim('[', ']')
        val own = """{"id":"custom-2","name":"Dots","gains":[0,0,0,0,0,0,0,0,0,0],"isBuiltIn":false,"mode":"parametric","points":[
            {"id":"11111111-1111-1111-1111-111111111111","kind":"bell","isEnabled":true,"frequency":200,"gain":3,"q":1},
            {"id":"no id","kind":"bell","isEnabled":true,"frequency":200,"gain":3,"q":1}, 7, null,
            {"id":"22222222-2222-2222-2222-222222222222","kind":"tilt","isEnabled":true,"frequency":200,"gain":3,"q":1}]}"""
        storage.putString(
            "sound.customPresets",
            """[7,null,"x",{"id":"custom-0"},{"id":"a","name":"Short","gains":[1],"isBuiltIn":false},$good,$own,
                {"id":"b","name":"Later","gains":[0,0,0,0,0,0,0,0,0,0],"isBuiltIn":false,"mode":"wavelet","sound":{"boost":"loud","bass":4}}]""",
        )
        storage.putString("sound.settings", """{"isEnabled":true,"boost":{"left":1},"bass":3,"gains":[1,1,1,1,1,1,1,1,1,1],"mode":"wavelet","points":"none"}""")
        val store = store(storage)
        val mine = store.presets.filter { !it.isBuiltIn }
        assertEquals(listOf("Old", "Dots", "Later"), mine.map { it.name })
        assertEquals(listOf("BELL 200.0 3.0 1.0 true"), content(mine[1].points))
        assertTrue(mine[2].sound?.bass == 4f && mine[2].sound?.boost == 0f && mine[2].mode == EqualizerMode.GRAPHIC)
        assertTrue(store.settings.isEnabled && store.settings.bass == 3f && store.settings.boost == 0f && store.settings.gains[0] == 1f)

        for (broken in listOf("", "{", "[]", "null", "7", "\u0000", "{\"gains\":[1e99]}", "[".repeat(50))) {
            for (key in listOf("sound.settings", "sound.customPresets", "sound.favoritePresets", "sound.outputs", "sound.output.x")) {
                val damaged = savedByVersionOne().apply { putBoolean("sound.keepsPerOutput", true); putString(key, broken) }
                val opened = store(damaged)
                opened.outputChanged(SoundOutput("x", "X"))
                opened.setBoost(1f)
                opened.outputChanged(null)
                assertTrue(key == "sound.customPresets" || opened.presets.last().name == "Old", "$key: $broken")
            }
        }
    }

    @Test
    fun resetClearsBothAndStaysWhereTheListenerIs() = runTest {
        val store = store()
        store.setGain(5f, band = 1)
        store.addPoint()
        store.reset()
        assertEquals(EqualizerMode.PARAMETRIC, store.settings.mode)
        assertEquals(List(5) { 0f }, store.settings.points.map { it.gain })
        assertTrue(store.settings.gains.all { it == 0f } && store.selectedPresetId == "flat")
        store.setFullSoundEnabled(false)
        assertTrue(store.settings.isTransparent)
    }

    @Test
    fun theMeterTellsWhatTheAmplifierGives() = runTest {
        val heard = Heard()
        heard.levels = SoundLevels(loudness = SoundLoudness(before = -16f, after = -9.5f))
        val store = store(sink = heard)
        store.startMetering()
        assertTrue(eventually { store.meter.loudness != null })
        assertEquals(6.5f, store.meter.loudness?.gain)
        store.stopMetering()
        assertNull(store.meter.loudness)
    }

    // Text

    /** Laid out as AutoEq writes it, with the line ends and the mark a Windows editor leaves. */
    private val autoEq = "\uFEFFPreamp: -6.2 dB\r\nFilter 1: ON LSC Fc 105 Hz Gain 5.5 dB Q 0.70\r\n" +
        "Filter 2: ON PK Fc 2210 Hz Gain -3.4 dB Q 1.42\r\nFilter 3: ON HSC Fc 10000 Hz Gain -2.0 dB Q 0.70\r\n"

    @Test
    fun aCorrectionBecomesASelectedPreset() = runTest {
        val store = store()
        store.setBoost(3f)
        store.setGain(2f, band = 0)
        val result = store.importPreset(autoEq.toByteArray(), "Some Headphones.txt")
        assertNull(result.note)
        assertTrue(result.preset.name == "Some Headphones" && !result.preset.isBuiltIn)
        assertEquals(result.preset.id, store.selectedPresetId)
        assertEquals(result.preset, store.presets.last())
        assertTrue(store.settings.mode == EqualizerMode.PARAMETRIC && store.settings.isEnabled && store.settings.preamp == -6.2f)
        assertTrue(store.settings.boost == 3f && store.settings.gains[0] == 2f)
        assertEquals(
            listOf("LOW_SHELF 105.0 5.5 0.7 true", "BELL 2210.0 -3.4 1.42 true", "HIGH_SHELF 10000.0 -2.0 0.7 true"),
            content(store.settings.points),
        )
        assertEquals("Imported", store.importPreset(autoEq.toByteArray()).preset.name)
    }

    @Test
    fun everyWayOfWritingAFilterIsRead() {
        val text = """
            # Equalizer APO
            Preamp: -2 dB
            preamp: -1,5 dB
            Filter  1: ON  PEQ      Fc    63,5 Hz   Gain  -3,0 dB  Q  4,00
            Filter: ON PK Fc 1,000 Hz Gain 3 dB BW Oct 1
            Filter 3: ON LS Fc 100Hz Gain 2.5dB
            Filter 4: OFF HS Fc 8000 Hz Gain 1.0 dB Q 0.9
            Filter 5: ON LP Fc 18000 Hz
            Filter 6: ON LPQ Fc 17000 Hz Q 0.5
            Filter 7: ON HP Fc 25 Hz   # rumble
            Filter 8: ON HPQ Fc 30 Hz Q 1.1
            Filter 9: ON NO Fc 50 Hz
            Filter 10: OFF None
            Channel: all
        """.trimIndent()
        for (charset in listOf(Charsets.UTF_8, Charsets.UTF_16)) {
            val read = EqualizerText.read(text.toByteArray(charset))
            assertEquals(-3.5f, read.preamp)
            assertNull(read.note(isPreampClamped = false))
            assertEquals(
                listOf(
                    "BELL 63.5 -3.0 4.0 true", "BELL 1000.0 3.0 1.4142135 true", "LOW_SHELF 100.0 2.5 0.70710677 true",
                    "HIGH_SHELF 8000.0 1.0 0.9 false", "HIGH_CUT 18000.0 0.0 0.70710677 true", "HIGH_CUT 17000.0 0.0 0.5 true",
                    "LOW_CUT 25.0 0.0 0.70710677 true", "LOW_CUT 30.0 0.0 1.1 true", "NOTCH 50.0 0.0 12.0 true",
                ),
                content(read.points),
            )
        }
    }

    @Test
    fun whatIsNoCorrectionSaysSoAndChangesNothing() = runTest {
        val heard = Heard()
        val store = store(sink = heard)
        store.setGain(4f, band = 3)
        val state = store.state.value
        val count = heard.all.size
        val picture = byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0x0D) + ByteArray(4000) { (it * 37).toByte() }
        val wrong = listOf(
            "GraphicEQ: 20 -1.2; 21 -1.3; 22 -1.4".toByteArray() to EqualizerText.Problem.GRAPHIC,
            ByteArray(0) to EqualizerText.Problem.EMPTY,
            " \r\n\n".toByteArray() to EqualizerText.Problem.EMPTY,
            picture to EqualizerText.Problem.NOT_TEXT,
            ByteArray(5_000_000) { 0x41 } to EqualizerText.Problem.TOO_LARGE,
            "Dear diary, today: rain.".toByteArray() to EqualizerText.Problem.NO_FILTERS,
            "Channel: L\nFilter: ON PK Fc 100 Hz Gain 3 dB Q 1".toByteArray() to EqualizerText.Problem.PER_CHANNEL,
            "Filter 1: ON PK Fc nan Hz Gain 3 dB Q 1\nFilter 2: ON PK Fc 100 Hz Gain inf dB Q 1".toByteArray() to EqualizerText.Problem.NO_FILTERS,
        )
        for ((data, problem) in wrong) {
            val failure = assertFailsWith<EqualizerText.Failure> { store.importPreset(data, "x.txt") }
            assertEquals(problem, failure.problem)
            assertTrue(failure.message!!.endsWith("."))
        }
        assertEquals(state, store.state.value)
        assertEquals(count, heard.all.size)
    }

    @Test
    fun aLineOfNothingButColonsIsNoFilter() {
        for (text in listOf(":\n", "::\n", " : # x\n")) {
            val failure = assertFailsWith<EqualizerText.Failure> { EqualizerText.read(text.toByteArray()) }
            assertEquals(EqualizerText.Problem.NO_FILTERS, failure.problem)
        }
        val read = EqualizerText.read("Filter 1: ON PK Fc 100 Hz Gain 3 dB Q 1\n:\n".toByteArray())
        assertEquals(1, read.points.size)
        assertEquals("One line could not be used.", read.note(isPreampClamped = false))
    }

    @Test
    fun noJumbleOfAwkwardLinesEndsTheApp() {
        val nines = "9".repeat(400)
        val pieces = listOf(
            "", ":", "::", " ", "\t", "#", "Filter", "Filter 1:", "Filter 1: ON", "Filter 1: ON PK Fc", "Preamp:",
            "Preamp: dB", "Preamp: $nines", "Preamp: 1e308 dB", "Channel:", "GraphicEQ", "\u0000",
            "Filter 1: ON PK Fc nan Hz Gain inf dB Q 0", "Filter 1: ON PK Fc $nines Hz Gain 1 dB Q 1",
            "Filter 1: ON PK Fc 100 Hz Gain 1e300 dB BW Oct 1e9", "Filter 1: ON PK Fc 100 Hz Gain 3 dB Q 1",
        )
        val random = Random(1)
        repeat(500) {
            val lines = List(1 + random.nextInt(8)) { pieces.random(random) + if (random.nextInt(4) == 0) pieces.random(random) else "" }
            val read = try {
                EqualizerText.read(lines.joinToString("\n").toByteArray())
            } catch (failure: EqualizerText.Failure) {
                return@repeat
            }
            assertTrue(read.points.size <= EqualizerPoint.LIMIT && !read.preamp.isNaN(), "$lines")
            assertTrue(read.points.all {
                it.frequency in EqualizerPoint.FREQUENCY_RANGE && it.gain in EqualizerPoint.GAIN_RANGE && it.q in EqualizerPoint.Q_RANGE
            }, "$lines")
        }
    }

    @Test
    fun whatCouldNotBeTakenAsItWasIsSaid() = runTest {
        val store = store()
        val lines = listOf("Preamp: -20 dB", "Filter 1: ON AP Fc 900 Hz Q 1") +
            (2..21).map { "Filter $it: ON PK Fc ${it * 100} Hz Gain ${if (it == 2) 30 else 1} dB Q 1" }
        val result = store.importPreset(lines.joinToString("\n").toByteArray())
        assertTrue(store.settings.points.size == 16 && store.settings.points[0].gain == 18f && store.settings.preamp == -12f)
        assertEquals(
            "It has 20 filters; the first 16 are used. One line could not be used. " +
                "Some values were beyond the equaliser's range and were brought into it.",
            result.note,
        )
        assertEquals(result.preset.id, store.selectedPresetId)
    }

    @Test
    fun whatIsWrittenReadsBackTheSame() = runTest {
        val store = store()
        store.setPreamp(-4.3f)
        for ((index, kind) in Kind.entries.withIndex()) {
            store.addPoint(EqualizerPoint(
                kind = kind, frequency = 31.7 * 2.9.pow(index), gain = if (kind.hasGain) -7.77f + index * 5 else 0f,
                q = 0.31f + index * 1.9f, isEnabled = index != 2,
            ))
        }
        val read = EqualizerText.read(store.pointsAsText.toByteArray())
        assertEquals(-4.3f, read.preamp)
        assertEquals(content(store.settings.points), content(read.points))
        assertTrue(store.pointsAsText.startsWith("Preamp: -4.3 dB\nFilter 1: ON PK Fc 31.7 Hz Gain -7.77 dB Q 0.31\n"))
    }

    // A sound for each output

    private val speakers = SoundOutput("speakers", "Speakers")
    private val buds = SoundOutput("buds", "Buds")

    @Test
    fun oneSoundForAllUntilAskedOtherwise() = runTest {
        val storage = InMemoryKeyValueStore()
        val store = store(storage)
        store.outputChanged(speakers)
        store.setBoost(3f)
        store.outputChanged(buds)
        assertTrue(store.output == buds && store.settings.boost == 3f)
        store.setBoost(5f)
        store.outputChanged(speakers)
        assertEquals(5f, store.settings.boost)
        assertNull(storage.getString("sound.output.speakers") ?: storage.getString("sound.output.buds"))
    }

    @Test
    fun eachOutputGetsItsOwnSoundBack() = runTest {
        val storage = InMemoryKeyValueStore()
        val heard = Heard()
        val store = store(storage, heard)
        val preset = EqualizerStore.builtInPresets[1]
        store.outputChanged(speakers)
        store.setKeepsSoundPerOutput(true)
        store.select(preset)
        store.setBoost(6f)
        // Met for the first time: it carries on with what was playing.
        store.outputChanged(buds)
        assertTrue(store.settings.boost == 6f && store.selectedPresetId == preset.id)
        val correction = store.importPreset(autoEq.toByteArray()).preset
        store.setBoost(0f)
        store.setLoudnessNormalizationEnabled(true)
        store.outputChanged(speakers)
        assertTrue(store.settings.boost == 6f && store.settings.mode == EqualizerMode.GRAPHIC && store.settings.preamp == 0f)
        assertEquals(preset.id, store.selectedPresetId)
        assertTrue(store.settings.isLoudnessNormalizationEnabled)
        assertEquals(store.settings, heard.all.last())

        // The next launch begins on the other output.
        val next = store(storage)
        next.outputChanged(buds)
        assertTrue(next.keepsSoundPerOutput && next.settings.boost == 0f && next.settings.points == correction.points)
        next.deletePreset(correction.id)
        next.outputChanged(speakers)
        next.outputChanged(buds)
        assertTrue(next.selectedPresetId == null && next.settings.points == correction.points)
        // Nowhere to play, then back.
        next.outputChanged(null)
        next.setBoost(9f)
        next.outputChanged(buds)
        assertEquals(0f, next.settings.boost)
    }

    @Test
    fun theLastTwentyOutputsAreKept() = runTest {
        val storage = InMemoryKeyValueStore()
        val store = store(storage)
        store.setKeepsSoundPerOutput(true)
        for (index in 0 until 25) {
            store.outputChanged(SoundOutput("$index", "Output"))
            store.setBoost(index / 4f)
            if (index % 5 == 0) store.outputChanged(SoundOutput("0", "Output"))
        }
        val kept = (0 until 25).filter { storage.getString("sound.output.$it") != null }
        assertEquals(20, kept.size)
        assertFalse(1 in kept)
        store.outputChanged(SoundOutput("0", "Output"))
        assertEquals(0f, store.settings.boost)
        store.outputChanged(SoundOutput("24", "Output"))
        assertEquals(6f, store.settings.boost)
    }
}
