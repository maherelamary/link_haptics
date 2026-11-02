package com.linkdevelopment.linkHaptics

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * Covers the platform-independent half of the Android implementation: parsing
 * the map from Dart, flattening overlapping events onto one timeline, and
 * sampling that timeline into waveform runs. None of this touches android.os,
 * so it runs as a plain JVM test.
 */
internal class HapticSpecTest {
    private fun transient(delayMs: Int, intensity: Double, sharpness: Double = 0.5) =
        mapOf(
            "type" to "transient",
            "delayMs" to delayMs,
            "intensity" to intensity,
            "sharpness" to sharpness,
        )

    private fun continuous(
        delayMs: Int,
        durationMs: Int,
        intensity: List<Pair<Double, Double>>,
        sharpness: List<Pair<Double, Double>> = listOf(0.0 to 0.5, 1.0 to 0.5),
    ) = mapOf(
        "type" to "continuous",
        "delayMs" to delayMs,
        "durationMs" to durationMs,
        "intensityCurve" to intensity.map { mapOf("time" to it.first, "value" to it.second) },
        "sharpnessCurve" to sharpness.map { mapOf("time" to it.first, "value" to it.second) },
    )

    // ── Parsing ──────────────────────────────────────────────────────────

    @Test
    fun parse_readsTransientsAndContinuous() {
        val spec = HapticSpec.parse(
            listOf(
                transient(delayMs = 0, intensity = 0.8),
                continuous(delayMs = 100, durationMs = 200, intensity = listOf(0.0 to 1.0, 1.0 to 0.0)),
            ),
        )

        assertEquals(1, spec.transients.size)
        assertEquals(1, spec.continuous.size)
        assertTrue(spec.hasContinuous)
        assertEquals(300L, spec.durationMs)
    }

    @Test
    fun parse_dropsMalformedEntriesInsteadOfFailing() {
        val spec = HapticSpec.parse(
            listOf(
                transient(delayMs = 0, intensity = 0.8),
                mapOf("type" to "transient"), // missing fields
                mapOf("type" to "nonsense"),
                "not a map",
                continuous(delayMs = 0, durationMs = 0, intensity = listOf(0.0 to 1.0)), // zero length
            ),
        )

        assertEquals(1, spec.transients.size)
        assertEquals(0, spec.continuous.size)
    }

    @Test
    fun parse_dropsATapWithNoIntensity() {
        // A primitive's lowest scale is still felt, so a silent tap has to go
        // before a renderer sees it.
        val spec = HapticSpec.parse(
            listOf(
                transient(delayMs = 0, intensity = 0.0),
                transient(delayMs = 100, intensity = 0.01),
            ),
        )

        assertEquals(listOf(100L), spec.transients.map { it.startMs })
        assertTrue(HapticSpec.parse(listOf(transient(delayMs = 0, intensity = 0.0))).isEmpty)
    }

    @Test
    fun parse_clampsValuesOutOfRange() {
        val spec = HapticSpec.parse(listOf(transient(delayMs = 0, intensity = 5.0, sharpness = -2.0)))

        assertEquals(1f, spec.transients[0].intensity)
        assertEquals(0f, spec.transients[0].sharpness)
    }

    // ── Sampling ─────────────────────────────────────────────────────────

    @Test
    fun sampleAt_followsAContinuousCurve() {
        val spec = HapticSpec.parse(
            listOf(continuous(delayMs = 0, durationMs = 100, intensity = listOf(0.0 to 0.0, 1.0 to 1.0))),
        )

        assertEquals(0f, spec.sampleAt(0, 20).first)
        assertEquals(0.5f, spec.sampleAt(50, 20).first, absoluteTolerance = 0.01f)
        assertEquals(1f, spec.sampleAt(100, 20).first)
    }

    @Test
    fun sampleAt_isSilentOutsideTheEvent() {
        val spec = HapticSpec.parse(
            listOf(continuous(delayMs = 50, durationMs = 50, intensity = listOf(0.0 to 1.0, 1.0 to 1.0))),
        )

        assertEquals(0f, spec.sampleAt(0, 20).first)
        assertEquals(1f, spec.sampleAt(75, 20).first)
        assertEquals(0f, spec.sampleAt(200, 20).first)
    }

    @Test
    fun sampleAt_loudestOverlappingEventWinsAndCarriesItsSharpness() {
        // A soft rumble with a hard tap on top of it.
        val spec = HapticSpec.parse(
            listOf(
                continuous(
                    delayMs = 0,
                    durationMs = 100,
                    intensity = listOf(0.0 to 0.3, 1.0 to 0.3),
                    sharpness = listOf(0.0 to 0.1, 1.0 to 0.1),
                ),
                transient(delayMs = 50, intensity = 0.9, sharpness = 0.9),
            ),
        )

        val (duringRumble, rumbleSharpness) = spec.sampleAt(10, 20)
        assertEquals(0.3f, duringRumble, absoluteTolerance = 0.01f)
        assertEquals(0.1f, rumbleSharpness, absoluteTolerance = 0.01f)

        val (duringTap, tapSharpness) = spec.sampleAt(55, 20)
        assertEquals(0.9f, duringTap, absoluteTolerance = 0.01f)
        assertEquals(0.9f, tapSharpness, absoluteTolerance = 0.01f)
    }

