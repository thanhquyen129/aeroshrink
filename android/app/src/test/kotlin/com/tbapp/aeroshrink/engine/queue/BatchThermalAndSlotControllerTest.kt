package com.tbapp.aeroshrink.engine.queue

import com.tbapp.aeroshrink.bridge.BatchErrorCode
import com.tbapp.aeroshrink.bridge.BatchMediaType
import com.tbapp.aeroshrink.bridge.BatchOutputFormat
import com.tbapp.aeroshrink.bridge.BatchPreset
import com.tbapp.aeroshrink.bridge.BatchThermalState
import com.tbapp.aeroshrink.bridge.CompressionErrorCode
import com.tbapp.aeroshrink.bridge.DeviceThermalLevel
import com.tbapp.aeroshrink.engine.common.ThermalMonitor
import com.tbapp.aeroshrink.engine.common.ThermalStatusSource
import com.tbapp.aeroshrink.engine.image.ImageConcurrencyLimiter
import com.tbapp.aeroshrink.engine.video.VideoConcurrencyGate
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference

class BatchThermalAndSlotControllerTest {

    @Test
    fun thermalController_enforcesNominalFairSeriousEscalationResetAndImmediateCritical() = runBlocking {
        val level = AtomicReference(DeviceThermalLevel.NOMINAL)
        val recordedDelays = mutableListOf<Long>()

        val controller8Cores = BatchThermalController(
            thermalLevelProvider = { level.get() },
            delayProvider = DelayProvider { ms -> recordedDelays.add(ms) },
            availableCores = 8,
        )
        assertEquals(3, controller8Cores.effectiveImageLimit(DeviceThermalLevel.NOMINAL))
        assertEquals(1, controller8Cores.effectiveImageLimit(DeviceThermalLevel.FAIR))
        assertEquals(0, controller8Cores.effectiveImageLimit(DeviceThermalLevel.SERIOUS))
        assertEquals(0, controller8Cores.effectiveImageLimit(DeviceThermalLevel.CRITICAL))

        val controller4Cores = BatchThermalController(
            thermalLevelProvider = { DeviceThermalLevel.NOMINAL },
            availableCores = 4,
        )
        assertEquals(2, controller4Cores.effectiveImageLimit(DeviceThermalLevel.NOMINAL))

        // 1. NOMINAL -> Proceed(limit=3), 0 delays
        val dNominal = controller8Cores.evaluateBeforeDispatch()
        assertEquals(ThermalGateDecision.Proceed(BatchThermalState.NOMINAL, 3), dNominal)
        assertTrue(recordedDelays.isEmpty())

        // 2. FAIR -> Proceed(limit=1), 0 delays
        level.set(DeviceThermalLevel.FAIR)
        val dFair = controller8Cores.evaluateBeforeDispatch()
        assertEquals(ThermalGateDecision.Proceed(BatchThermalState.FAIR, 1), dFair)
        assertTrue(recordedDelays.isEmpty())

        // 3. SERIOUS #1 (5s) -> cools back to NOMINAL -> escalation resets!
        val pollCount = AtomicInteger(0)
        val recoveryController = BatchThermalController(
            thermalLevelProvider = {
                when (pollCount.getAndIncrement()) {
                    0 -> DeviceThermalLevel.SERIOUS // hits 5s delay
                    1 -> DeviceThermalLevel.NOMINAL // recovered -> resets stage
                    else -> DeviceThermalLevel.SERIOUS // stays SERIOUS -> 5s, 15s, PauseThermal
                }
            },
            delayProvider = DelayProvider { ms -> recordedDelays.add(ms) },
            availableCores = 8,
        )
        val recovered = recoveryController.evaluateBeforeDispatch()
        assertEquals(ThermalGateDecision.Proceed(BatchThermalState.NOMINAL, 3), recovered)
        assertEquals(listOf(5_000L), recordedDelays)

        // 4. Subsequent persistent SERIOUS starts fresh at 5s -> 15s -> THERMAL_PAUSED
        recordedDelays.clear()
        val paused = recoveryController.evaluateBeforeDispatch()
        assertTrue(paused is ThermalGateDecision.PauseThermal)
        assertEquals(BatchThermalState.SERIOUS, (paused as ThermalGateDecision.PauseThermal).thermalState)
        assertEquals(listOf(5_000L, 15_000L), recordedDelays)

        // 5. CRITICAL -> immediate THERMAL_PAUSED with 0 delay
        recordedDelays.clear()
        level.set(DeviceThermalLevel.CRITICAL)
        val critical = controller8Cores.evaluateBeforeDispatch()
        assertTrue(critical is ThermalGateDecision.PauseThermal)
        assertEquals(BatchThermalState.CRITICAL, (critical as ThermalGateDecision.PauseThermal).thermalState)
        assertTrue(recordedDelays.isEmpty())
    }

