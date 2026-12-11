package com.egov.digit_installer

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

/*
 * QA 2026-12-11: the bar stopped at 90% = 0.5 + 0.5 * 0.8, Android's session
 * progress once it has every byte and waits for the user. The write share is
 * already reported by the copy phase, so it must not move the bar again.
 */
internal class InstallPhaseProgressTest {
    @Test
    fun writeShare_isNotReported() {
        assertNull(installPhaseProgress(0f, 0.5f))
        assertNull(installPhaseProgress(0.4f, 0.5f))
        assertNull(installPhaseProgress(SESSION_WRITE_SHARE, 0.5f))
    }

    @Test
    fun installShare_fillsTheBarAfterTheCopyPhase() {
        assertEquals(0.75f, installPhaseProgress(0.9f, 0.5f)!!, 0.0001f)
        assertEquals(1f, installPhaseProgress(1f, 0.5f)!!, 0.0001f)
    }

    @Test
    fun progressAboveOne_isCapped() {
        assertEquals(1f, installPhaseProgress(1.2f, 0.5f)!!, 0.0001f)
    }
}