    @Test
    fun sampleAt_treatsATransientAsASpikeOfTheGivenWidth() {
        val spec = HapticSpec.parse(listOf(transient(delayMs = 100, intensity = 1.0)))

        assertEquals(0f, spec.sampleAt(99, 20).first)
        assertEquals(1f, spec.sampleAt(100, 20).first)
        assertEquals(1f, spec.sampleAt(119, 20).first)
        assertEquals(0f, spec.sampleAt(120, 20).first)
    }

    // ── Waveform sampling ────────────────────────────────────────────────

    @Test
    fun sampleRuns_producesADescendingRampForAFadeOut() {
        val spec = HapticSpec.parse(
            listOf(continuous(delayMs = 0, durationMs = 200, intensity = listOf(0.0 to 1.0, 1.0 to 0.0))),
        )

        val runs = sampleRuns(spec, binarize = false)

        assertTrue(runs.isNotEmpty())
        assertTrue(runs.first().amplitude > 200, "starts near full: ${runs.first().amplitude}")
        assertTrue(runs.last().amplitude < runs.first().amplitude, "amplitude falls over time")
        val amplitudes = runs.map { it.amplitude }
        assertEquals(amplitudes.sortedDescending(), amplitudes, "ramp is monotonically decreasing")
    }

    @Test
    fun sampleRuns_totalDurationTracksThePattern() {
        val spec = HapticSpec.parse(
            listOf(continuous(delayMs = 0, durationMs = 300, intensity = listOf(0.0 to 1.0, 1.0 to 1.0))),
        )

        val total = sampleRuns(spec, binarize = false).sumOf { it.durationMs }

        assertTrue(total in 280L..320L, "expected roughly 300ms, got $total")
    }

    @Test
    fun sampleRuns_mergesConstantStretchesIntoOneRun() {
        val spec = HapticSpec.parse(
            listOf(continuous(delayMs = 0, durationMs = 200, intensity = listOf(0.0 to 0.6, 1.0 to 0.6))),
        )

        val runs = sampleRuns(spec, binarize = false)

        assertEquals(1, runs.size, "a flat rumble should collapse to a single run")
    }

    @Test
    fun sampleRuns_trimsTrailingSilence() {
        // Rumble for 100ms inside a pattern that runs to 500ms.
        val spec = HapticSpec.parse(
            listOf(
                continuous(delayMs = 0, durationMs = 100, intensity = listOf(0.0 to 1.0, 1.0 to 1.0)),
                continuous(delayMs = 400, durationMs = 100, intensity = listOf(0.0 to 0.0, 1.0 to 0.0)),
            ),
        )

        val runs = sampleRuns(spec, binarize = false)

        assertTrue(runs.last().amplitude > 0, "no trailing silent run")
        assertTrue(runs.sumOf { it.durationMs } < 200L, "silence at the end is dropped")
    }

    @Test
    fun sampleRuns_binarizedGivesAlternatingOnAndOff() {
        val spec = HapticSpec.parse(
            listOf(
                transient(delayMs = 0, intensity = 1.0),
                transient(delayMs = 200, intensity = 1.0),
            ),
        )

        val runs = sampleRuns(spec, binarize = true)

        assertTrue(runs.size >= 3, "two taps separated by a gap: $runs")
        assertTrue(runs.all { it.amplitude == 0 || it.amplitude == 255 }, "binarized")
        runs.zipWithNext { a, b -> assertTrue(a.amplitude != b.amplitude, "runs alternate") }
    }

    @Test
    fun sampleRuns_keepsATapInAPatternLongerThanFiveSeconds() {
        // 8 s samples in 40 ms buckets. A 25 ms tap at 30 ms misses both
        // bucket midpoints (20 and 60), so it used to vanish.
        val spec = HapticSpec.parse(
            listOf(
                transient(delayMs = 30, intensity = 1.0),
                continuous(delayMs = 7_900, durationMs = 100, intensity = listOf(0.0 to 0.5, 1.0 to 0.5)),
            ),
        )

        val runs = sampleRuns(spec, binarize = false)

        assertTrue(runs.first().amplitude == 0 && runs[1].amplitude == 255, "tap survives: ${runs.take(3)}")
    }

