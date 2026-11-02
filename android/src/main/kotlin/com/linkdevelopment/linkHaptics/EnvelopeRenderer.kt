package com.linkdevelopment.linkHaptics

import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import androidx.annotation.RequiresApi
import kotlin.math.abs

/**
 * Tier 1 — real intensity/sharpness envelopes (Android 16 on capable hardware).
 *
 * This is the only tier that reproduces a pattern faithfully: Android's
 * `BasicEnvelopeBuilder` speaks the same intensity/sharpness language as
 * Core Haptics, so curves survive the crossing more or less intact.
 *
 * The whole pattern becomes one envelope. Transients are folded in as spikes
 * one control point wide, and gaps between events become zero-intensity
 * points, which costs budget but keeps the timing honest.
 */
internal object EnvelopeRenderer : HapticRenderer {
    private const val DEFAULT_MIN_STEP_MS = 20L
    private const val DEFAULT_MAX_STEP_MS = 1_000L
    private const val DEFAULT_MAX_POINTS = 16
    private const val DEFAULT_MAX_TOTAL_MS = 5_000L

    override fun render(vibrator: Vibrator, spec: HapticSpec): VibrationPlan? {
        if (Build.VERSION.SDK_INT < API_ENVELOPES) return null
        if (!vibrator.areEnvelopeEffectsSupported()) return null
        return buildEnvelope(vibrator, spec)?.let(VibrationPlan::Effect)
    }

    @RequiresApi(API_ENVELOPES)
    private fun buildEnvelope(vibrator: Vibrator, spec: HapticSpec): VibrationEffect? {
        // The hardware advertises its own budgets; the fallbacks are the
        // minimums AOSP requires a compliant device to support.
        val info = vibrator.envelopeEffectInfo
        val minStep = info.minControlPointDurationMillis
            .takeIf { it > 0 }?.coerceAtLeast(1L) ?: DEFAULT_MIN_STEP_MS
        val maxStep = info.maxControlPointDurationMillis
            .takeIf { it > 0 } ?.coerceAtLeast(minStep) ?: DEFAULT_MAX_STEP_MS.coerceAtLeast(minStep)
        val maxPoints = info.maxSize.takeIf { it > 0 }?.coerceAtLeast(4) ?: DEFAULT_MAX_POINTS
        val maxTotal = info.maxDurationMillis
            .takeIf { it > 0 }?.coerceAtLeast(minStep * 2) ?: DEFAULT_MAX_TOTAL_MS

        // Reserve room for the initial attack ramp and the trailing zero point.
        // A pattern longer than the device allows declines rather than being
        // cut short: the waveform tiers play all of it.
        if (spec.durationMs > maxTotal - 2 * minStep) return null
        val length = spec.durationMs.coerceAtLeast(minStep)

        val points = envelopeTimeline(spec, minStep, length) ?: return null
        // A last point played late can run just past the end.
        if (points.last().first > maxTotal - 2 * minStep) return null

        // So does one that needs more points than the device takes. Thinning
        // them out to fit lost whole taps while the call reported `played`.
        if (!fitsEnvelope(points, maxStep, maxPoints)) return null

        var builder = VibrationEffect.BasicEnvelopeBuilder()
            .setInitialSharpness(points.first().third.coerceIn(0f, 1f))
        var previousTime = 0L
        var previous: Triple<Long, Float, Float>? = null
        var durationLeft = maxTotal - minStep

        for (point in points) {
            if (durationLeft < minStep) break
            val segment = if (point.first == 0L) minStep else point.first - previousTime
            var remaining = segment.coerceAtMost(durationLeft)

            // Split segments longer than the device's maximum control point
            // duration, interpolating linearly so ramps stay ramps.
            while (remaining > maxStep) {
                val fraction = (segment - remaining + maxStep).toFloat() / segment.toFloat()
                val fromIntensity = previous?.second ?: 0f
                val fromSharpness = previous?.third ?: point.third
                builder = builder.addControlPoint(
                    (fromIntensity + (point.second - fromIntensity) * fraction).coerceIn(0f, 1f),
                    (fromSharpness + (point.third - fromSharpness) * fraction).coerceIn(0f, 1f),
                    maxStep,
                )
                remaining -= maxStep
                durationLeft -= maxStep
            }

            val stepDuration = remaining.coerceIn(minStep, maxStep)
            builder = builder.addControlPoint(
                point.second.coerceIn(0f, 1f),
                point.third.coerceIn(0f, 1f),
                stepDuration,
            )
            durationLeft -= stepDuration
            previousTime = point.first
            previous = point
        }

        val last = previous ?: return null

        // A basic envelope must end at zero intensity; the API throws otherwise.
        if (last.second > 0f) {
            builder = builder.addControlPoint(0f, last.third.coerceIn(0f, 1f), minStep)
        }
        return builder.build()
    }

