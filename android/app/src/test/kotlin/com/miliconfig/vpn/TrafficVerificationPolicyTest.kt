package com.miliconfig.vpn

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class TrafficVerificationPolicyTest {
    @Test
    fun `download accepts no content and ok while upload requires ok`() {
        assertTrue(TrafficVerificationPolicy.downloadSucceeded(204))
        assertTrue(TrafficVerificationPolicy.downloadSucceeded(200))
        assertFalse(TrafficVerificationPolicy.downloadSucceeded(302))
        assertTrue(TrafficVerificationPolicy.uploadSucceeded(200))
        assertFalse(TrafficVerificationPolicy.uploadSucceeded(204))
        assertFalse(TrafficVerificationPolicy.uploadSucceeded(500))
    }

    @Test
    fun `connected verification requires both directions`() {
        assertTrue(TrafficVerificationPolicy.allSucceeded(204, 200))
        assertFalse(TrafficVerificationPolicy.allSucceeded(204, 503))
        assertFalse(TrafficVerificationPolicy.allSucceeded(502, 200))
    }
}