    @Test
    fun sampleRuns_playsAPatternLongerThanTenSecondsToTheEnd() {
        // These used to stop at 10 s, dropping the closing tap while the
        // call still reported `played`.
        val spec = HapticSpec.parse(
            listOf(
                transient(delayMs = 0, intensity = 1.0),
                transient(delayMs = 14_000, intensity = 1.0),
            ),
        )

        for (binarize in listOf(false, true)) {
            val runs = sampleRuns(spec, binarize)
            assertTrue(runs.last().amplitude > 0, "closing tap survives: ${runs.takeLast(2)}")
            assertTrue(runs.sumOf { it.durationMs } > 14_000L, "plays to the end")
        }
    }

    // ── Envelope timeline ────────────────────────────────────────────────

    @Test
    fun envelopeTimeline_holdsSilenceBetweenTwoRumbles() {
        // Every envelope point is a ramp from the one before, so without a
        // zero either side of the gap it buzzed straight through it.
        val spec = HapticSpec.parse(
            listOf(
                continuous(delayMs = 0, durationMs = 100, intensity = listOf(0.0 to 0.8, 1.0 to 0.8)),
                continuous(delayMs = 300, durationMs = 100, intensity = listOf(0.0 to 0.8, 1.0 to 0.8)),
            ),
        )

        val points = assertNotNull(envelopeTimeline(spec, minStep = 20, length = 400))

        val inGap = points.filter { it.first in 101L..299L }
        assertTrue(inGap.size >= 2, "the gap is bounded by points of its own: $points")
        assertTrue(inGap.all { it.second == 0f }, "and they are silent: $inGap")
    }

    @Test
    fun envelopeTimeline_risesToATapFromSilenceRightBeforeIt() {
        val spec = HapticSpec.parse(
            listOf(
                transient(delayMs = 0, intensity = 1.0),
                transient(delayMs = 500, intensity = 1.0),
            ),
        )

        val points = assertNotNull(envelopeTimeline(spec, minStep = 20, length = 500))
        val tap = points.indexOfFirst { it.first == 500L }

        assertTrue(tap > 0, "the second tap has a point: $points")
        assertEquals(480L, points[tap - 1].first, "preceded one step earlier")
        assertEquals(0f, points[tap - 1].second, "by silence, not a 480 ms swell")
    }

    @Test
    fun envelopeTimeline_keepsATapShortlyAfterARumble() {
        // Gaps of 21–39 ms are under two steps: too short to show silence
        // in, but the tap after one must keep its point and its strength.
        for (gap in 21..39) {
            val spec = HapticSpec.parse(
                listOf(
                    continuous(delayMs = 0, durationMs = 100, intensity = listOf(0.0 to 0.8, 1.0 to 0.8)),
                    transient(delayMs = 100 + gap, intensity = 1.0),
                ),
            )

            val points = assertNotNull(envelopeTimeline(spec, minStep = 20, length = 100L + gap))
            val tap = points.singleOrNull { it.first == 100L + gap }

            assertNotNull(tap, "gap $gap: the tap has a point: $points")
            assertEquals(1f, tap.second, "gap $gap: at full intensity")
        }
    }

    @Test
    fun envelopeTimeline_startsARumbleShortlyAfterAnotherOnItsOwnPoint() {
        val spec = HapticSpec.parse(
            listOf(
                continuous(delayMs = 0, durationMs = 100, intensity = listOf(0.0 to 0.8, 1.0 to 0.8)),
                continuous(delayMs = 130, durationMs = 100, intensity = listOf(0.0 to 0.6, 1.0 to 0.6)),
            ),
        )

        val points = assertNotNull(envelopeTimeline(spec, minStep = 20, length = 230))
        val start = points.singleOrNull { it.first == 130L }

        assertNotNull(start, "the second rumble's start has a point: $points")
        assertEquals(0.6f, start.second, "at its own strength, not swelling from silence")
    }

    @Test
    fun envelopeTimeline_keepsTheSpacingAcrossEveryGapWidth() {
        // The silence points must respect the spacing too: two of them in a
        // 41 ms gap would sit 1 ms apart.
        for (gap in 0..100) {
            val spec = HapticSpec.parse(
                listOf(
                    continuous(delayMs = 0, durationMs = 100, intensity = listOf(0.0 to 0.8, 1.0 to 0.8)),
                    transient(delayMs = 100 + gap, intensity = 1.0),
                ),
            )

            val points = assertNotNull(envelopeTimeline(spec, minStep = 20, length = 100L + gap))

            points.zipWithNext { a, b -> assertTrue(b.first - a.first >= 20, "gap $gap: $points") }
            // Even inside one step: the tap's start wins over the rumble's end.
            assertTrue(points.any { it.first == 100L + gap && it.second == 1f }, "gap $gap: tap kept: $points")
        }
    }