    /**
     * Whether [points] fit in one envelope on hardware taking [maxPoints].
     *
     * Android counts the start of an envelope as a point too. Given more than
     * the hardware takes it splits the effect, and on Android 16 each split
     * drops a step, which can be the end of a fade or a whole pause. So a
     * pattern that would need splitting does not fit.
     *
     * A ramp longer than [maxStep] takes several points, and an envelope that
     * ends loud takes one more to finish on zero.
     */
    internal fun fitsEnvelope(
        points: List<Triple<Long, Float, Float>>,
        maxStep: Long,
        maxPoints: Int,
    ): Boolean {
        // One for the start, and one for the closing zero where it is needed.
        var needed = if (points.last().second > 0f) 2L else 1L
        var previousTime = 0L
        for ((time, _, _) in points) {
            // Rounded up, and never none: the first point is at 0 ms.
            needed += ((time - previousTime + maxStep - 1) / maxStep).coerceAtLeast(1L)
            previousTime = time
        }
        return needed <= maxPoints
    }
}

/**
 * The (time, intensity, sharpness) points an envelope passes through, in
 * milliseconds from the pattern start, at least [minStep] apart.
 *
 * Built in two passes. The first takes the points the events themselves
 * define — their edges and curve points — and enforces the spacing on those
 * alone, so an event's start is never crowded out by any silence added for
 * it. [spacedPoints] says what becomes of points that crowd each other.
 *
 * Every control point is a *ramp* from the one before it, so a level that
 * changes at once needs a point one step ahead, holding the old level until
 * then. Each start gets one wherever something is already playing, and so
 * does each step in a curve and each event that ends while a quieter one
 * plays on. Without it a rumble under a tap would climb to the tap's strength
 * over its whole length.
 *
 * The second writes the silence down. Two neighbouring points with nothing
 * between them would leave the vibrator gliding from the end of one event to
 * the start of the next, buzzing through the gap. Where two points are at
 * least two steps apart, a point one step inside each loud end is added
 * wherever that spot is silent, so the gap holds at zero and each edge rises
 * or falls as fast as the hardware allows. An end that is already silent
 * needs no such point, and on hardware with a small point budget a wasted one
 * can be what pushes the pattern off this tier. A narrower gap is too short
 * for the hardware to show silence in, and is left to ramp across.
 *
 * Returns null when fewer than two points survive the spacing.
 */
internal fun envelopeTimeline(
    spec: HapticSpec,
    minStep: Long,
    length: Long,
): List<Triple<Long, Float, Float>>? {
    val times = sortedSetOf(0L, length)
    for (event in spec.events) {
        times.add(event.startMs)
        when (event) {
            is ContinuousSpec -> {
                times.add(event.endMs)
                for ((t, _) in event.intensity + event.sharpness) times.add(event.timeOf(t))
            }

            // A transient is sampled as a spike minStep wide, so its far edge
            // is where it has already fallen silent.
            is TransientSpec -> times.add(event.startMs + minStep)
        }
    }

    val starts = spec.events.map { it.startMs }.toSet()
    val holds = times.filter { it in starts || spec.stepsAt(it, minStep) }
        .map { it - minStep }
        .filter { it > 0 && it !in times && spec.levelFrom(it, minStep).first > 0f }
        .toSet()

    val edges = spacedPoints(
        spec,
        times = (times + holds).map { it.coerceIn(0L, length) }.toSortedSet().toList(),
        starts = starts,
        holds = holds,
        minStep = minStep,
    )
    if (edges.size < 2) return null

    val timeline = mutableListOf(edges.first())
    for ((from, to) in edges.zipWithNext()) {
        val gap = to.first - from.first
        if (gap >= 2 * minStep) {
            var fall = from.second > 0f
            val rise = to.second > 0f
            // Room for both only from three steps up, or the two would sit
            // closer than the hardware allows. With room for one, it goes
            // before the next event, keeping its onset crisp at the cost of a
            // slower fall from the one before.
            if (fall && rise && gap < 3 * minStep) fall = false
            for ((t, wanted) in listOf(from.first + minStep to fall, to.first - minStep to rise)) {
                if (!wanted) continue
                val (intensity, sharpness) = spec.levelFrom(t, minStep)
                if (intensity == 0f) timeline.add(Triple(t, intensity, sharpness))
            }
        }
        timeline.add(to)
    }
    return timeline
}

/**
 * The points at [times], no two closer than [minStep].
 *
 * Points with room come out as they are, at the level about to play. The
 * exception is where a level is cut off while it climbs, as when a quieter
 * rumble follows a fade-in. Its top is played there instead, or it would never
 * be reached, and the new level follows one step later.
 *
 * Where some fall less than a step after the last one kept, the hardware
 * cannot show them all:
 *
 * - An event's start replaces a point before it that is no louder. A rumble
 *   running a few milliseconds long into a tap is a blur, while a tap that
 *   vanishes is a lost haptic.
 * - Otherwise one of them is played late, one step after the last point, if
 *   the envelope would miss it. It would miss a peak louder than the points
 *   either side, such as a tap just after a rumble starts or the top of a
 *   short spike. And it would miss a new level where the next point is too far
 *   off to stand in for it: a drop would become a fade to that point.
 * - The rest are dropped, since the envelope passes close to them anyway.
 *
 * Late means by less than one step, and the points after are not pushed back.
 */
