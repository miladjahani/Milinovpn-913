package com.miliconfig.vpn

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class NetworkRecoveryPolicyTest {
    @Test
    fun `recovery attempts are bounded`() {
        assertEquals(3, NetworkRecoveryPolicy.MAX_ATTEMPTS)
    }

    @Test
    fun `retry delays increase and remain capped`() {
        val delays = (0 until NetworkRecoveryPolicy.MAX_ATTEMPTS - 1)
            .map(NetworkRecoveryPolicy::delayForAttempt)
        assertEquals(listOf(1_000L, 2_500L), delays)
        assertTrue(NetworkRecoveryPolicy.delayForAttempt(50) <= 2_500L)
    }

    @Test(expected = IllegalArgumentException::class)
    fun `negative attempt is rejected`() {
        NetworkRecoveryPolicy.delayForAttempt(-1)
    }
}
