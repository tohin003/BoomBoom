package io.github.boomboom.logic

import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.builtins.serializer
import kotlin.math.atan

/** What the sound comes out of: the phone, headphones, a loudspeaker. */
data class SoundOutput(
    /**
     * The same each time this output is used again. For the app's own settings only: never for a log.
     */
    val id: String,
    /** "Phone", "My earbuds": what the listener knows it by. */
    val name: String,
) {
    companion object {
        /** The id of the device's own loudspeaker. */
        const val OWN_SPEAKER = "speaker"
    }
}

/**
 * How far each of two loudspeakers at the ends of a screen's long side stands from straight ahead, in degrees: the
 * angle of half their distance (the long side less a centimetre) seen from 36 cm, held between 8 and 30. An unknown
 * or impossible size counts as an ordinary phone's.
 */
fun speakerDegrees(longSideCm: Float?): Float {
    if (longSideCm == null || longSideCm !in 5f..50f) return 11f
    val degrees = Math.toDegrees(atan((longSideCm - 1.0) / 2 / 36)).toFloat()
    return degrees.coerceIn(8f, 30f)
}

/** The sound each output was last heard with, for the outputs used most recently. */
internal class OutputSounds(private val storage: KeyValueStore) {
    @Serializable
    data class Kept(val settings: SoundSettings, val presetID: String? = null)

    fun sound(outputId: String): Kept? {
        val saved = storage.getString(key(outputId))?.let(::jsonObjectOrNull) ?: return null
        val settings = saved["settings"]?.let(::decodeSettings) ?: return null
        val presetId = saved["presetID"]?.let { decodeOrNull(String.serializer(), it) }
        return Kept(settings, presetId).takeIf { settings.gains.size == SoundProfile.BAND_COUNT }
    }

    fun keep(settings: SoundSettings, presetId: String?, outputId: String) {
        storage.putString(key(outputId), BoomJson.encodeToString(Kept.serializer(), Kept(settings, presetId)))
        val order = storage.getString(ORDER)?.let { decodeOrNull(ListSerializer(String.serializer()), it) } ?: emptyList()
        if (order.firstOrNull() == outputId) return
        val next = listOf(outputId) + (order - outputId)
        next.drop(LIMIT).forEach { storage.remove(key(it)) }
        storage.putString(ORDER, BoomJson.encodeToString(ListSerializer(String.serializer()), next.take(LIMIT)))
    }

    private fun key(outputId: String) = "sound.output.$outputId"

    companion object {
        const val LIMIT = 20
        private const val ORDER = "sound.outputs"
    }
}
