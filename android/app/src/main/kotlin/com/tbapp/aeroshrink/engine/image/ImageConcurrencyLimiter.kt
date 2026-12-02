package com.tbapp.aeroshrink.engine.image

import com.tbapp.aeroshrink.bridge.DeviceThermalLevel
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlin.math.max
import kotlin.math.min

class ThermalThrottledException(message: String) : RuntimeException(message)

/**
 * Dynamic coroutine-based concurrency limiter for image compression.
 * Adjusts permit count dynamically between NOMINAL (<= 3) and FAIR (1),
 * and pauses immediately on SERIOUS / CRITICAL thermal states.
 */
class ImageConcurrencyLimiter(
    private val thermalLevelProvider: () -> DeviceThermalLevel,
    private val maxNominalPermits: Int = defaultNominalConcurrency(),
) {
    private val mutex = Mutex()
    private val waiters = ArrayDeque<CompletableDeferred<Unit>>()
    private var activeCount: Int = 0

    suspend fun <T> withPermit(
        isCancelled: () -> Boolean = { false },
        block: suspend () -> T,
    ): T {
        acquire(isCancelled)
        try {
            return block()
        } finally {
            release()
        }
    }

    suspend fun acquire(isCancelled: () -> Boolean = { false }) {
        if (isCancelled()) {
            throw CancellationException("Task cancelled before acquiring image concurrency permit.")
        }

        val initialLimit = effectiveLimit()
        if (initialLimit <= 0) {
            throw ThermalThrottledException("Device thermal level too high for image processing.")
        }

        var waiter: CompletableDeferred<Unit>? = null
        mutex.withLock {
            val limit = effectiveLimit()
            if (limit <= 0) {
                throw ThermalThrottledException("Device thermal level too high for image processing.")
            }
            if (activeCount < limit && waiters.isEmpty()) {
                activeCount += 1
                return
            }
            val deferred = CompletableDeferred<Unit>()
            waiters.addLast(deferred)
            waiter = deferred
        }

        val pending = waiter!!
        try {
            pending.await()
        } catch (ce: CancellationException) {
            var wakeReplacement = false
            mutex.withLock {
                val removed = waiters.remove(pending)
                if (!removed && pending.isCompleted && !pending.isCancelled) {
                    activeCount = (activeCount - 1).coerceAtLeast(0)
                    wakeReplacement = true
                }
            }
            if (wakeReplacement) {
                refreshThermalPolicy()
            }
            throw ce
        }

        if (isCancelled()) {
            release()
            throw CancellationException("Task cancelled while waiting for image concurrency permit.")
        }

        if (effectiveLimit() <= 0) {
            release()
            throw ThermalThrottledException("Device entered thermal throttling while task was queued.")
        }
    }

    suspend fun release() {
        mutex.withLock {
            activeCount = (activeCount - 1).coerceAtLeast(0)
            dispatchWaitersLocked()
        }
    }

    suspend fun refreshThermalPolicy() {
        mutex.withLock {
            dispatchWaitersLocked()
        }
    }

    fun currentMaxPermits(): Int = effectiveLimit()

    private fun effectiveLimit(): Int {
        return when (thermalLevelProvider()) {
            DeviceThermalLevel.NOMINAL -> maxNominalPermits.coerceIn(1, MAX_IMAGE_CONCURRENCY)
            DeviceThermalLevel.FAIR -> 1
            DeviceThermalLevel.SERIOUS, DeviceThermalLevel.CRITICAL -> 0
        }
    }

    private fun dispatchWaitersLocked() {
        val limit = effectiveLimit()
        if (limit <= 0) {
            while (waiters.isNotEmpty()) {
                val next = waiters.removeFirst()
                next.completeExceptionally(
                    ThermalThrottledException("Device entered thermal throttling while task was queued."),
                )
            }
            return
        }
        while (activeCount < limit && waiters.isNotEmpty()) {
            val next = waiters.removeFirst()
            if (next.complete(Unit)) {
                activeCount += 1
            }
        }
    }

    companion object {
        const val MAX_IMAGE_CONCURRENCY = 3

        fun defaultNominalConcurrency(
            availableCores: Int = Runtime.getRuntime().availableProcessors(),
        ): Int {
            return min(MAX_IMAGE_CONCURRENCY, max(1, availableCores / 2))
        }
    }
}
