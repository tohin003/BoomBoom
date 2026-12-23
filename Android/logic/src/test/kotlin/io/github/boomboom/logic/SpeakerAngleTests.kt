package io.github.boomboom.logic

import kotlin.test.Test
import kotlin.test.assertEquals

class SpeakerAngleTests {
    @Test
    fun theAngleFollowsTheLongSideOfTheScreen() {
        assertEquals(11.0f, speakerDegrees(15f), 0.05f)
        assertEquals(18.4f, speakerDegrees(25f), 0.05f)
        assertEquals(8f, speakerDegrees(6f))
        assertEquals(30f, speakerDegrees(49f))
    }

    @Test
    fun anUnknownOrImpossibleSizeCountsAsAnOrdinaryPhone() {
        for (size in listOf(null, 0f, -15f, 4.9f, 50.1f, Float.NaN, Float.POSITIVE_INFINITY)) {
            assertEquals(11f, speakerDegrees(size), "$size")
        }
    }
}
