package io.github.boomboom.logic

import io.github.boomboom.logic.EqualizerPoint.Kind
import kotlin.math.abs
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/**
 * `KotlinSoundMath` against numbers from the C file itself: `BoomEqualizer.c` was compiled with clang on the Mac and asked
 * (`boom_sound_response`, `boom_sound_peak_response` at 48 kHz) for these settings at these frequencies.
 *
 * Two builds gave numbers: one without fused multiply-adds (`-ffp-contract=off`, which is how the JVM computes) and one
 * as the iPhone app is built (clang on arm64 fuses `a*b+c`). They differ by at most 4.3e-9 dB, so one set of numbers
 * stands for both.
 */
class KotlinSoundMathTests {
    private val frequencies = doubleArrayOf(20.0, 32.0, 45.0, 100.0, 250.0, 1000.0, 3000.0, 8000.0, 10000.0, 16000.0, 20000.0)

    private class Reference(
        val settings: SoundSettings,
        val peak: Double,
        val response: DoubleArray,
        val fusedPeak: Double,
        val fusedResponse: DoubleArray,
    )

    private fun settings(gains: List<Float>, bass: Float, treble: Float, enabled: Boolean = true) =
        SoundSettings(isEnabled = enabled, gains = gains, bass = bass, treble = treble)

    private fun point(kind: Kind, frequency: Double, gain: Float, q: Float, isEnabled: Boolean = true) =
        EqualizerPoint(kind = kind, frequency = frequency, gain = gain, q = q, isEnabled = isEnabled)

    private fun points(vararg points: EqualizerPoint, bass: Float = 0f, treble: Float = 0f) =
        SoundSettings(isEnabled = true, mode = EqualizerMode.PARAMETRIC, points = points.toList(), bass = bass, treble = treble)

