package com.tbapp.aeroshrink.engine.queue

import com.tbapp.aeroshrink.bridge.BatchThermalState
import com.tbapp.aeroshrink.bridge.DeviceThermalLevel
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.max
import kotlin.math.min

fun interface DelayProvider {
    suspend fun delayMillis(millis: Long)
}

sealed class ThermalGateDecision {
    data class Proceed(
        val thermalState: BatchThermalState,
        val effectiveImageLimit: Int,
    ) : ThermalGateDecision()

    data class PauseThermal(
        val thermalState: BatchThermalState,
        val reason: String,
    ) : ThermalGateDecision()
}

/**
 * Progressive thermal state machine for batch execution:
 * - `NOMINAL`  -> `min(3, max(1, cores / 2))` images or `1` video
 * - `FAIR`     -> `1` image or `1` video
 * - `SERIOUS`  -> cancellable 5s cooldown -> re-evaluate -> cancellable 15s cooldown -> `THERMAL_PAUSED`
 * - `CRITICAL` -> immediate `THERMAL_PAUSED` (zero delay)
 *
 * Uses coroutine-cancellable [DelayProvider] (never `Thread.sleep`), so `pauseJob` / `cancelJob`
 * aborts cooldowns immediately.
 */
class BatchThermalController(
    private val thermalLevelProvider: () -> DeviceThermalLevel,
    private val delayProvider: DelayProvider = DelayProvider { millis -> delay(millis) },
    private val clockMillis: () -> Long = { System.currentTimeMillis() },
    private val availableCores: Int = Runtime.getRuntime().availableProcessors(),
) {
    private val seriousStage = AtomicInteger(0)
    private val cooldownUntilEpochMs = AtomicLong(0L)

    fun currentThermalState(): BatchThermalState {
        return BatchContractMapper.toBatchThermalState(thermalLevelProvider())
    }

    fun cooldownSecondsRemaining(): Long {
        val until = cooldownUntilEpochMs.get()
        if (until <= 0L) return 0L
        val remainingMs = until - clockMillis()
        if (remainingMs <= 0L) return 0L
        return (remainingMs + 999L) / 1000L
    }

    fun effectiveImageLimit(level: DeviceThermalLevel = thermalLevelProvider()): Int {
        return when (level) {
            DeviceThermalLevel.NOMINAL -> min(MAX_IMAGE_CONCURRENCY, max(1, availableCores / 2))
            DeviceThermalLevel.FAIR -> 1
            DeviceThermalLevel.SERIOUS, DeviceThermalLevel.CRITICAL -> 0
        }
    }

    fun resetEscalation() {
        seriousStage.set(0)
        cooldownUntilEpochMs.set(0L)
    }

    /**
     * Evaluates device thermal status before dispatching the next batch unit.
     * Suspends through progressive cooldown windows (`5s -> 15s`) if the device is `SERIOUS`,
     * and cancels immediately if the calling coroutine is cancelled.
     */
    suspend fun evaluateBeforeDispatch(
        isCancelled: () -> Boolean = { false },
        onCooldownChanged: (BatchThermalState, Long) -> Unit = { _, _ -> },
    ): ThermalGateDecision {
        while (true) {
            if (isCancelled()) {
                cooldownUntilEpochMs.set(0L)
                throw CancellationException("Thermal evaluation cancelled.")
            }

            val level = thermalLevelProvider()
            val mappedState = BatchContractMapper.toBatchThermalState(level)
            when (level) {
                DeviceThermalLevel.NOMINAL -> {
                    resetEscalation()
                    onCooldownChanged(mappedState, 0L)
                    return ThermalGateDecision.Proceed(
                        thermalState = mappedState,
                        effectiveImageLimit = effectiveImageLimit(level),
                    )
                }
                DeviceThermalLevel.FAIR -> {
                    resetEscalation()
                    onCooldownChanged(mappedState, 0L)
                    return ThermalGateDecision.Proceed(
                        thermalState = mappedState,
                        effectiveImageLimit = 1,
                    )
                }
                DeviceThermalLevel.CRITICAL -> {
                    resetEscalation()
                    onCooldownChanged(mappedState, 0L)
                    return ThermalGateDecision.PauseThermal(
                        thermalState = BatchThermalState.CRITICAL,
                        reason = "Device entered CRITICAL thermal state — paused immediately.",
                    )
                }
                DeviceThermalLevel.SERIOUS -> {
                    val stageIndex = seriousStage.getAndIncrement()
                    if (stageIndex >= COOLDOWN_STAGES_MS.size) {
                        resetEscalation()
                        onCooldownChanged(BatchThermalState.SERIOUS, 0L)
                        return ThermalGateDecision.PauseThermal(
                            thermalState = BatchThermalState.SERIOUS,
                            reason = "Device remained in SERIOUS thermal state after 5s and 15s cooldowns.",
                        )
                    }
                    val waitMs = COOLDOWN_STAGES_MS[stageIndex]
                    val waitSec = waitMs / 1000L
                    cooldownUntilEpochMs.set(clockMillis() + waitMs)
                    onCooldownChanged(BatchThermalState.SERIOUS, waitSec)
                    try {
                        delayProvider.delayMillis(waitMs)
                    } finally {
                        cooldownUntilEpochMs.set(0L)
                        onCooldownChanged(mappedState, 0L)
                    }
                }
            }
        }
    }

    companion object {
        const val MAX_IMAGE_CONCURRENCY = 3
        const val COOLDOWN_STAGE_1_MS = 5_000L
        const val COOLDOWN_STAGE_2_MS = 15_000L
        val COOLDOWN_STAGES_MS = longArrayOf(COOLDOWN_STAGE_1_MS, COOLDOWN_STAGE_2_MS)
    }
}
