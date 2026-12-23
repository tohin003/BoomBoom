package io.github.boomboom.logic

import kotlinx.serialization.KSerializer
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.descriptors.SerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonDecoder
import java.util.UUID

/** What shapes the sound: the ten sliders, or the points the listener places. */
@Serializable
enum class EqualizerMode {
    @SerialName("graphic")
    GRAPHIC,

    @SerialName("parametric")
    PARAMETRIC,
}

/**
 * One point of the parametric equaliser. A value outside its range is brought into it, and one that is no number at
 * all leaves the old one: a point is always one the sound can use.
 */
@ConsistentCopyVisibility
@Serializable(with = EqualizerPoint.Serializer::class)
data class EqualizerPoint private constructor(
    /** What the sound knows the point by while it changes. */
    val id: UUID,
    val kind: Kind,
    /** Hertz, 20...20,000: the middle of a bell or a notch, the corner of a shelf or a cut. */
    val frequency: Double,
    /** Decibels, -18...+18. Only bells and shelves have it. */
    val gain: Float,
    /** How narrow the point is, 0.1...12. */
    val q: Float,
    val isEnabled: Boolean,
) {
    /** In the order of the C file's `BoomPointKind`. */
    @Serializable
    enum class Kind {
        @SerialName("bell")
        BELL,

        @SerialName("lowShelf")
        LOW_SHELF,

        @SerialName("highShelf")
        HIGH_SHELF,

        @SerialName("lowCut")
        LOW_CUT,

        @SerialName("highCut")
        HIGH_CUT,

        @SerialName("notch")
        NOTCH;

        /** False for the kinds that only take away: their gain means nothing. */
        val hasGain: Boolean get() = this == BELL || this == LOW_SHELF || this == HIGH_SHELF
    }

    /** The same point with other values. */
    fun with(
        kind: Kind = this.kind,
        frequency: Double = this.frequency,
        gain: Float = this.gain,
        q: Float = this.q,
        isEnabled: Boolean = this.isEnabled,
    ): EqualizerPoint = EqualizerPoint(
        id = id,
        kind = kind,
        frequency = if (frequency.isFinite()) frequency.coerceIn(FREQUENCY_RANGE) else this.frequency,
        // Adding zero turns a negative zero into a plain one, so that "no change" is never mistaken for one.
        gain = if (gain.isFinite()) gain.coerceIn(GAIN_RANGE) + 0f else this.gain,
        q = if (q.isFinite()) q.coerceIn(Q_RANGE) else this.q,
        isEnabled = isEnabled,
    )

    /** True when the point changes nothing. */
    val isFlat: Boolean get() = !isEnabled || (kind.hasGain && gain == 0f)

    companion object {
        /** The most points the sound takes. */
        const val LIMIT = 16
        val FREQUENCY_RANGE = 20.0..20_000.0
        val GAIN_RANGE = -18f..18f
        val Q_RANGE = 0.1f..12f

        operator fun invoke(
            id: UUID = UUID.randomUUID(),
            kind: Kind = Kind.BELL,
            frequency: Double = 1000.0,
            gain: Float = 0f,
            q: Float = 1f,
            isEnabled: Boolean = true,
        ): EqualizerPoint = EqualizerPoint(id, Kind.BELL, 1000.0, 0f, 1f, true).with(kind, frequency, gain, q, isEnabled)

        /** The points without repeated ids, and no more than the sound takes. */
        fun usable(points: List<EqualizerPoint>): List<EqualizerPoint> = points.distinctBy { it.id }.take(LIMIT)
    }

    @Serializable
    private class Saved(
        val id: String,
        val kind: Kind,
        val isEnabled: Boolean,
        val frequency: Double,
        val gain: Float,
        val q: Float,
    )

    internal object Serializer : KSerializer<EqualizerPoint> {
        override val descriptor: SerialDescriptor = Saved.serializer().descriptor

        override fun serialize(encoder: Encoder, value: EqualizerPoint) = encoder.encodeSerializableValue(
            Saved.serializer(),
            Saved(value.id.toString().uppercase(), value.kind, value.isEnabled, value.frequency, value.gain, value.q),
        )

        override fun deserialize(decoder: Decoder): EqualizerPoint {
            val saved = decoder.decodeSerializableValue(Saved.serializer())
            val id = try {
                UUID.fromString(saved.id)
            } catch (failure: IllegalArgumentException) {
                throw SerializationException("The point's id is no UUID.", failure)
            }
            // `invoke` by name: inside the class the bare call is the constructor, which checks nothing.
            return EqualizerPoint.invoke(id, saved.kind, saved.frequency, saved.gain, saved.q, saved.isEnabled)
        }
    }
}

/** A saved list of points. One that cannot be read (from a newer version, or damaged) is left out; the others stay. */
internal object PointListSerializer : KSerializer<List<EqualizerPoint>> {
    private val list = ListSerializer(EqualizerPoint.serializer())
    override val descriptor: SerialDescriptor = list.descriptor

    override fun serialize(encoder: Encoder, value: List<EqualizerPoint>) = list.serialize(encoder, value)

    override fun deserialize(decoder: Decoder): List<EqualizerPoint> {
        val json = decoder as? JsonDecoder ?: return EqualizerPoint.usable(list.deserialize(decoder))
        val saved = json.decodeJsonElement() as? JsonArray ?: return emptyList()
        return EqualizerPoint.usable(saved.mapNotNull { decodeOrNull(EqualizerPoint.serializer(), it) })
    }
}
