package io.github.boomboom.logic

import java.math.BigDecimal
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.Charset
import kotlin.math.pow
import kotlin.math.sqrt

/**
 * The text form of a parametric equaliser that AutoEq, Equalizer APO and Peace write:
 *
 *     Preamp: -6.2 dB
 *     Filter 1: ON PK Fc 105 Hz Gain 5.5 dB Q 0.70
 */
object EqualizerText {
    /** Why a text could not be used, in words for the listener. */
    enum class Problem(val text: String) {
        TOO_LARGE("This file is too large to be an equaliser setting."),
        NOT_TEXT("This file is not a text file."),
        EMPTY("There is nothing in this file."),
        GRAPHIC("This is a GraphicEQ file. Choose the one called ParametricEQ instead."),
        PER_CHANNEL("This file sets the left and the right side apart, which BoomBoom cannot do."),
        NO_FILTERS("No equaliser filters were found in this text."),
    }

    class Failure(val problem: Problem) : Exception(problem.text)

    /** A file larger than this is no equaliser setting: read no more than one byte beyond it. */
    const val MAX_BYTES = 256 * 1024

    internal class Correction(
        val preamp: Float,
        val points: List<EqualizerPoint>,
        private val filtersLeftOut: Int,
        private val linesLeftOut: Int,
        private val wasAdjusted: Boolean,
    ) {
        /** What the listener should know about what was left out or changed; null when all of it was used. */
        fun note(isPreampClamped: Boolean): String? =
            listOfNotNull(
                "It has ${points.size + filtersLeftOut} filters; the first ${points.size} are used."
                    .takeIf { filtersLeftOut > 0 },
                when (linesLeftOut) {
                    0 -> null
                    1 -> "One line could not be used."
                    else -> "$linesLeftOut lines could not be used."
                },
                "Some values were beyond the equaliser's range and were brought into it."
                    .takeIf { wasAdjusted || isPreampClamped },
            ).joinToString(" ").ifEmpty { null }
    }

    internal fun read(data: ByteArray): Correction {
        if (data.size > MAX_BYTES) throw Failure(Problem.TOO_LARGE)
        val text = text(data)
        val points = mutableListOf<EqualizerPoint>()
        var preamp = 0.0
        var filtersLeftOut = 0
        var linesLeftOut = 0
        var wasAdjusted = false
        for (whole in text.split(newline)) {
            // "# a comment", also at the end of a line.
            val line = whole.substringBefore('#').trim()
            if (line.isEmpty()) continue
            val command = line.substringBefore(':').trim().lowercase()
            val words = line.substringAfter(':', "").trim().lowercase().split(space).filter { it.isNotEmpty() }
            when {
                command == "graphiceq" -> throw Failure(Problem.GRAPHIC)
                command == "channel" -> if (words != listOf("all")) throw Failure(Problem.PER_CHANNEL)
                command == "preamp" -> {
                    val value = words.firstOrNull()?.let { number(it) }
                    if (value != null) preamp += value else linesLeftOut += 1
                }
                // An empty place in the program that wrote it.
                command.startsWith("filter") && words.getOrNull(1) == "none" -> Unit
                else -> {
                    val asked = if (command.startsWith("filter")) point(words) else null
                    if (asked == null) {
                        linesLeftOut += 1
                    } else if (points.size < EqualizerPoint.LIMIT) {
                        points += asked.point
                        if (asked.wasAdjusted) wasAdjusted = true
                    } else {
                        filtersLeftOut += 1
                    }
                }
            }
        }
        if (text.isBlank()) throw Failure(Problem.EMPTY)
        if (points.isEmpty()) throw Failure(Problem.NO_FILTERS)
        return Correction(preamp.toFloat(), points, filtersLeftOut, linesLeftOut, wasAdjusted)
    }

    internal fun write(preamp: Float, points: List<EqualizerPoint>): String {
        val lines = points.mapIndexed { index, point ->
            val state = if (point.isEnabled) "ON" else "OFF"
            val gain = if (point.kind.hasGain) " Gain ${plain(point.gain)} dB" else ""
            "Filter ${index + 1}: $state ${name(point.kind)} Fc ${plain(point.frequency)} Hz$gain Q ${plain(point.q)}"
        }
        return (listOf("Preamp: ${plain(preamp)} dB") + lines).joinToString("\n") + "\n"
    }

    /** Never "5.0E-4", which other programs may not read. */
    private fun plain(value: Number): String = BigDecimal(value.toString()).toPlainString()