    @Test
    fun envelopeTimeline_keepsATapCrowdedByTheEdgeOfTheOneBefore() {
        // A tap's silent far edge sits one step after it, and used to crowd
        // out a second tap 20–39 ms later. Under 20 ms the two taps are
        // closer than the hardware can separate, and only one can stay.
        for (gap in 20..39) {
            val spec = HapticSpec.parse(
                listOf(
                    transient(delayMs = 0, intensity = 1.0),
                    transient(delayMs = gap, intensity = 1.0),
                ),
            )

            val points = assertNotNull(envelopeTimeline(spec, minStep = 20, length = gap.toLong()))

            assertTrue(points.any { it.first == gap.toLong() && it.second == 1f }, "gap $gap: $points")
            points.zipWithNext { a, b -> assertTrue(b.first - a.first >= 20, "gap $gap: $points") }
        }
    }

    @Test
    fun envelopeTimeline_addsNoSilenceAfterAnEdgeThatIsAlreadySilent() {
        // The first tap's far edge at 20 ms is already silent; a point at
        // 40 ms would say nothing and spend a point from the budget.
        val spec = HapticSpec.parse(
            listOf(
                transient(delayMs = 0, intensity = 1.0),
                transient(delayMs = 100, intensity = 1.0),
            ),
        )

        val points = assertNotNull(envelopeTimeline(spec, minStep = 20, length = 100))

        assertEquals(listOf(0L, 20L, 80L, 100L), points.map { it.first })
    }

    @Test
    fun envelopeTimeline_holdsARumbleLevelUpToATapAtItsEnd() {
        for (gap in 0..19) {
            val spec = HapticSpec.parse(
                listOf(
                    continuous(delayMs = 0, durationMs = 1_000, intensity = listOf(0.0 to 0.3, 1.0 to 0.3)),
                    transient(delayMs = 1_000 + gap, intensity = 1.0),
                ),
            )

            val points = assertNotNull(envelopeTimeline(spec, minStep = 20, length = 1_000L + gap))
            val tap = points.indexOfFirst { it.first == 1_000L + gap }

            assertEquals(980L + gap, points[tap - 1].first, "gap $gap: $points")
            assertEquals(0.3f, points[tap - 1].second, "gap $gap: holds its level, no 1 s swell")
        }
    }

    @Test
    fun envelopeTimeline_holdsARumbleLevelUpToATapInItsMiddle() {
        val spec = HapticSpec.parse(
            listOf(
                continuous(delayMs = 0, durationMs = 1_000, intensity = listOf(0.0 to 0.3, 1.0 to 0.3)),
                transient(delayMs = 500, intensity = 1.0),
            ),
        )

        val points = assertNotNull(envelopeTimeline(spec, minStep = 20, length = 1_000))

        assertEquals(
            listOf(0L to 0.3f, 480L to 0.3f, 500L to 1f, 520L to 0.3f, 1_000L to 0.3f),
            points.map { it.first to it.second },
        )
    }

    @Test
    fun envelopeTimeline_keepsTheMinimumSpacing() {
        val spec = HapticSpec.parse(
            listOf(
                transient(delayMs = 0, intensity = 1.0),
                transient(delayMs = 30, intensity = 1.0),
                transient(delayMs = 45, intensity = 1.0),
            ),
        )

        val points = assertNotNull(envelopeTimeline(spec, minStep = 20, length = 45))

        points.zipWithNext { a, b -> assertTrue(b.first - a.first >= 20, "spacing: $points") }
    }

    /** The timeline as (time, intensity), on hardware that steps every 20 ms. */
    private fun levels(vararg events: Any): List<Pair<Long, Float>> {
        val spec = HapticSpec.parse(events.toList())
        val length = spec.durationMs.coerceAtLeast(20)
        val points = assertNotNull(envelopeTimeline(spec, minStep = 20, length = length))
        points.zipWithNext { a, b -> assertTrue(b.first - a.first >= 20, "spacing: $points") }
        return points.map { it.first to it.second }
    }

    private fun flat(delayMs: Int, durationMs: Int, intensity: Double) =
        continuous(delayMs, durationMs, intensity = listOf(0.0 to intensity, 1.0 to intensity))

    @Test
    fun envelopeTimeline_stepsWhereACurveDoes() {
        // Two levels at one instant. Only the first was kept, so the step
        // became a fade over the 500 ms to the next point.
        val step = listOf(0.0 to 0.8, 0.5 to 0.8, 0.5 to 0.2, 1.0 to 0.2)
        val expected = listOf(0L to 0.8f, 480L to 0.8f, 500L to 0.2f, 1_000L to 0.2f)

        assertEquals(expected, levels(continuous(0, 1_000, intensity = step)))
        // At 500.5 ms, which is not a whole millisecond.
        assertEquals(expected.dropLast(1), levels(continuous(0, 1_001, intensity = step)).dropLast(1))
        assertEquals(
            listOf(0L to 0.2f, 480L to 0.2f, 500L to 0.8f, 1_000L to 0.8f),
            levels(continuous(0, 1_000, intensity = step.map { (t, v) -> t to 1 - v })),
            "and the same way up",
        )
    }

