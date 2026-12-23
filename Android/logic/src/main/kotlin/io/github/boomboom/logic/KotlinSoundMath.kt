package io.github.boomboom.logic

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.cosh
import kotlin.math.exp
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * The equaliser's response curve in Kotlin: a faithful port of the functions of `BoomEqualizer.c` that draw it
 * (`boom_sound_response`, `boom_sound_peak_response` and what they call), so a preview or a test shows the same curve
 * as the audio gets. The engine answers [SoundMath] from the C file itself; this class's tests hold it to numbers
 * taken from the C file.
 */
object KotlinSoundMath : SoundMath {
    private const val BANDS = SoundProfile.BAND_COUNT
    private const val BAND_Q = 0.9911464986227944
    private const val SHELF_Q = 0.7071067811865476
    private const val BASS_FREQUENCY = 100.0
    private const val TREBLE_FREQUENCY = 10_000.0
    private const val RATE = SoundMath.SAMPLE_RATE

    /** The highest frequency a point is given at this rate, as in the C file. */
    private val highestFrequency = min(20_000.0, 0.45 * RATE)
    private val bandFrequency = SoundProfile.bandFrequencies.toDoubleArray()
    private val bandPlaces = DoubleArray(BANDS) { halfSineSquared(bandFrequency[it]) }

    private class Coef(val b0: Double, val b1: Double, val b2: Double, val a1: Double, val a2: Double)

    /** The filter as an analogue circuit would make it: numerator and denominator by powers of the frequency. */
    private class Analog(kind: EqualizerPoint.Kind, gainDb: Double, q: Double) {
        var n0 = 1.0
        var n1 = 0.0
        var n2 = 1.0
        var d0 = 1.0
        var d1 = 1 / q
        var d2 = 1.0

        init {
            val a = 10.0.pow(gainDb / 40)
            val root = sqrt(a)
            when (kind) {
                EqualizerPoint.Kind.BELL -> {
                    n1 = a / q
                    d1 = 1 / (a * q)
                }
                EqualizerPoint.Kind.LOW_SHELF -> {
                    n0 = a * a
                    n1 = a * root / q
                    n2 = a
                    d1 = root / q
                    d2 = a
                }
                EqualizerPoint.Kind.HIGH_SHELF -> {
                    n0 = a
                    n1 = a * root / q
                    n2 = a * a
                    d0 = a
                    d1 = root / q
                }
                EqualizerPoint.Kind.LOW_CUT -> n0 = 0.0
                EqualizerPoint.Kind.HIGH_CUT -> n2 = 0.0
                EqualizerPoint.Kind.NOTCH -> Unit
            }
        }

        fun power(x: Double): Double {
            val nr = n0 - n2 * x * x
            val ni = n1 * x
            val dr = d0 - d2 * x * x
            val di = d1 * x
            return (nr * nr + ni * ni) / (dr * dr + di * di)
        }
    }

    private fun squared(value: Double): Double = value * value

    /** `design` of the C file: the digital filter with the analogue one's poles, matched to its level. */
    private fun design(kind: EqualizerPoint.Kind, frequency: Double, gainDb: Double, q: Double): Coef {
        val designed = if (kind == EqualizerPoint.Kind.HIGH_SHELF) -abs(gainDb) else abs(gainDb)
        val isUpsideDown = kind.hasGain && designed != gainDb
        val analog = Analog(kind, if (kind.hasGain) designed else 0.0, q)
        val omega = 2 * PI * frequency / RATE
        val poleOmega = omega * sqrt(analog.d0 / analog.d2)
        val damping = analog.d1 / (2 * sqrt(analog.d0 * analog.d2))
        val radius = exp(-damping * poleOmega)
        val a1 = -2 * radius * if (damping <= 1) {
            cos(poleOmega * sqrt(1 - damping * damping))
        } else {
            cosh(poleOmega * sqrt(damping * damping - 1))
        }
        val a2 = radius * radius
        val atZero = squared(1 + a1 + a2)
        val atHalf = squared(1 - a1 + a2)
        val between = -4 * a2

        if (kind == EqualizerPoint.Kind.NOTCH) {
            val level = (1 + a1 + a2) / (4 * squared(sin(omega / 2)))
            return Coef(level, -2 * cos(omega) * level, level, a1, a2)
        }
        if (kind == EqualizerPoint.Kind.LOW_CUT) {
            val p1 = squared(sin(omega / 2))
            val p0 = 1 - p1
            val here = sqrt(atZero * p0 + atHalf * p1 + between * 4 * p0 * p1) * q / (4 * p1)
            val below = (1 + a1 + a2) / (omega * omega)
            val b0 = here * (below / here).pow(0.3)
            return Coef(b0, -2 * b0, b0, a1, a2)
        }
        val match = if (kind == EqualizerPoint.Kind.BELL) min(omega, PI * (0.65 + 0.22 * log10(q))) else omega
        val p1 = squared(sin(match / 2))
        val p0 = 1 - p1
        val p2 = 4 * p0 * p1
        val zero = analog.power(0.0) * atZero
        val half = analog.power(RATE / 2 / frequency) * atHalf
        val there = analog.power(match / omega) * (atZero * p0 + atHalf * p1 + between * p2)
        val middle = (there - zero * p0 - half * p1) / p2
        val w = 0.5 * (sqrt(zero) + sqrt(half))
        val b0 = 0.5 * (w + sqrt(max(w * w + middle, 0.0)))
        val b1 = 0.5 * (sqrt(zero) - sqrt(half))
        val b2 = -middle / (4 * b0)
        return if (isUpsideDown) Coef(1 / b0, a1 / b0, a2 / b0, b1 / b0, b2 / b0) else Coef(b0, b1, b2, a1, a2)
    }

