package io.github.boomboom.logic

import java.util.UUID
import kotlin.math.abs
import kotlin.math.pow
import kotlin.math.round
import kotlin.math.truncate
import kotlin.math.withSign

/**
 * The ten sliders' sound as points of the parametric equaliser: the same five handles for every sound, and a few more
 * where those cannot follow the sliders.
 */
internal object WorkedOutPoints {
    private class Shape(val kind: EqualizerPoint.Kind, val frequency: Double, val q: Float)

    /**
     * The handles: Bass, Warmth, Voice, Clarity and Sparkle. Found by search, so that a point lies close to the curve
     * and its height is what is heard there.
     */
    private val handles = listOf(
        Shape(EqualizerPoint.Kind.LOW_SHELF, 68.0, 0.77f),
        Shape(EqualizerPoint.Kind.BELL, 130.0, 0.67f),
        Shape(EqualizerPoint.Kind.BELL, 743.0, 0.42f),
        Shape(EqualizerPoint.Kind.BELL, 4428.0, 0.54f),
        Shape(EqualizerPoint.Kind.HIGH_SHELF, 9000.0, 0.77f),
    )
    private const val LIMIT = 10

    /** Decibels the points may be away from the sliders' curve before another one is put in. */
    private const val TOLERANCE = 0.6

    /** Where the two curves are compared, in hertz: eight places to the octave from 30 Hz to 16 kHz. */
    private val places = DoubleArray(74) { 30 * (16_000.0 / 30).pow(it / 73.0) }

    fun points(gains: List<Float>): List<EqualizerPoint> {
        val wanted = KotlinSoundMath.response(SoundSettings(isEnabled = true, gains = gains), places)
        val shapes = handles.toMutableList()
        while (true) {
            val points = fitted(shapes, wanted)
            val curves = points.map(::response)
            val misses = places.indices.map { place -> abs(wanted[place] - curves.sumOf { it[place] }) }
            val worst = misses.indices.maxBy { misses[it] }
            if (shapes.size >= LIMIT || misses[worst] <= TOLERANCE) return points
            shapes += Shape(EqualizerPoint.Kind.BELL, round(places[worst]), 1.4f)
        }
    }

    /**
     * The gains that bring the points closest to the curve, by least squares: a point's effect is nearly in proportion
     * to its decibels, so four rounds are enough.
     */
    private fun fitted(shapes: List<Shape>, wanted: DoubleArray): List<EqualizerPoint> {
        // The ids are the same for every sound: the audio glides from one sound to the next, and a chosen point stays
        // chosen.
        var points = shapes.mapIndexed { index, shape ->
            EqualizerPoint(id = UUID(0, index + 1L), kind = shape.kind, frequency = shape.frequency, q = shape.q)
        }
        repeat(4) {
            val now = points.map(::response)
            val missing = DoubleArray(places.size) { place -> wanted[place] - now.sumOf { it[place] } }
            val slopes = points.mapIndexed { index, point ->
                val more = point.with(gain = point.gain + if (point.gain < 17) 0.1f else -0.1f)
                val step = (more.gain - point.gain).toDouble()
                val changed = response(more)
                DoubleArray(places.size) { place -> (changed[place] - now[index][place]) / step }
            }
            val equations = Array(slopes.size) { row ->
                DoubleArray(slopes.size + 1) { column ->
                    if (column == slopes.size) dot(slopes[row], missing)
                    else dot(slopes[row], slopes[column]) + if (row == column) 1e-6 else 0.0
                }
            }
            val changes = solve(equations)
            points = points.mapIndexed { index, point -> point.with(gain = point.gain + changes[index].toFloat()) }
        }
        return points.map { it.with(gain = truncate(it.gain * 10 + 0.5f.withSign(it.gain)) / 10) }
    }

    private fun dot(a: DoubleArray, b: DoubleArray): Double = a.indices.sumOf { a[it] * b[it] }

    /** Gauss-Jordan. The matrix is symmetric and positive, so the diagonal is never zero. */
    private fun solve(rows: Array<DoubleArray>): DoubleArray {
        for (pivot in rows.indices) {
            for (row in rows.indices) {
                if (row == pivot) continue
                val factor = rows[row][pivot] / rows[pivot][pivot]
                for (column in pivot until rows[row].size) rows[row][column] -= factor * rows[pivot][column]
            }
        }
        return DoubleArray(rows.size) { rows[it][rows.size] / rows[it][it] }
    }

    private fun response(point: EqualizerPoint): DoubleArray = KotlinSoundMath.response(
        SoundSettings(isEnabled = true, mode = EqualizerMode.PARAMETRIC, points = listOf(point)), places,
    )
}