    @Test
    fun envelopeTimeline_stepsWhereOnlyTheSharpnessDoes() {
        val spec = HapticSpec.parse(
            listOf(
                continuous(
                    delayMs = 0,
                    durationMs = 1_000,
                    intensity = listOf(0.0 to 0.8, 1.0 to 0.8),
                    sharpness = listOf(0.0 to 0.1, 0.5 to 0.1, 0.5 to 0.9, 1.0 to 0.9),
                ),
            ),
        )

        val points = assertNotNull(envelopeTimeline(spec, minStep = 20, length = 1_000))

        assertEquals(
            listOf(0L to 0.1f, 480L to 0.1f, 500L to 0.9f, 1_000L to 0.9f),
            points.map { it.first to it.third },
        )
    }

    @Test
    fun envelopeTimeline_startsAQuietRumbleQuietlyAfterALoudOne() {
        // The loud one's last level won the instant they share, so the quiet
        // one started loud and faded over its whole length.
        assertEquals(
            listOf(0L to 0.8f, 480L to 0.8f, 500L to 0.3f, 1_000L to 0.3f),
            levels(flat(0, 500, 0.8), flat(500, 500, 0.3)),
        )
        assertEquals(
            // Its start takes two points, though the loud one covers it.
            listOf(0L to 0.8f, 180L to 0.8f, 200L to 0.8f, 480L to 0.8f, 500L to 0.3f, 1_000L to 0.3f),
            levels(flat(0, 500, 0.8), flat(200, 800, 0.3)),
            "nor does it matter that the quiet one was already playing",
        )
    }

    private fun fadeIn(delayMs: Int, durationMs: Int) =
        continuous(delayMs, durationMs, intensity = listOf(0.0 to 0.0, 1.0 to 1.0))

    @Test
    fun envelopeTimeline_finishesAFadeInBeforeAQuieterRumble() {
        // The level was held one step early, at whatever the fade had reached
        // by then: 0.5 of the way for 40 ms, and nothing at all for 20.
        for (duration in listOf(20, 40, 100, 200)) {
            val end = duration.toLong()
            assertEquals(
                listOf(0L to 0f, end to 1f, end + 20 to 0.3f, end + 1_000 to 0.3f),
                levels(fadeIn(0, duration), flat(duration, 1_000, 0.3)),
                "$duration ms",
            )
            assertEquals(
                listOf(0L to 0f, 300L to 0f, 300 + end to 1f, 320 + end to 0.3f, 1_300 + end to 0.3f),
                levels(fadeIn(300, duration), flat(300 + duration, 1_000, 0.3)),
                "$duration ms, after a pause",
            )
        }
        assertEquals(
            listOf(0L to 0f, 30L to 0.3f, 50L to 0.5f, 100L to 1f, 120L to 0.3f, 1_050L to 0.3f),
            levels(fadeIn(0, 100), flat(50, 1_000, 0.3)),
            "nor does it matter that the quiet one was already playing",
        )
        for (duration in 1..400) {
            val points = levels(fadeIn(0, duration), flat(duration, 1_000, 0.3))
            val peak = points.maxBy { it.second }
            assertTrue(peak.second >= 0.95f, "$duration ms: $points")
            assertTrue(peak.first - duration in -20..19, "$duration ms: $points")
            assertEquals(peak.first + 20 to 0.3f, points[points.indexOf(peak) + 1], "$duration ms")
        }
    }

    @Test
    fun envelopeTimeline_finishesAFadeInBeforeAQuieterTap() {
        for (duration in listOf(20, 40, 100, 200)) {
            val end = duration.toLong()
            val tap = transient(delayMs = duration, intensity = 0.3)
            assertEquals(
                listOf(0L to 0f, end to 1f),
                levels(fadeIn(0, duration), tap),
                "$duration ms, closing on the silence the envelope ends with",
            )
            assertEquals(
                listOf(0L to 0f, end to 1f, end + 20 to 0.2f, end + 1_000 to 0.2f),
                levels(fadeIn(0, duration), tap, flat(duration, 1_000, 0.2)),
                "$duration ms, with a rumble under the tap",
            )
        }
    }

    @Test
    fun envelopeTimeline_finishesARiseBeforeADropInTheSameCurve() {
        val riseAndDrop = listOf(0.0 to 0.0, 0.5 to 1.0, 0.5 to 0.3, 1.0 to 0.3)
        for (rise in listOf(40, 100, 200)) {
            val top = rise.toLong()
            assertEquals(
                listOf(0L to 0f, top to 1f, top + 20 to 0.3f, 2 * top to 0.3f),
                levels(continuous(0, 2 * rise, intensity = riseAndDrop)),
                "$rise ms",
            )
        }
        assertEquals(
            listOf(0L to 0f, 20L to 1f, 40L to 0.3f),
            levels(continuous(0, 40, intensity = riseAndDrop)),
            "20 ms, where the drop lands on the end of the curve",
        )
    }

