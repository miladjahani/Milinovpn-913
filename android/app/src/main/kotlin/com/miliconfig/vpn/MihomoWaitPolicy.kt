package com.miliconfig.vpn

/** Small deterministic policy used by the provider-readiness polling loop. */
internal object MihomoWaitPolicy {
    fun shouldContinue(nowMs: Long, deadlineMs: Long, cancelled: Boolean): Boolean =
        !cancelled && nowMs < deadlineMs
}
