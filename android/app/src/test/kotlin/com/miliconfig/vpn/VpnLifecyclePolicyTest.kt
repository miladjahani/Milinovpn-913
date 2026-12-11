package com.miliconfig.vpn

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class VpnLifecyclePolicyTest {
    @Test
    fun startIsAllowedOnlyFromDisconnectedAndNotCancelled() {
        assertTrue(VpnLifecyclePolicy.shouldStart("DISCONNECTED", false))
        assertFalse(VpnLifecyclePolicy.shouldStart("DISCONNECTED", true))
        assertFalse(VpnLifecyclePolicy.shouldStart("CONNECTING", false))
        assertFalse(VpnLifecyclePolicy.shouldStart("CONNECTED", false))
        assertFalse(VpnLifecyclePolicy.shouldStart("DISCONNECTING", false))
    }

    @Test
    fun staleQueuedCommandsCannotOverrideANewerUserCommand() {
        assertTrue(VpnLifecyclePolicy.isCurrentCommand(4L, 4L))
        assertFalse(VpnLifecyclePolicy.isCurrentCommand(3L, 4L))
    }

    @Test
    fun transitionalStatesAreTreatedAsAnExistingSession() {
        assertFalse(VpnLifecyclePolicy.hasSessionToPreserve("DISCONNECTED"))
        assertTrue(VpnLifecyclePolicy.hasSessionToPreserve("CONNECTING"))
        assertTrue(VpnLifecyclePolicy.hasSessionToPreserve("CONNECTED"))
        assertTrue(VpnLifecyclePolicy.hasSessionToPreserve("DISCONNECTING"))
    }
}
