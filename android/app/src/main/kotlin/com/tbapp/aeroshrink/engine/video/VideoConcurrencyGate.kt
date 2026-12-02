package com.tbapp.aeroshrink.engine.video

import com.tbapp.aeroshrink.bridge.CompressionErrorCode
import com.tbapp.aeroshrink.bridge.CompressionResult
import com.tbapp.aeroshrink.bridge.CompressionStatus
import com.tbapp.aeroshrink.bridge.DeviceThermalLevel
import com.tbapp.aeroshrink.engine.common.ThermalMonitor
import java.util.concurrent.atomic.AtomicReference

/**
 * Hard non-blocking concurrency lock enforcing `maxConcurrentVideos = 1` across the process
 * and guarding hardware video encoding against severe thermal states (`SERIOUS` / `CRITICAL`).
 */
class VideoConcurrencyGate(
    private val thermalMonitor: ThermalMonitor,
) {
    private val activeTaskHolder = AtomicReference<String?>(null)

    /**
     * Attempts to atomically acquire the single hardware video encoder slot for [taskId].
     * Returns `false` immediately (`< 1 ms`) if another video encode is currently active.
     */
    fun tryAcquire(taskId: String): Boolean {
        if (taskId.isBlank()) {
            return false
        }
        return activeTaskHolder.compareAndSet(null, taskId)
    }

    /**
     * Releases the gate if and only if [taskId] is the current holder.
     */
    fun release(taskId: String): Boolean {
        if (taskId.isBlank()) {
            return false
        }
        return activeTaskHolder.compareAndSet(taskId, null)
    }

    fun activeTaskId(): String? = activeTaskHolder.get()

    fun isThermalSevereOrCritical(): Boolean {
        return when (thermalMonitor.currentThermalLevel()) {
            DeviceThermalLevel.SERIOUS, DeviceThermalLevel.CRITICAL -> true
            DeviceThermalLevel.NOMINAL, DeviceThermalLevel.FAIR -> false
        }
    }

    /**
     * Acquires the non-blocking hardware video gate, checks device thermal safety,
     * executes [block], and guarantees gate release inside `finally`.
     */
    inline fun executeOrReject(
        taskId: String,
        originalSizeBytes: Long,
        crossinline elapsedMsProvider: () -> Long,
        block: () -> CompressionResult,
    ): CompressionResult {
        if (!tryAcquire(taskId)) {
            return CompressionResult(
                taskId = taskId,
                status = CompressionStatus.FAILED,
                originalSizeBytes = originalSizeBytes,
                compressedSizeBytes = 0L,
                durationMs = elapsedMsProvider().coerceAtLeast(0L),
                errorCode = CompressionErrorCode.HARDWARE_ENCODER_BUSY,
                outputTempPath = null,
                outputMimeType = null,
                errorMessage = "Hardware video encoder is busy with another active task.",
            )
        }

        try {
            if (isThermalSevereOrCritical()) {
                return CompressionResult(
                    taskId = taskId,
                    status = CompressionStatus.THERMAL_PAUSED,
                    originalSizeBytes = originalSizeBytes,
                    compressedSizeBytes = 0L,
                    durationMs = elapsedMsProvider().coerceAtLeast(0L),
                    errorCode = CompressionErrorCode.THERMAL_THROTTLED,
                    outputTempPath = null,
                    outputMimeType = null,
                    errorMessage = "Paused hardware video compression due to severe device thermal state.",
                )
            }
            return block()
        } finally {
            release(taskId)
        }
    }

    companion object {
        const val MAX_CONCURRENT_VIDEOS: Int = 1
    }
}