    private fun name(kind: EqualizerPoint.Kind): String = when (kind) {
        EqualizerPoint.Kind.BELL -> "PK"
        EqualizerPoint.Kind.LOW_SHELF -> "LSC"
        EqualizerPoint.Kind.HIGH_SHELF -> "HSC"
        EqualizerPoint.Kind.LOW_CUT -> "HPQ"
        EqualizerPoint.Kind.HIGH_CUT -> "LPQ"
        EqualizerPoint.Kind.NOTCH -> "NO"
    }

    private fun kind(name: String): EqualizerPoint.Kind? = when (name) {
        "pk", "peq" -> EqualizerPoint.Kind.BELL
        "ls", "lsc" -> EqualizerPoint.Kind.LOW_SHELF
        "hs", "hsc" -> EqualizerPoint.Kind.HIGH_SHELF
        "hp", "hpq" -> EqualizerPoint.Kind.LOW_CUT
        "lp", "lpq" -> EqualizerPoint.Kind.HIGH_CUT
        "no" -> EqualizerPoint.Kind.NOTCH
        else -> null
    }

    /** UTF-8 or, as older Windows programs save it, UTF-16 or the Western code page. */
    private fun text(data: ByteArray): String {
        if (data.isEmpty()) throw Failure(Problem.EMPTY)
        if (data.startsWith(0xFF, 0xFE) || data.startsWith(0xFE, 0xFF)) {
            return decoded(data, 0, Charsets.UTF_16) ?: throw Failure(Problem.NOT_TEXT)
        }
        if (data.any { it in 0..8 || it in 14..31 }) throw Failure(Problem.NOT_TEXT)
        val start = if (data.startsWith(0xEF, 0xBB, 0xBF)) 3 else 0
        return decoded(data, start, Charsets.UTF_8) ?: decoded(data, start, Charset.forName("windows-1252"))
            ?: throw Failure(Problem.NOT_TEXT)
    }

    private fun ByteArray.startsWith(vararg bytes: Int): Boolean =
        size >= bytes.size && bytes.indices.all { this[it] == bytes[it].toByte() }

    /** Null when the bytes are not of this kind of text. */
    private fun decoded(data: ByteArray, start: Int, charset: Charset): String? = try {
        charset.newDecoder().decode(ByteBuffer.wrap(data, start, data.size - start)).toString()
    } catch (failure: CharacterCodingException) {
        null
    }

    private class Asked(val point: EqualizerPoint, val wasAdjusted: Boolean)

    /** The words after "Filter 1:", such as: on pk fc 105 hz gain 5.5 db q 0.70 */
    private fun point(words: List<String>): Asked? {
        if (words.size <= 3 || (words[0] != "on" && words[0] != "off")) return null
        val kind = kind(words[1]) ?: return null
        fun value(name: String, isFrequency: Boolean = false): Double? {
            val index = words.indexOf(name)
            return if (index < 0) null else words.getOrNull(index + 1)?.let { number(it, isFrequency) }
        }
        val frequency = value("fc", isFrequency = true)?.takeIf { it > 0 } ?: return null
        val gain = (if (kind.hasGain) value("gain") else 0.0) ?: return null
        val octaves = value("oct")
        val q = when {
            "q" in words -> value("q")?.takeIf { it > 0 } ?: return null
            octaves != null && octaves > 0 -> 2.0.pow(octaves / 2) / (2.0.pow(octaves) - 1)
            // What Equalizer APO takes when nothing is said: as steep as it gets without a hump, and a narrow notch.
            kind == EqualizerPoint.Kind.NOTCH -> EqualizerPoint.Q_RANGE.endInclusive.toDouble()
            kind == EqualizerPoint.Kind.BELL -> 1.0
            else -> sqrt(0.5)
        }
        val point = EqualizerPoint(
            kind = kind, frequency = frequency, gain = gain.toFloat(), q = q.toFloat(), isEnabled = words[0] == "on",
        )
        val wasAdjusted = point.frequency != frequency || point.gain != gain.toFloat() || point.q != q.toFloat()
        return Asked(point, wasAdjusted)
    }

    /** "5.5", "5.5dB", "5,5" and, for a frequency, "1,000". Nothing else that Kotlin would read as a number ("nan"). */
    private fun number(word: String, isFrequency: Boolean = false): Double? {
        var digits = word.removeSuffix("hz").removeSuffix("db")
        val comma = digits.lastIndexOf(',')
        if (comma >= 0) {
            val groupsThousands = '.' in digits || (isFrequency && digits.length - comma == 4)
            digits = digits.replace(",", if (groupsThousands) "" else ".")
        }
        return if (decimal.matches(digits)) digits.toDouble().takeIf { it.isFinite() } else null
    }

    private val decimal = Regex("""[+-]?(\d+(\.\d*)?|\.\d+)(e[+-]?\d+)?""")
    private val newline = Regex("""\R""")
    private val space = Regex("""\s+""")
}
