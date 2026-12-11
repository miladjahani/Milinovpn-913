package com.miliconfig.vpn

/** Bounded retry policy for rebinding the native Mihomo TUN after an underlay change. */
internal object NetworkRecoveryPolicy {
    const val MAX_ATTEMPTS = 3
    private val delaysMs = longArrayOf(1_000L, 2_500L)

    fun delayForAttempt(attempt: Int): Long {
        require(attempt >= 0) { "attempt must not be negative" }
        return delaysMs.getOrElse(attempt) { delaysMs.last() }
    }
}
