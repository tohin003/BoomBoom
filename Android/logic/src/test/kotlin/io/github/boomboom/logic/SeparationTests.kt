package io.github.boomboom.logic

import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse

private class SeparationSink : SoundProcessing {
    val told = mutableListOf<Float>()

    override fun apply(settings: SoundSettings) {}
    override fun setSeparation(amount: Float) { told += amount }
    override fun takeLevels(): SoundLevels = SoundLevels()
    override fun spectrum(bands: Int): FloatArray = FloatArray(bands)
    override val isHeadTrackingAvailable = false
}

private val phone = SoundOutput(SoundOutput.OWN_SPEAKER, "Phone")
private val buds = SoundOutput("bluetooth:buds", "Buds")

private fun TestScope.makeStore(
    storage: KeyValueStore = InMemoryKeyValueStore(),
    sink: SoundProcessing? = null,
): EqualizerStore = EqualizerStore(KotlinSoundMath, storage, backgroundScope, virtualClock(), sink)

@OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
class SeparationTests {
    @Test
    fun onlyTheDevicesOwnLoudspeakerIsSeparated() = runTest {
        val others = listOf(SoundOutput("headphones", "Headphones"), buds, SoundOutput("usb:dac", "DAC"), SoundOutput("hdmi", "TV"), null)
        for (other in others) {
            val sink = SeparationSink()
            val store = makeStore(sink = sink)
            store.outputChanged(other)
            assertEquals(listOf(0f), sink.told, "$other")
            store.outputChanged(phone)
            assertEquals(1f, sink.told.last(), "$other then the phone")
            store.outputChanged(other)
            assertEquals(0f, sink.told.last(), "the phone then $other")
        }
    }

    @Test
    fun switchedOffStaysOffAndIsRemembered() = runTest {
        val storage = InMemoryKeyValueStore()
        val sink = SeparationSink()
        val store = makeStore(storage, sink)
        assertEquals(true, store.isSeparationEnabled)
        store.outputChanged(phone)
        store.setSeparationEnabled(false)
        assertEquals(0f, sink.told.last())

        val later = SeparationSink()
        val again = makeStore(storage, later)
        again.outputChanged(phone)
        assertFalse(again.isSeparationEnabled)
        assertEquals(listOf(0f), later.told)

        again.outputChanged(buds)
        again.setSeparationEnabled(true)
        assertEquals(listOf(0f), later.told)
        again.outputChanged(phone)
        assertEquals(listOf(0f, 1f), later.told)
    }

    @Test
    fun originalIsHeardWithoutItAlsoAfterASettingChangedWhileHeld() = runTest {
        val sink = SeparationSink()
        val store = makeStore(sink = sink)
        store.outputChanged(phone)
        store.setComparing(true)
        assertEquals(0f, sink.told.last())
        store.setComparing(false)
        assertEquals(1f, sink.told.last())
        store.setComparing(true)
        store.setBass(3f)
        assertEquals(1f, sink.told.last())
    }

    @Test
    fun aSinkAttachedLaterIsToldAndTheSameAmountNotTwice() = runTest {
        val store = makeStore()
        store.outputChanged(phone)
        val sink = SeparationSink()
        store.attach(sink)
        assertEquals(listOf(1f), sink.told)
        store.setBass(2f)
        store.outputChanged(phone.copy(name = "This phone"))
        store.setSeparationEnabled(true)
        assertEquals(listOf(1f), sink.told)
        val next = SeparationSink()
        store.attach(next)
        assertEquals(listOf(1f), next.told)
    }

    @Test
    fun presetsResetAndTheSoundOfEachOutputLeaveTheSwitchAlone() = runTest {
        val sink = SeparationSink()
        val store = makeStore(sink = sink)
        store.outputChanged(phone)
        store.setKeepsSoundPerOutput(true)
        store.setSeparationEnabled(false)
        store.select(EqualizerStore.builtInPresets[1])
        store.outputChanged(buds)
        store.setBass(4f)
        store.outputChanged(phone)
        store.reset()
        assertFalse(store.isSeparationEnabled)
        assertEquals(listOf(0f, 1f, 0f), sink.told)
    }
}