    private val references = mapOf(
        "flat, bass 9, treble 4" to Reference(
            settings(List(10) { 0f }, 9f, 4f),
            peak = 8.982924331526, response = doubleArrayOf(8.982924331526, 8.889640365832, 8.587757496478, 4.499991076146, 0.263233701171, 0.000597100048, 0.026019335319, 1.158754045652, 2.000000104316, 3.510581551969, 3.805759647856),
            fusedPeak = 8.982924331526, fusedResponse = doubleArrayOf(8.982924331526, 8.889640365834, 8.587757496475, 4.499991076145, 0.263233701172, 0.000597100048, 0.026019335319, 1.158754045652, 2.000000104316, 3.510581551969, 3.805759647856),
        ),
        "band 5 at +6" to Reference(
            settings(listOf(0f, 0f, 0f, 0f, 0f, 6f, 0f, 0f, 0f, 0f), 0f, 0f),
            peak = 5.997863178896, response = doubleArrayOf(0.000000269380, 0.000122691428, 0.000555051636, -0.006146388403, -0.001172596667, 5.998081887639, -0.268131116751, 0.000670211027, -0.005515497854, -0.000232629414, 0.000403415630),
            fusedPeak = 5.997863178900, fusedResponse = doubleArrayOf(0.000000269647, 0.000122691659, 0.000555051897, -0.006146388354, -0.001172596657, 5.998081887643, -0.268131116750, 0.000670211027, -0.005515497854, -0.000232629414, 0.000403415630),
        ),
        "ten bands at +6" to Reference(
            settings(List(10) { 6f }, 0f, 0f),
            peak = 6.307786497389, response = doubleArrayOf(2.896987336846, 5.999554463430, 5.883167237985, 5.801271124416, 6.000401175704, 5.999698582180, 5.720451022638, 6.001483941434, 6.041560864720, 5.999226225440, 4.351969893722),
            fusedPeak = 6.307786497389, fusedResponse = doubleArrayOf(2.896987336640, 5.999554463286, 5.883167237726, 5.801271124285, 6.000401175668, 5.999698582177, 5.720451022637, 6.001483941434, 6.041560864720, 5.999226225440, 4.351969893722),
        ),
        "bass boost preset" to Reference(
            settings(listOf(6f, 5f, 4f, 2.5f, 1f, 0f, 0f, 0f, 0f, 0f), 0f, 0f),
            peak = 6.063993037754, response = doubleArrayOf(2.941344845801, 5.999040952870, 5.460768920074, 4.198259713694, 2.500924381860, 0.000301232738, 0.004480721990, -0.000098186238, 0.000019579854, 0.000028234898, 0.000019659743),
            fusedPeak = 6.063993038191, fusedResponse = doubleArrayOf(2.941344846106, 5.999040953299, 5.460768920499, 4.198259713826, 2.500924381872, 0.000301232739, 0.004480721990, -0.000098186238, 0.000019579854, 0.000028234898, 0.000019659743),
        ),
        "rock with shelves" to Reference(
            settings(listOf(5f, 4f, 3f, 1.5f, -0.5f, -1f, 0.5f, 2.5f, 3.5f, 4.5f), -3f, 2.5f),
            peak = 6.750136194725, response = doubleArrayOf(-0.536296588019, 2.031305150106, 1.609515471825, 1.727471902023, 1.423967134528, -1.001111693358, 1.679309527398, 4.219973062739, 5.165562116609, 6.698101222054, 5.678687461819),
            fusedPeak = 6.750136194726, fusedResponse = doubleArrayOf(-0.536296588050, 2.031305150093, 1.609515471848, 1.727471901906, 1.423967134522, -1.001111693356, 1.679309527399, 4.219973062739, 5.165562116609, 6.698101222055, 5.678687461819),
        ),
        "zigzag at the limits" to Reference(
            settings(listOf(12f, -12f, 12f, -12f, 12f, -12f, 12f, -12f, 12f, -12f), 0f, 0f),
            peak = 12.064201594384, response = doubleArrayOf(5.790634044664, 11.999599349929, 1.194838929476, 3.746540744267, -11.999451679300, -11.999883923259, -1.770586462024, 11.998623158355, 3.332124478592, -11.999762857116, -8.532068889394),
            fusedPeak = 12.064201592271, fusedResponse = doubleArrayOf(5.790634041556, 11.999599345812, 1.194838925237, 3.746540739924, -11.999451683449, -11.999883924720, -1.770586462285, 11.998623158491, 3.332124478706, -11.999762856958, -8.532068889273),
        ),
        "switched off" to Reference(
            settings(listOf(5f, 4f, 3f, 1.5f, -0.5f, -1f, 0.5f, 2.5f, 3.5f, 4.5f), 5f, 5f, enabled = false),
            peak = 0.000000000000, response = doubleArrayOf(0.000000000000, 0.000000000000, 0.000000000000, 0.000000000000, 0.000000000000, 0.000000000000, 0.000000000000, 0.000000000000, 0.000000000000, 0.000000000000, 0.000000000000),
            fusedPeak = 0.000000000000, fusedResponse = doubleArrayOf(0.000000000000, 0.000000000000, 0.000000000000, 0.000000000000, 0.000000000000, 0.000000000000, 0.000000000000, 0.000000000000, 0.000000000000, 0.000000000000, 0.000000000000),
        ),
        "a bell" to Reference(
            points(point(Kind.BELL, 1_000.0, 6f, 1.4f)),
            peak = 6.000000000000, response = doubleArrayOf(0.001326430813, 0.003398549123, 0.006729929552, 0.033596983255, 0.225499296013, 6.000000000000, 0.424002057743, 0.049394854978, 0.030276861598, 0.010534511790, 0.006787685370),
            fusedPeak = 6.000000000000, fusedResponse = doubleArrayOf(0.001326430813, 0.003398549123, 0.006729929552, 0.033596983255, 0.225499296013, 6.000000000000, 0.424002057743, 0.049394854978, 0.030276861598, 0.010534511790, 0.006787685370),
        ),
        "a low shelf" to Reference(
            points(point(Kind.LOW_SHELF, 120.0, 8f, 0.7f)),
            peak = 7.988247462613, response = doubleArrayOf(7.988247462613, 7.942164518565, 7.801616134738, 5.293451052086, 0.484360317173, 0.004331764281, 0.000291335094, 0.000035979847, 0.000022128836, 0.000007729564, 0.000004985612),
            fusedPeak = 7.988247462612, fusedResponse = doubleArrayOf(7.988247462612, 7.942164518565, 7.801616134738, 5.293451052087, 0.484360317172, 0.004331764281, 0.000291335094, 0.000035979847, 0.000022128836, 0.000007729564, 0.000004985612),
        ),
        "a high shelf" to Reference(
            points(point(Kind.HIGH_SHELF, 7_000.0, -6.5f, 0.9f)),
            peak = 0.246691897690, response = doubleArrayOf(0.000020383318, 0.000052179960, 0.000103183679, 0.000509382533, 0.003176778010, 0.048809979354, 0.246683187055, -4.479786080670, -5.942867538571, -6.694201944785, -6.686272876915),
            fusedPeak = 0.246691897690, fusedResponse = doubleArrayOf(0.000020383318, 0.000052179960, 0.000103183679, 0.000509382533, 0.003176778010, 0.048809979354, 0.246683187055, -4.479786080670, -5.942867538571, -6.694201944785, -6.686272876915),
        ),
        "a low cut" to Reference(
            points(point(Kind.LOW_CUT, 60.0, 0f, 0.7f)),
            peak = 0.000000000000, response = doubleArrayOf(-19.157550808368, -11.304339432895, -6.266540455936, -0.585375837877, -0.024549700011, -0.000694377903, -0.000071606683, -0.000010037013, -0.000006470817, -0.000002734508, -0.000002019096),
            fusedPeak = 0.000000000000, fusedResponse = doubleArrayOf(-19.157550808358, -11.304339433058, -6.266540455928, -0.585375837871, -0.024549700011, -0.000694377903, -0.000071606683, -0.000010037013, -0.000006470816, -0.000002734507, -0.000002019096),
        ),
        "a high cut that rings" to Reference(
            points(point(Kind.HIGH_CUT, 9_000.0, 0f, 3f)),
            peak = 9.599341020327, response = doubleArrayOf(0.000040942746, 0.000104813752, 0.000207274313, 0.001023617126, 0.006399264587, 0.102864551171, 0.964318445717, 8.813549663114, 7.138552519478, -7.512857753106, -13.139867611266),
            fusedPeak = 9.599341020327, fusedResponse = doubleArrayOf(0.000040942746, 0.000104813752, 0.000207274313, 0.001023617126, 0.006399264587, 0.102864551171, 0.964318445717, 8.813549663114, 7.138552519478, -7.512857753106, -13.139867611266),
        ),
        "a notch" to Reference(
            points(point(Kind.NOTCH, 3_100.0, 0f, 2f)),
            peak = 0.000000000000, response = doubleArrayOf(-0.000045200693, -0.000115727862, -0.000228901069, -0.001132136575, -0.007148922789, -0.138528228121, -17.716682452555, -0.220935722246, -0.127268834793, -0.047838682034, -0.034471188269),
            fusedPeak = 0.000000000000, fusedResponse = doubleArrayOf(-0.000045200693, -0.000115727862, -0.000228901069, -0.001132136575, -0.007148922789, -0.138528228121, -17.716682452555, -0.220935722246, -0.127268834793, -0.047838682034, -0.034471188269),
        ),
        "bells near the top" to Reference(
            points(point(Kind.BELL, 18_500.0, 9f, 0.3f), point(Kind.BELL, 20_000.0, -18f, 12f)),
            peak = 8.003166914999, response = doubleArrayOf(0.000155592527, 0.000398304019, 0.000787620997, 0.003887883712, 0.024233586845, 0.370083919678, 2.449871486720, 6.789559199758, 7.589177051018, 7.293227909889, -9.214250802122),
            fusedPeak = 8.003166914999, fusedResponse = doubleArrayOf(0.000155592527, 0.000398304019, 0.000787620997, 0.003887883712, 0.024233586845, 0.370083919678, 2.449871486720, 6.789559199758, 7.589177051018, 7.293227909889, -9.214250802122),
        ),
        "all kinds, one switched off, with shelves" to Reference(
            points(
                point(Kind.LOW_CUT, 30.0, 0f, 0.7f), point(Kind.LOW_SHELF, 105.0, 5.5f, 0.7f), point(Kind.BELL, 420.0, -3.2f, 1.1f),
                point(Kind.BELL, 1_000.0, 18f, 1f, isEnabled = false), point(Kind.BELL, 2_900.0, 4.1f, 3.3f),
                point(Kind.HIGH_SHELF, 10_000.0, -4f, 0.7f), point(Kind.HIGH_CUT, 17_000.0, 0f, 0.7f),
                bass = 3f, treble = -2f,
            ),
            peak = 7.391222647411, response = doubleArrayOf(0.585334431169, 5.819277779303, 7.291191333375, 4.290591441700, -1.052912894044, -0.503658697331, 3.855955518748, -1.585965142711, -3.080940693311, -7.694941934659, -10.950408883576),
            fusedPeak = 7.391222647409, fusedResponse = doubleArrayOf(0.585334431489, 5.819277779404, 7.291191333329, 4.290591441711, -1.052912894013, -0.503658697297, 3.855955518782, -1.585965142677, -3.080940693277, -7.694941934625, -10.950408883542),
        ),
    )