    @Test
    fun thermalController_cancelsMidCooldownImmediately() = runBlocking {
        val enteredDelay = CompletableDeferred<Unit>()
        val cancelledFlag = AtomicBoolean(false)

        val controller = BatchThermalController(
            thermalLevelProvider = { DeviceThermalLevel.SERIOUS },
            delayProvider = DelayProvider { ms ->
                enteredDelay.complete(Unit)
                delay(ms) // real cancellable coroutine delay
            },
            availableCores = 8,
        )

        val startedNs = System.nanoTime()
        val job = launch(Dispatchers.Default) {
            try {
                controller.evaluateBeforeDispatch()
            } catch (_: CancellationException) {
                cancelledFlag.set(true)
            }
        }

        enteredDelay.await()
        job.cancel()
        job.join()
        val elapsedMs = (System.nanoTime() - startedNs) / 1_000_000L

        assertTrue(cancelledFlag.get())
        assertTrue("Expected immediate cancellation (< 1000ms), took ${elapsedMs}ms", elapsedMs < 1_000L)
        assertEquals(0L, controller.cooldownSecondsRemaining())
    }

    @Test
    fun slotController_enforcesStrictMutualExclusionAndSharedVideoGate() = runBlocking {
        val thermal = ThermalMonitor(
            object : ThermalStatusSource {
                override val sdkInt: Int = 34
                override fun getCurrentThermalStatus(): Int = ThermalMonitor.STATUS_NONE
                override fun registerListener(onStatusChanged: (Int) -> Unit): AutoCloseable? = null
            },
        )
        val imageLimiter = ImageConcurrencyLimiter(
            thermalLevelProvider = { thermal.currentThermalLevel() },
            maxNominalPermits = 3,
        )
        val videoGate = VideoConcurrencyGate(thermal)
        val slotController = BatchSlotController(
            imageConcurrencyLimiter = imageLimiter,
            videoConcurrencyGate = videoGate,
            delayProvider = DelayProvider { delay(5) },
        )

        val violations = CopyOnWriteArrayList<String>()
        val activeImgCounter = AtomicInteger(0)
        val activeVidCounter = AtomicInteger(0)
        val maxObservedImages = AtomicInteger(0)

        // Launch 9 images and 3 videos concurrently across threads and verify hard mutual exclusion.
        val jobs = (1..9).map { i ->
            async(Dispatchers.Default) {
                slotController.withImageSlot(effectiveImageLimitProvider = { 3 }) {
                    val imgs = activeImgCounter.incrementAndGet()
                    val vids = activeVidCounter.get()
                    maxObservedImages.accumulateAndGet(imgs) { cur, v -> maxOf(cur, v) }
                    if (vids != 0 || imgs > 3) {
                        violations.add("Image $i observed activeVideos=$vids, activeImages=$imgs")
                    }
                    delay(15)
                    activeImgCounter.decrementAndGet()
                }
            }
        } + (1..3).map { v ->
            async(Dispatchers.Default) {
                slotController.withVideoSlot(taskId = "vid_$v") {
                    val vids = activeVidCounter.incrementAndGet()
                    val imgs = activeImgCounter.get()
                    if (vids != 1 || imgs != 0) {
                        violations.add("Video $v observed activeVideos=$vids, activeImages=$imgs")
                    }
                    delay(20)
                    activeVidCounter.decrementAndGet()
                }
            }
        }
        jobs.awaitAll()

        assertTrue("Mutual exclusion violations: $violations", violations.isEmpty())
        assertTrue("Expected concurrent image execution (<=3), max=${maxObservedImages.get()}", maxObservedImages.get() in 1..3)
        val finalSnapshot = slotController.snapshot()
        assertEquals(0, finalSnapshot.activeVideos)
        assertEquals(0, finalSnapshot.activeImages)
        assertTrue(finalSnapshot.satisfiesInvariant(3))

        // Verify coordination with external MediaEngineBridge holding shared VideoConcurrencyGate.
        assertTrue(videoGate.tryAcquire("single_file_bridge_task"))
        val videoEntered = AtomicBoolean(false)
        val waitingVideo = launch(Dispatchers.Default) {
            slotController.withVideoSlot(taskId = "batch_video_waiting") {
                videoEntered.set(true)
            }
        }
        delay(35)
        assertFalse("Batch video must wait while external single-file video holds VideoConcurrencyGate", videoEntered.get())
        videoGate.release("single_file_bridge_task")
        waitingVideo.join()
        assertTrue(videoEntered.get())
    }

    @Test
    fun contractMapper_mapsAllEnumsLosslessly() {
        for (mt in BatchMediaType.values()) {
            assertEquals(mt, BatchContractMapper.toBatchMediaType(BatchContractMapper.toMediaType(mt)))
        }
        for (p in BatchPreset.values()) {
            assertEquals(p, BatchContractMapper.toBatchPreset(BatchContractMapper.toCompressionPreset(p)))
        }
        for (f in BatchOutputFormat.values()) {
            assertEquals(f, BatchContractMapper.toBatchOutputFormat(BatchContractMapper.toOutputFormat(f)))
        }
        for (t in DeviceThermalLevel.values()) {
            assertEquals(t, BatchContractMapper.toDeviceThermalLevel(BatchContractMapper.toBatchThermalState(t)))
        }
        assertEquals(BatchErrorCode.INSUFFICIENT_STORAGE, BatchContractMapper.toBatchErrorCode(CompressionErrorCode.INSUFFICIENT_STORAGE))
        assertEquals(BatchErrorCode.HARDWARE_ENCODER_BUSY, BatchContractMapper.toBatchErrorCode(CompressionErrorCode.HARDWARE_ENCODER_BUSY))
        assertEquals(BatchErrorCode.THERMAL_THROTTLED, BatchContractMapper.toBatchErrorCode(CompressionErrorCode.THERMAL_THROTTLED))
    }
}
