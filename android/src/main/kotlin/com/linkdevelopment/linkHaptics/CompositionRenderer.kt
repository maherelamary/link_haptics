package com.linkdevelopment.linkHaptics

import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import androidx.annotation.RequiresApi
import kotlin.math.max

/**
 * Tier 2 — composition primitives (Android 11+).
 *
 * Primitives are tuned by the device vendor, so a tap rendered this way feels
 * better than anything we could synthesise. They cannot sustain, though, so a
 * pattern containing a continuous event declines and drops to a waveform tier.
 */
internal object CompositionRenderer : HapticRenderer {
    /** Primitives are short by design; used when the device cannot report durations. */
    private const val ASSUMED_PRIMITIVE_MS = 15L

    /**
     * Defensive cap — the platform rejects oversized compositions.
     *
     * A pattern with more taps than this declines rather than being cut to
     * fit: the tiers below play every tap, and a pattern that silently loses
     * its tail while reporting `played` is worse than a blunter one.
     */
    private const val MAX_PRIMITIVES = 32

    /**
     * The longest pause this renderer will put between two primitives, or
     * before the first.
     *
     * A vibrator HAL has a maximum composition delay of its own, and the AOSP
     * reference implementation rejects anything over 1000 ms. The public SDK
     * does not expose the device's value, and `vibrate()` is asynchronous, so
     * a rejected composition would be reported as played while nothing is
     * felt. A pattern with a longer pause declines instead, and the tiers
     * below play every tap at its time.
     */
    internal const val MAX_PRIMITIVE_DELAY_MS = 1000L

    /** Scale 0.0 is "minimum perceivable", not silence, so never go below this. */
    private const val MIN_SCALE = 0.05f

    override fun render(vibrator: Vibrator, spec: HapticSpec): VibrationPlan? {
        if (Build.VERSION.SDK_INT < API_PRIMITIVES) return null
        // No primitive sustains, so a rumble would be silently dropped.
        if (spec.hasContinuous) return null
        if (!fitsComposition(spec)) return null
        return buildComposition(vibrator, spec)?.let(VibrationPlan::Effect)
    }

    /**
     * Whether a tap-only pattern fits in one composition: at least one tap,
     * no more than [MAX_PRIMITIVES], and no pause longer than
     * [MAX_PRIMITIVE_DELAY_MS].
     *
     * Pauses are measured start to start. The delay a composition actually
     * carries runs from the end of the previous primitive, so it is never
     * longer than this, and the check errs towards declining.
     */
    internal fun fitsComposition(spec: HapticSpec): Boolean {
        val taps = spec.transients
        if (taps.isEmpty() || taps.size > MAX_PRIMITIVES) return false

        var previousStart = 0L
        for (tap in taps) {
            if (tap.startMs - previousStart > MAX_PRIMITIVE_DELAY_MS) return false
            previousStart = tap.startMs
        }
        return true
    }

    @RequiresApi(API_PRIMITIVES)
    private fun buildComposition(vibrator: Vibrator, spec: HapticSpec): VibrationEffect? {
        val taps = spec.transients
        val primitives = taps.map { tap ->
            // Every candidate list holds the same primitives, so one missing
            // here is missing for every tap; decline rather than drop it.
            primitiveFor(vibrator, tap.sharpness) ?: return null
        }
        val delays = compositionDelays(
            startsMs = taps.map { it.startMs },
            lengthsMs = primitives.map { max(durationOf(vibrator, it), 1L) },
        )

        var composition = VibrationEffect.startComposition()
        for ((index, tap) in taps.withIndex()) {
            composition = composition.addPrimitive(
                primitives[index],
                tap.intensity.coerceIn(MIN_SCALE, 1f),
                delays[index].toInt(),
            )
        }
        return composition.compose()
    }

    /**
     * The delay to put before each tap so that it starts as near its own time
     * as the ones before it allow.
     *
     * A composition delay is measured from the end of the previous primitive,
     * not from the start of the pattern. Where taps overlap, the later one
     * waits its turn and ends later than its own time says, so the end is
     * counted from when each tap really plays. Counting it from the time
     * asked for handed that wait on to every tap after it.
     */
    internal fun compositionDelays(startsMs: List<Long>, lengthsMs: List<Long>): List<Long> {
        var previousEnd = 0L
        return startsMs.zip(lengthsMs) { start, length ->
            val delay = (start - previousEnd).coerceAtLeast(0L)
            previousEnd += delay + length
            delay
        }
    }

    /** Picks the crispest supported primitive matching the requested sharpness. */
    @RequiresApi(API_PRIMITIVES)
    private fun primitiveFor(vibrator: Vibrator, sharpness: Float): Int? {
        // PRIMITIVE_LOW_TICK only exists from API 31.
        val lowTick = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            VibrationEffect.Composition.PRIMITIVE_LOW_TICK
        } else {
            null
        }
        val click = VibrationEffect.Composition.PRIMITIVE_CLICK
        val tick = VibrationEffect.Composition.PRIMITIVE_TICK

        val preferred = when {
            sharpness >= 0.65f -> listOfNotNull(click, tick, lowTick)
            sharpness >= 0.35f -> listOfNotNull(tick, click, lowTick)
            else -> listOfNotNull(lowTick, tick, click)
        }
        return preferred.firstOrNull { vibrator.arePrimitivesSupported(it)[0] }
    }

    @RequiresApi(API_PRIMITIVES)
    private fun durationOf(vibrator: Vibrator, primitive: Int): Long =
        // getPrimitiveDurations arrived in API 31.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            vibrator.getPrimitiveDurations(primitive)[0].toLong()
        } else {
            ASSUMED_PRIMITIVE_MS
        }
}
