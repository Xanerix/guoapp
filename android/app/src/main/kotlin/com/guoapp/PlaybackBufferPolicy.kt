package com.guoapp

internal class PlaybackBufferPolicy {
    private var previousInterruptionMs = -1L
    private var repeated = false
    private var sampleAtMs = 0L
    private var sampleBufferMs = 0L

    fun canStart(
        defaultReady: Boolean,
        positionUs: Long,
        transferMs: Long,
        bufferedMs: Long,
    ): Boolean {
        if (positionUs > 0) {
            return defaultReady ||
                (bufferedMs >= 160 && transferMs >= 70 && bufferedMs * 2 >= transferMs * 3)
        }
        if (!defaultReady || bufferedMs >= 400 || transferMs !in 140L..599L) return defaultReady
        return bufferedMs * 100 >= transferMs * 135
    }

    fun canResume(nowMs: Long, interruptionMs: Long, bufferedMs: Long): Boolean {
        val newInterruption = interruptionMs != previousInterruptionMs
        if (newInterruption) {
            repeated = previousInterruptionMs >= 0 && interruptionMs - previousInterruptionMs in 1L..8_000L
            previousInterruptionMs = interruptionMs
        }
        val elapsed = nowMs - sampleAtMs
        if (newInterruption || bufferedMs < 150 || bufferedMs < sampleBufferMs || elapsed !in 0L..800L) {
            sampleAtMs = nowMs
            sampleBufferMs = bufferedMs
            return false
        }
        val growth = bufferedMs - sampleBufferMs
        val fastTarget = if (repeated) 850 else 650
        if (bufferedMs >= fastTarget && elapsed >= 120 && growth * 2 >= elapsed * 3) return true
        return !repeated && bufferedMs >= 1100 && elapsed >= 500 && growth * 10 >= elapsed * 11
    }
}