private fun spacedPoints(
    spec: HapticSpec,
    times: List<Long>,
    starts: Set<Long>,
    holds: Set<Long>,
    minStep: Long,
): List<Triple<Long, Float, Float>> {
    fun Pair<Float, Float>.at(t: Long) = Triple(t, first, second)
    fun levelAt(t: Long) = spec.levelFrom(t, minStep).at(t)
    fun pointAt(t: Long) =
        if (spec.cutsOffAClimbAt(t, minStep)) spec.levelUpTo(t, minStep).at(t) else levelAt(t)

    val kept = mutableListOf(levelAt(times.first()))
    var lastIsLate = false
    var next = 1
    while (true) {
        val last = kept.last()
        val slot = last.first + minStep
        val crowded = times.drop(next).takeWhile { it < slot }

        val start = crowded.firstOrNull { it in starts }?.let(::pointAt)
        if (start != null && !lastIsLate && last.first !in starts) {
            val before = crowded.filter { it < start.first }.map { spec.peakAt(it, minStep).first }
            val either = maxOf(kept.getOrNull(kept.lastIndex - 1)?.second ?: 0f, start.second)
            if ((before + last.second).none { it > either + LEVEL_TOLERANCE }) {
                // Still spaced: it is later than the point it replaces.
                kept[kept.lastIndex] = start
                next = times.indexOf(start.first) + 1
                continue
            }
        }

        // Past the last point an envelope closes on silence, one step on.
        val after = times.getOrNull(next + crowded.size)?.let(::pointAt)
        val end = after ?: Triple(slot, 0f, last.third)
        val here = levelAt(slot)
        val passing = last.towards(end, slot)
        // The next point stands in for a peak as loud as itself, but not for
        // that of a rumble already over, if there is room to fall silent
        // between the two.
        val isOver = spec.continuous.any { it.endMs in crowded } && end.first >= slot + 2 * minStep
        val standIn =
            if (isOver) minOf(end.second, maxOf(here.second, passing.second)) else end.second
        val peak = crowded.map { spec.peakAt(it, minStep).at(slot) }
            .maxByOrNull { it.second }
            ?.takeIf { it.second > maxOf(last.second, standIn) + LEVEL_TOLERANCE }

        // Nothing can be missed on the way to the next point unless a point was
        // passed over, or the last one is a peak and the level has moved on.
        val mayMiss = crowded.isNotEmpty() || !last.isCloseTo(levelAt(last.first))
        val missesLevel = mayMiss && when {
            end.first >= slot + minStep -> !here.isCloseTo(passing)
            else -> here.second > passing.second + LEVEL_TOLERANCE
        }

        lastIsLate = peak != null || missesLevel
        when {
            peak != null && peak.second > here.second -> kept.add(peak)
            lastIsLate -> kept.add(here)
            after != null -> kept.add(after)
            else -> break
        }
        while (next < times.size && times[next] <= kept.last().first) next++
    }

    // A hold is wasted on a climb that goes on to its top, if the ramp to there
    // passes through it anyway.
    return kept.filterIndexed { i, point ->
        val top = kept.getOrNull(i + 1)?.takeIf { spec.cutsOffAClimbAt(it.first, minStep) }
        point.first !in holds || top == null || !point.isCloseTo(kept[i - 1].towards(top, point.first))
    }
}

/** A difference in level too small to spend a control point on. */
private const val LEVEL_TOLERANCE = 0.05f

/** Whether the level at [atMs] changes at once, while something is playing. */
private fun HapticSpec.stepsAt(atMs: Long, minStep: Long): Boolean {
    val (fromIntensity, fromSharpness) = sampleAt(atMs, minStep)
    val (toIntensity, toSharpness) = levelFrom(atMs, minStep)
    return !Triple(atMs, fromIntensity, fromSharpness).isCloseTo(Triple(atMs, toIntensity, toSharpness))
}

/** Whether a level still climbing one step before [atMs] drops there. */
private fun HapticSpec.cutsOffAClimbAt(atMs: Long, minStep: Long): Boolean {
    // A curve point can fall between two milliseconds, with the climb to it
    // still under way at the first. It is a drop only if the next is lower too.
    val around = listOf(atMs - minStep, atMs, atMs + 1).maxOf { levelFrom(it, minStep).first }
    return levelUpTo(atMs, minStep).first > around + LEVEL_TOLERANCE
}

private fun Triple<Long, Float, Float>.isCloseTo(other: Triple<Long, Float, Float>): Boolean {
    if (abs(second - other.second) > LEVEL_TOLERANCE) return false
    // Sharpness says nothing where there is nothing to feel.
    return (second == 0f && other.second == 0f) || abs(third - other.third) <= LEVEL_TOLERANCE
}

/** The point the ramp to [end] passes through at [atMs]. */
private fun Triple<Long, Float, Float>.towards(
    end: Triple<Long, Float, Float>,
    atMs: Long,
): Triple<Long, Float, Float> {
    val along = (atMs - first).toFloat() / (end.first - first)
    return Triple(atMs, second + (end.second - second) * along, third + (end.third - third) * along)
}
