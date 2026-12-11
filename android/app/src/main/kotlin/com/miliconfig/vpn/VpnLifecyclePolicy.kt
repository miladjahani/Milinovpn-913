package com.miliconfig.vpn

/** Pure lifecycle decisions shared by the Xray and Mihomo Android VPN services. */
internal object VpnLifecyclePolicy {
    /** A new native tunnel may only be created from a clean, non-cancelled state. */
    fun shouldStart(state: String, stopRequested: Boolean): Boolean =
        !stopRequested && state == "DISCONNECTED"

    /** Any non-disconnected state represents an existing or transitioning service session. */
    fun hasSessionToPreserve(state: String): Boolean = state != "DISCONNECTED"

    /** Only the newest queued command may start or stop the foreground service. */
    fun isCurrentCommand(expectedGeneration: Long, currentGeneration: Long): Boolean =
        expectedGeneration == currentGeneration
}