    @Test
    fun envelopeTimeline_keepsWhatLeadsUpToAClimbThatIsCutOff() {
        // The point one step before the drop goes only where the ramp to the
        // top passes through it. Here it is all that shows the dip at 192 ms.
        assertEquals(
            listOf(0L to 1f, 36L to 0.4f, 180L to 0.125f, 200L to 0.5f),
            levels(
                continuous(0, 200, intensity = listOf(0.0 to 1.0, 0.18 to 0.4, 0.96 to 0.1, 1.0 to 0.5)),
                transient(delayMs = 200, intensity = 0.3),
            ).map { (at, level) -> at to Math.round(level * 40) / 40f },
        )
        // And here the rumble starts one step before it, out of silence.
        assertEquals(
            listOf(0L to 0f, 280L to 0f, 300L to 0.6f, 320L to 0.8f, 340L to 0.3f, 420L to 0.3f),
            levels(
                continuous(300, 20, intensity = listOf(0.0 to 0.6, 1.0 to 0.8)),
                flat(320, 100, 0.3),
            ),
        )
    }

    @Test
    fun envelopeTimeline_keepsThePeakOfAShortSpike() {
        // HapticParam.spike peaks 15% of the way in, which is under one step
        // from the start of any rumble shorter than 134 ms. The peak was
        // dropped, leaving silence at both ends and nothing between.
        val spike = listOf(0.0 to 0.0, 0.15 to 1.0, 1.0 to 0.0)

        assertEquals(
            listOf(0L to 0f, 20L to 1f, 100L to 0f),
            levels(continuous(0, 100, intensity = spike)),
        )
        for (duration in 1..200) {
            for (start in listOf(0, 300)) {
                val points = levels(continuous(start, duration, intensity = spike))
                val peak = points.maxBy { it.second }
                assertTrue(peak.second > 0.95f, "$duration ms: $points")
                assertTrue(peak.first - start <= 30, "$duration ms: $points")
            }
        }
    }

    @Test
    fun envelopeTimeline_keepsAShortSpikeBeforeALaterTapAsLoud() {
        // The tap was taken to stand in for the spike, however far off it was,
        // and the spike played nothing.
        val spike = listOf(0.0 to 0.0, 0.15 to 1.0, 1.0 to 0.0)

        assertEquals(
            listOf(0L to 0f, 20L to 1f, 40L to 0f, 480L to 0f, 500L to 1f),
            levels(continuous(0, 15, intensity = spike), transient(delayMs = 500, intensity = 1.0)),
        )
    }

    @Test
    fun envelopeTimeline_keepsAClimbAtTheVeryEndBeforeALaterTapAsLoud() {
        // The last 15 ms of 100, so its top is under a step from where it starts.
        val climb = listOf(0.0 to 0.3, 0.85 to 0.3, 1.0 to 0.8)

        assertEquals(
            listOf(0L to 0.3f, 85L to 0.3f, 105L to 0.8f, 125L to 0f, 480L to 0f, 500L to 0.8f),
            levels(continuous(0, 100, intensity = climb), transient(delayMs = 500, intensity = 0.8)),
        )
        // With 40 ms to the next rumble there is no time for both the top and
        // the pause after it. The pause stays, or the two would run together.
        assertEquals(
            listOf(0L to 0.3f, 85L to 0.3f, 105L to 0f, 140L to 0.8f, 340L to 0.8f),
            levels(continuous(0, 100, intensity = climb), flat(140, 200, 0.8)),
        )
    }

    @Test
    fun envelopeTimeline_keepsATapRightAfterARumbleStarts() {
        assertEquals(
            listOf(0L to 0.3f, 20L to 1f, 40L to 0.3f, 1_000L to 0.3f),
            levels(flat(0, 1_000, 0.3), transient(delayMs = 10, intensity = 1.0)),
        )
        for (after in 1..19) {
            for (start in listOf(0, 300)) {
                val points = levels(flat(start, 1_000, 0.3), transient(start + after, intensity = 1.0))
                val tap = points.singleOrNull { it.second == 1f }
                assertNotNull(tap, "$after ms after: $points")
                assertTrue(tap.first - (start + after) in 0..19, "$after ms after: $points")
                assertEquals(tap.first + 20 to 0.3f, points[points.indexOf(tap) + 1], "back to the rumble")
            }
        }
    }

