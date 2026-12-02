package com.tbapp.aeroshrink.engine.image

import com.tbapp.aeroshrink.bridge.DeviceThermalLevel
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.atomic.AtomicInteger

class ImageConcurrencyLimiterTest {

    @Test
    fun dynamicThermalPolicy_adjustsBetweenNominalAndFairAndBlocksSevere() = runBlocking {
        var thermal = DeviceThermalLevel.NOMINAL
        val limiter = ImageConcurrencyLimiter(
            thermalLevelProvider = { thermal },
            maxNominalPermits = 3,
        )

        assertEquals(3, limiter.currentMaxPermits())
        thermal = DeviceThermalLevel.FAIR
        assertEquals(1, limiter.currentMaxPermits())
        thermal = DeviceThermalLevel.SERIOUS
        assertEquals(0, limiter.currentMaxPermits())

        // Verify at FAIR only 1 runs concurrently
        thermal = DeviceThermalLevel.FAIR
        val active = AtomicInteger(0)
        val maxSeen = AtomicInteger(0)

        val jobs = (1..3).map {
            async {
                limiter.withPermit {
                    val now = active.incrementAndGet()
                    maxSeen.updateAndGet { prev -> maxOf(prev, now) }
                    delay(20)
                    active.decrementAndGet()
                }
            }
        }
        jobs.forEach { it.await() }
        assertEquals(1, maxSeen.get())

        // Restore NOMINAL -> permits expand dynamically up to 3
        thermal = DeviceThermalLevel.NOMINAL
        limiter.refreshThermalPolicy()
        assertEquals(3, limiter.currentMaxPermits())
        assertTrue(ImageConcurrencyLimiter.defaultNominalConcurrency(16) <= 3)
    }

    @Test
    fun acquire_throwsThermalThrottledExceptionOnSeriousAndCritical() {
        val limiter = ImageConcurrencyLimiter(
            thermalLevelProvider = { DeviceThermalLevel.CRITICAL },
        )
        assertThrows(ThermalThrottledException::class.java) {
            runBlocking {
                limiter.acquire()
            }
        }
    }

    @Test
    fun refreshThermalPolicy_wakesQueuedWaitersOnFairToNominalTransition() = runBlocking {
        var thermal = DeviceThermalLevel.FAIR
        val limiter = ImageConcurrencyLimiter(
            thermalLevelProvider = { thermal },
            maxNominalPermits = 3,
        )

        val firstEntered = CompletableDeferred<Unit>()
        val releaseFirst = CompletableDeferred<Unit>()
        val queuedEnteredCount = AtomicInteger(0)
        val bothQueuedEntered = CompletableDeferred<Unit>()

        val firstJob = async {
            limiter.withPermit {
                firstEntered.complete(Unit)
                withTimeout(3_000L) { releaseFirst.await() }
            }
        }
        withTimeout(3_000L) { firstEntered.await() }

        val waiter2 = async {
            limiter.withPermit {
                if (queuedEnteredCount.incrementAndGet() >= 2) {
                    bothQueuedEntered.complete(Unit)
                }
            }
        }
        val waiter3 = async {
            limiter.withPermit {
                if (queuedEnteredCount.incrementAndGet() >= 2) {
                    bothQueuedEntered.complete(Unit)
                }
            }
        }

        // Let waiters enqueue while capped at 1 permit in FAIR state
        delay(30)
        assertEquals(0, queuedEnteredCount.get())

        // Transition FAIR -> NOMINAL and verify queued waiters wake without waiting for job 1
        thermal = DeviceThermalLevel.NOMINAL
        limiter.refreshThermalPolicy()

        withTimeout(3_000L) { bothQueuedEntered.await() }
        releaseFirst.complete(Unit)
        firstJob.await()
        waiter2.await()
        waiter3.await()
        assertEquals(2, queuedEnteredCount.get())
    }
}