    @Test
    fun theCurveAgreesWithTheCFile() {
        for ((name, reference) in references) {
            val response = KotlinSoundMath.response(reference.settings, frequencies)
            for (index in frequencies.indices) {
                val tolerance = if (frequencies[index] < 250) 5e-4 else 2e-5
                assertTrue(
                    abs(response[index] - reference.response[index]) < tolerance,
                    "$name at ${frequencies[index]} Hz: ${response[index]}, the C file says ${reference.response[index]}",
                )
                assertTrue(
                    abs(response[index] - reference.fusedResponse[index]) < tolerance,
                    "$name at ${frequencies[index]} Hz: ${response[index]}, the fused build says ${reference.fusedResponse[index]}",
                )
            }
        }
    }

    @Test
    fun thePeakAgreesWithTheCFile() {
        for ((name, reference) in references) {
            val peak = KotlinSoundMath.peakResponse(reference.settings)
            assertTrue(abs(peak - reference.peak) < 5e-4, "$name: $peak, the C file says ${reference.peak}")
            assertTrue(abs(peak - reference.fusedPeak) < 5e-4, "$name: $peak, the fused build says ${reference.fusedPeak}")
        }
    }
    @Test
    fun theBandCentresAreTheCFilesAndEveryBandReachesItsGainThereWhateverItsNeighboursAre() {
        assertEquals(listOf(32.0, 64.0, 125.0, 250.0, 500.0, 1000.0, 2000.0, 4000.0, 8000.0, 16000.0), SoundProfile.bandFrequencies)
        val wanted = listOf(12f, -12f, 12f, -12f, 12f, -12f, 12f, -12f, 12f, -12f)
        val response = KotlinSoundMath.response(
            SoundSettings(isEnabled = true, gains = wanted), SoundProfile.bandFrequencies.toDoubleArray(),
        )
        for (index in wanted.indices) assertTrue(abs(response[index] - wanted[index]) < 0.01, "band $index: ${response[index]}")
    }

    @Test
    fun nothingToDrawGivesNothing() {
        assertEquals(0, KotlinSoundMath.response(SoundSettings(isEnabled = true), DoubleArray(0)).size)
        assertEquals(0.0, KotlinSoundMath.peakResponse(SoundSettings(isEnabled = true)))
        // Cutting only: the curve never rises, so the peak is the floor of 0.
        assertEquals(0.0, KotlinSoundMath.peakResponse(SoundSettings(isEnabled = true, gains = List(10) { -6f })))
    }
}