    @Test
    fun envelopeTimeline_keepsATapRightAfterAPeakPlayedLate() {
        // Playing the spike's peak late must not cost the tap behind it.
        val spike = continuous(0, 34, intensity = listOf(0.0 to 0.0, 0.15 to 1.0, 1.0 to 0.0))

        assertEquals(
            listOf(0L to 0f, 20L to 1f, 40L to 0.8f, 60L to 0f),
            levels(spike, transient(delayMs = 36, intensity = 0.8), flat(500, 100, 0.5)).take(4),
        )
        assertEquals(
            listOf(0L to 0f, 20L to 1f, 40L to 0.8f),
            levels(spike, transient(delayMs = 36, intensity = 0.8)),
            "nor when the tap is the last thing in the pattern",
        )
    }

    @Test
    fun envelopeTimeline_spendsNoPointsOnTheSilenceAfterALatePoint() {
        // The hardware may take as few as 16.
        assertEquals(
            listOf(0L to 0f, 20L to 1f, 40L to 0f, 480L to 0f, 500L to 1f),
            levels(
                continuous(0, 25, intensity = listOf(0.0 to 0.0, 0.5 to 1.0, 1.0 to 0.0)),
                transient(delayMs = 500, intensity = 1.0),
            ),
        )
    }

    @Test
    fun envelopeTimeline_changesNothingWherePointsHaveRoom() {
        // A curve, a pause, a tap on its own and one in the middle of a
        // rumble: every point as it was before close points were handled.
        assertEquals(
            listOf(
                0L to 0f, 100L to 1f, 200L to 0.5f, 220L to 0f,
                280L to 0f, 300L to 0.9f, 320L to 0f,
                380L to 0f, 400L to 0.4f, 480L to 0.4f, 500L to 1f, 520L to 0.4f, 600L to 0.4f,
            ),
            levels(
                continuous(0, 200, intensity = listOf(0.0 to 0.0, 0.5 to 1.0, 1.0 to 0.5)),
                transient(delayMs = 300, intensity = 0.9),
                flat(400, 200, 0.4),
                transient(delayMs = 500, intensity = 1.0),
            ),
        )
    }

    // ── On/off timings ───────────────────────────────────────────────────

    @Test
    fun onOffTimings_startsWithAnOffDuration() {
        // Android reads index 0 as silence, so a pattern that starts buzzing
        // needs a zero-length gap in front of it.
        val spec = HapticSpec.parse(listOf(transient(delayMs = 0, intensity = 1.0)))

        val timings = assertNotNull(onOffTimings(spec))

        assertEquals(0L, timings[0], "leading off slot")
        assertTrue(timings.size >= 2)
        assertTrue(timings[1] > 0, "then an audible on slot")
    }

    @Test
    fun onOffTimings_keepsTheLeadingDelayOfADelayedTap() {
        val spec = HapticSpec.parse(listOf(transient(delayMs = 200, intensity = 1.0)))

        val timings = assertNotNull(onOffTimings(spec))

        assertTrue(timings[0] in 180L..220L, "leading silence preserved, got ${timings[0]}")
    }

    @Test
    fun onOffTimings_returnsNullForASilentPattern() {
        val spec = HapticSpec.parse(
            listOf(continuous(delayMs = 0, durationMs = 100, intensity = listOf(0.0 to 0.0, 1.0 to 0.0))),
        )

        assertNull(onOffTimings(spec))
    }

    @Test
    fun onOffTimings_returnsNullForAnEmptyPattern() {
        assertNull(onOffTimings(HapticSpec.parse(emptyList<Any>())))
    }

    // ── Composition fit ──────────────────────────────────────────────────

    @Test
    fun fitsComposition_acceptsTapsUpToTheLongestPause() {
        val limit = CompositionRenderer.MAX_PRIMITIVE_DELAY_MS.toInt()
        val spec = HapticSpec.parse(
            listOf(
                transient(delayMs = limit, intensity = 1.0),
                transient(delayMs = limit * 2, intensity = 1.0),
            ),
        )

        assertTrue(CompositionRenderer.fitsComposition(spec))
    }

    @Test
    fun fitsComposition_declinesAPauseLongerThanAHalAccepts() {
        // A repeat with a 1.5 s gap: the second tap would need a delay the
        // HAL may reject, so the pattern goes to a tier that keeps it.
        val spec = HapticSpec.parse(
            listOf(
                transient(delayMs = 0, intensity = 1.0),
                transient(delayMs = 1525, intensity = 1.0),
            ),
        )

        assertFalse(CompositionRenderer.fitsComposition(spec))
    }

    @Test
    fun fitsComposition_declinesALongPauseBeforeTheFirstTap() {
        val spec = HapticSpec.parse(listOf(transient(delayMs = 1500, intensity = 1.0)))

        assertFalse(CompositionRenderer.fitsComposition(spec))
    }

