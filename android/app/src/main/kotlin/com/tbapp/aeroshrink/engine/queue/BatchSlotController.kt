package com.tbapp.aeroshrink.engine.queue

import com.tbapp.aeroshrink.engine.image.ImageConcurrencyLimiter
import com.tbapp.aeroshrink.engine.video.VideoConcurrencyGate
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.delay
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

data class BatchSlotSnapshot(
    val activeVideos: Int,
    val activeImages: Int,
    val pendingVideos: Int,
) {
    fun satisfiesInvariant(maxImages: Int): Boolean {
        return (activeVideos == 1 && activeImages == 0) ||
            (activeVideos == 0 && activeImages in 0..maxImages)
    }
}

/**
 * Enforces strict hardware mutual exclusion across the batch execution loop:
 * `(activeVideos == 1 && activeImages == 0) || (activeVideos == 0 && activeImages <= effectiveImageLimit)`
 * while sharing the process-scoped [ImageConcurrencyLimiter] and [VideoConcurrencyGate]
 * so single-file calls (MediaEngineBridge) and batch jobs never contend on hardware encoders.
 */
class BatchSlotController(
    private val imageConcurrencyLimiter: ImageConcurrencyLimiter,
    private val videoConcurrencyGate: VideoConcurrencyGate,
    private val delayProvider: DelayProvider = DelayProvider { millis -> delay(millis) },
) {
    private val mutex = Mutex()
    private var activeVideos: Int = 0
    private var activeImages: Int = 0
    private var pendingVideos: Int = 0
    private val stateWaiters = ArrayDeque<CompletableDeferred<Unit>>()

    suspend fun snapshot(): BatchSlotSnapshot = mutex.withLock {
        BatchSlotSnapshot(
            activeVideos = activeVideos,
            activeImages = activeImages,
            pendingVideos = pendingVideos,
        )
    }

    suspend fun <T> withImageSlot(
        effectiveImageLimitProvider: () -> Int,
        isCancelled: () -> Boolean = { false },
        block: suspend () -> T,
    ): T {
        acquireImageSlot(effectiveImageLimitProvider, isCancelled)
        try {
            return block()
        } finally {
            releaseImageSlot()
        }
    }

    suspend fun <T> withVideoSlot(
        taskId: String,
        isCancelled: () -> Boolean = { false },
        block: suspend () -> T,
    ): T {
        acquireVideoSlot(taskId, isCancelled)
        try {
            return block()
        } finally {
            releaseVideoSlot(taskId)
        }
    }

    suspend fun acquireImageSlot(
        effectiveImageLimitProvider: () -> Int,
        isCancelled: () -> Boolean = { false },
    ) {
        while (true) {
            if (isCancelled()) {
                throw CancellationException("Cancelled while waiting for image slot.")
            }

            var waiter: CompletableDeferred<Unit>? = null
            mutex.withLock {
                val limit = effectiveImageLimitProvider().coerceAtLeast(0)
                if (activeVideos == 0 && pendingVideos == 0 && limit > 0 && activeImages < limit) {
                    activeImages += 1
                    return@withLock
                }
                val deferred = CompletableDeferred<Unit>()
                stateWaiters.addLast(deferred)
                waiter = deferred
            }

            val pending = waiter
            if (pending == null) {
                try {
                    imageConcurrencyLimiter.acquire(isCancelled = isCancelled)
                    return
                } catch (t: Throwable) {
                    mutex.withLock {
                        activeImages = (activeImages - 1).coerceAtLeast(0)
                        notifyWaitersLocked()
                    }
                    throw t
                }
            }

            try {
                pending.await()
            } catch (ce: CancellationException) {
                mutex.withLock { stateWaiters.remove(pending) }
                throw ce
            }
        }
    }

    suspend fun releaseImageSlot() {
        try {
            imageConcurrencyLimiter.release()
        } finally {
            mutex.withLock {
                activeImages = (activeImages - 1).coerceAtLeast(0)
                notifyWaitersLocked()
            }
        }
    }

    suspend fun acquireVideoSlot(
        taskId: String,
        isCancelled: () -> Boolean = { false },
    ) {
        if (isCancelled()) {
            throw CancellationException("Cancelled before acquiring video slot.")
        }

        mutex.withLock {
            pendingVideos += 1
        }

        var acquiredLocalVideoSlot = false
        try {
            // 1. Wait until all in-flight images and any prior video drain to 0.
            while (!acquiredLocalVideoSlot) {
                if (isCancelled()) {
                    throw CancellationException("Cancelled while waiting for active media slots to drain.")
                }
                var waiter: CompletableDeferred<Unit>? = null
                mutex.withLock {
                    if (activeVideos == 0 && activeImages == 0) {
                        activeVideos = 1
                        pendingVideos = (pendingVideos - 1).coerceAtLeast(0)
                        acquiredLocalVideoSlot = true
                    } else {
                        val deferred = CompletableDeferred<Unit>()
                        stateWaiters.addLast(deferred)
                        waiter = deferred
                    }
                }
                val pending = waiter ?: break
                try {
                    pending.await()
                } catch (ce: CancellationException) {
                    mutex.withLock { stateWaiters.remove(pending) }
                    throw ce
                }
            }

            // 2. Acquire the shared process-scoped VideoConcurrencyGate (coordinates with MediaEngineBridge).
            while (!videoConcurrencyGate.tryAcquire(taskId)) {
                if (isCancelled()) {
                    throw CancellationException("Cancelled while waiting for shared hardware video encoder.")
                }
                delayProvider.delayMillis(SHARED_GATE_POLL_MS)
            }
        } catch (t: Throwable) {
            mutex.withLock {
                if (acquiredLocalVideoSlot) {
                    activeVideos = 0
                } else {
                    pendingVideos = (pendingVideos - 1).coerceAtLeast(0)
                }
                notifyWaitersLocked()
            }
            videoConcurrencyGate.release(taskId)
            throw t
        }
    }

    suspend fun releaseVideoSlot(taskId: String) {
        try {
            videoConcurrencyGate.release(taskId)
        } finally {
            mutex.withLock {
                activeVideos = 0
                notifyWaitersLocked()
            }
        }
    }

    suspend fun notifyPolicyChanged() {
        mutex.withLock {
            notifyWaitersLocked()
        }
    }

    private fun notifyWaitersLocked() {
        while (stateWaiters.isNotEmpty()) {
            stateWaiters.removeFirst().complete(Unit)
        }
    }

    companion object {
        private const val SHARED_GATE_POLL_MS = 50L
    }
}
