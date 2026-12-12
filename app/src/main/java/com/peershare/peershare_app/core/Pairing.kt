package com.peershare.peershare_app.core

import kotlin.math.ceil

class PairingService(
    private val lifetimeMs: Long = 60_000L,
) {
    private var _code: OtpCode = OtpCode.generate(lifetimeMs)
    private var failures: Int = 0
    private var lockUntil: Long = 0L
    private var lockSeconds: Int = 30
    private var lastAttemptAt: Long = 0L
    private var minAttemptGapMs: Long = 0L

    val code: OtpCode
        @Synchronized get() = _code

    val isLocked: Boolean
        @Synchronized get() = System.currentTimeMillis() < lockUntil

    val lockSecondsRemaining: Int
        @Synchronized get() {
            val remaining = lockUntil - System.currentTimeMillis()
            return if (remaining <= 0L) 0 else ceil(remaining / 1000.0).toInt()
        }

    @Synchronized
    fun refresh(): OtpCode {
        _code = OtpCode.generate(lifetimeMs)
        return _code
    }

    @Synchronized
    fun verify(candidate: String): String? {
        val now = System.currentTimeMillis()
        if (now < lockUntil) return "locked"
        if (now - lastAttemptAt < minAttemptGapMs) return "throttled"
        lastAttemptAt = now
        if (_code.isExpired) {
            registerFailure()
            return "expired"
        }
        if (!_code.matches(candidate)) {
            registerFailure()
            return "invalid_otp"
        }
        failures = 0
        lockUntil = 0L
        lockSeconds = 30
        minAttemptGapMs = 0L
        _code = OtpCode.generate(lifetimeMs)
        return null
    }

    private fun registerFailure() {
        failures++
        if (failures >= 3) {
            lockUntil = System.currentTimeMillis() + lockSeconds * 1000L
            lockSeconds = (lockSeconds * 2).coerceIn(30, 900)
            minAttemptGapMs = 1500L
            _code = OtpCode.generate(lifetimeMs)
            failures = 0
        }
    }
}