    @Test
    fun fitsComposition_declinesMoreTapsThanOneCompositionHolds() {
        val spec = HapticSpec.parse((0 until 33).map { transient(delayMs = it * 30, intensity = 1.0) })

        assertFalse(CompositionRenderer.fitsComposition(spec))
    }

    // ── Composition timing ───────────────────────────────────────────────

    /** When each tap really starts, given the delays put between them. */
    private fun startsPlayed(startsMs: List<Long>, lengthMs: Long): List<Long> {
        val delays = CompositionRenderer.compositionDelays(startsMs, startsMs.map { lengthMs })
        var end = 0L
        return delays.map { delay -> (end + delay).also { end = it + lengthMs } }
    }

    @Test
    fun compositionDelays_putsSeparateTapsWhereTheyWereAskedFor() {
        val starts = listOf(0L, 80L, 160L, 500L)

        assertEquals(starts, startsPlayed(starts, lengthMs = 12))
    }

    @Test
    fun compositionDelays_doesNotHandAnOverlapOnToLaterTaps() {
        // The second of each pair waits for the first. That wait used to be
        // passed on, so the fourth pair started 300 ms late.
        assertEquals(
            listOf(0L, 100L, 400L, 500L, 800L, 900L, 1200L, 1300L),
            startsPlayed(listOf(0L, 0L, 400L, 400L, 800L, 800L, 1200L, 1200L), lengthMs = 100),
        )
    }

    @Test
    fun compositionDelays_catchesUpAfterTapsCloserThanTheyAreLong() {
        // No room to catch up in the run of quick taps; there is after it.
        assertEquals(
            listOf(0L, 100L, 200L, 300L, 600L),
            startsPlayed(listOf(0L, 25L, 50L, 75L, 600L), lengthMs = 100),
        )
    }

    // ── Envelope fit ─────────────────────────────────────────────────────

    private fun tapsThenARumble(taps: Int) = HapticSpec.parse(
        (0 until taps).map { transient(delayMs = it * 60, intensity = 1.0) } +
            continuous(delayMs = taps * 60, durationMs = 100, intensity = listOf(0.0 to 0.6, 1.0 to 0.6)),
    )

    /** A rumble that moves at each of its [points], the last one at [end]. */
    private fun curve(points: Int, end: Double) = HapticSpec.parse(
        listOf(
            continuous(
                delayMs = 0,
                durationMs = 1_500,
                intensity = List(points) { i ->
                    i / (points - 1.0) to if (i == points - 1) end else if (i % 2 == 0) 0.4 else 0.9
                },
            ),
        ),
    )

    private fun fitsEnvelope(spec: HapticSpec, maxPoints: Int): Boolean {
        val points = assertNotNull(envelopeTimeline(spec, minStep = 20, length = spec.durationMs))
        return EnvelopeRenderer.fitsEnvelope(points, maxStep = 1_000, maxPoints = maxPoints)
    }

    @Test
    fun fitsEnvelope_declinesMorePointsThanTheDeviceTakes() {
        // 16 is the least Android guarantees.
        assertTrue(fitsEnvelope(tapsThenARumble(4), maxPoints = 16))
        assertFalse(fitsEnvelope(tapsThenARumble(5), maxPoints = 16))

        // Thinned out to fit, nine taps lost three of them while the call
        // still reported `played`.
        val nine = tapsThenARumble(9)
        assertFalse(fitsEnvelope(nine, maxPoints = 16))
        assertTrue(fitsEnvelope(nine, maxPoints = 32))

        val taps = sampleRuns(nine, binarize = false).count { it.amplitude == 255 }
        assertEquals(9, taps, "the waveform tier it drops to plays every one")
    }

    @Test
    fun fitsEnvelope_countsTheStartAsAPoint() {
        // Android counts where an envelope starts too. Given 16 more on
        // hardware that takes 16, it split the effect and dropped the last
        // 100 ms of a curve like this one.
        assertTrue(fitsEnvelope(curve(points = 15, end = 0.0), maxPoints = 16))
        assertFalse(fitsEnvelope(curve(points = 16, end = 0.0), maxPoints = 16))

        // A loud end takes one more, to finish on zero.
        assertTrue(fitsEnvelope(curve(points = 14, end = 0.8), maxPoints = 16))
        assertFalse(fitsEnvelope(curve(points = 15, end = 0.8), maxPoints = 16))
    }

    @Test
    fun fitsEnvelope_countsALongRampAsSeveralPoints() {
        // The start, one at 0 ms, four for 3.5 s at 1 s a point, one to close.
        val points = listOf(Triple(0L, 1f, 0.5f), Triple(3_500L, 1f, 0.5f))

        assertFalse(EnvelopeRenderer.fitsEnvelope(points, maxStep = 1_000, maxPoints = 6))
        assertTrue(EnvelopeRenderer.fitsEnvelope(points, maxStep = 1_000, maxPoints = 7))
    }
}
