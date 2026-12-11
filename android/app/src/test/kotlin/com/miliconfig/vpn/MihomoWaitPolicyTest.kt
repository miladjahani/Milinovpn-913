package com.miliconfig.vpn

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MihomoWaitPolicyTest {
    @Test
    fun `wait continues before deadline when not cancelled`() {
        assertTrue(MihomoWaitPolicy.shouldContinue(1_000L, 2_000L, cancelled = false))
    }

    @Test
    fun `wait stops at deadline`() {
        assertFalse(MihomoWaitPolicy.shouldContinue(2_000L, 2_000L, cancelled = false))
    }

    @Test
    fun `wait stops immediately when user cancels`() {
        assertFalse(MihomoWaitPolicy.shouldContinue(1_000L, 9_000L, cancelled = true))
    }
}