    private fun halfSineSquared(frequency: Double): Double = squared(sin(PI * min(frequency, RATE / 2) / RATE))

    /** A filter's gain in decibels at a place given by [halfSineSquared]. */
    private fun decibelsAt(c: Coef, p1: Double): Double {
        val p0 = 1 - p1
        val p2 = 4 * p0 * p1
        val above = squared(c.b0 + c.b1 + c.b2) * p0 + squared(c.b0 - c.b1 + c.b2) * p1 - 4 * c.b0 * c.b2 * p2
        val below = squared(1 + c.a1 + c.a2) * p0 + squared(1 - c.a1 + c.a2) * p1 - 4 * c.a2 * p2
        val power = if (above > 0 && below > 0) above / below else 0.0
        return if (power > 1e-12) 10 * log10(power) else -120.0
    }

    private fun designBand(band: Int, gainDb: Double) =
        design(EqualizerPoint.Kind.BELL, bandFrequency[band], gainDb, BAND_Q)

    /**
     * Works out each band filter's own gain so that the ten together give exactly `wanted[i]` at band i's centre.
     * A band's filter also lifts its neighbours a little; left alone, ten sliders at +6 would give nearly +9.
     */
    private fun solveBands(wanted: List<Float>): DoubleArray {
        val filterDb = DoubleArray(BANDS) { wanted[it].toDouble() }
        if (filterDb.all { it == 0.0 }) return filterDb
        for (pass in 0 until 48) {
            val coefs = (0 until BANDS).filter { filterDb[it] != 0.0 }.map { designBand(it, filterDb[it]) }
            val errors = DoubleArray(BANDS) { band -> wanted[band] - coefs.sumOf { decibelsAt(it, bandPlaces[band]) } }
            if (errors.maxOf { abs(it) } < 0.002) break
            for (band in 0 until BANDS) filterDb[band] = (filterDb[band] + 0.7 * errors[band]).coerceIn(-36.0, 36.0)
        }
        return filterDb
    }

    /** The filters a set of settings comes to, without those that change nothing. */
    private fun filters(settings: SoundSettings): List<Coef> {
        if (!settings.isEnabled) return emptyList()
        val filters = mutableListOf<Coef>()
        when (settings.mode) {
            EqualizerMode.GRAPHIC -> {
                val wanted = List(BANDS) { bounded(settings.gains.getOrElse(it) { 0f }) }
                solveBands(wanted).forEachIndexed { band, gain -> if (gain != 0.0) filters += designBand(band, gain) }
            }
            EqualizerMode.PARAMETRIC -> EqualizerPoint.usable(settings.points).filterNot { it.isFlat }.mapTo(filters) {
                design(it.kind, min(it.frequency, highestFrequency), it.gain.toDouble(), it.q.toDouble())
            }
        }
        val bass = bounded(settings.bass).toDouble()
        val treble = bounded(settings.treble).toDouble()
        if (bass != 0.0) filters += design(EqualizerPoint.Kind.LOW_SHELF, BASS_FREQUENCY, bass, SHELF_Q)
        if (treble != 0.0) filters += design(EqualizerPoint.Kind.HIGH_SHELF, TREBLE_FREQUENCY, treble, SHELF_Q)
        return filters
    }

    /** The C file's bounds for a band or shelf: ±24 dB, and nothing for a value that is no number. */
    private fun bounded(decibels: Float): Float = if (decibels.isFinite()) decibels.coerceIn(-24f, 24f) else 0f

    override fun response(settings: SoundSettings, frequencies: DoubleArray): DoubleArray {
        val filters = filters(settings)
        return DoubleArray(frequencies.size) { index ->
            val place = halfSineSquared(frequencies[index])
            filters.sumOf { decibelsAt(it, place) }
        }
    }

    override fun peakResponse(settings: SoundSettings): Double {
        val everywhere = DoubleArray(121) { 20 * 1000.0.pow(it / 120.0) }   // 20 Hz to 20 kHz, twelve to the octave
        val points = if (settings.mode == EqualizerMode.PARAMETRIC) settings.points.filter { it.isEnabled } else emptyList()
        val decibels = response(settings, everywhere + points.map { min(it.frequency, highestFrequency) })
        return max(0.0, decibels.max())
    }
}
