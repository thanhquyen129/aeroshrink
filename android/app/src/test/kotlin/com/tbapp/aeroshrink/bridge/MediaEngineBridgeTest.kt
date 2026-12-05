package com.tbapp.aeroshrink.bridge

import android.os.Build
import androidx.media3.common.MimeTypes
import com.tbapp.aeroshrink.engine.common.DiskSpaceProvider
import com.tbapp.aeroshrink.engine.common.StorageGuard
import com.tbapp.aeroshrink.engine.common.ThermalMonitor
import com.tbapp.aeroshrink.engine.common.ThermalStatusSource
import com.tbapp.aeroshrink.engine.image.EncodedImageAttempt
import com.tbapp.aeroshrink.engine.image.EncodedImageFormat
import com.tbapp.aeroshrink.engine.image.ImageFrameEncoder
import com.tbapp.aeroshrink.engine.image.ImageSourceProbe
import com.tbapp.aeroshrink.engine.image.PerceptualImageCompressor
import com.tbapp.aeroshrink.engine.video.BackendTranscodeOutcome
import com.tbapp.aeroshrink.engine.video.CodecDescriptor
import com.tbapp.aeroshrink.engine.video.CodecInfoSource
import com.tbapp.aeroshrink.engine.video.CodecMimeCapability
import com.tbapp.aeroshrink.engine.video.HardwareCodecCapabilityDetector
import com.tbapp.aeroshrink.engine.video.HardwareVideoCompressor
import com.tbapp.aeroshrink.engine.video.OutputVideoInspection
import com.tbapp.aeroshrink.engine.video.VideoConcurrencyGate
import com.tbapp.aeroshrink.engine.video.VideoProbeProvider
import com.tbapp.aeroshrink.engine.video.VideoSourceProbe
import com.tbapp.aeroshrink.engine.video.VideoTranscodeBackend
import com.tbapp.aeroshrink.engine.video.VideoTranscodeJobSpec
import kotlinx.coroutines.Dispatchers
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference

class MediaEngineBridgeTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    @Test
    fun compressMedia_validatesMissingEmptyPreflightAndVideoProbeFailureInExactOrder() {
        var availableBytes = 10_000L
        val guard = StorageGuard(
            workParentDir = tempFolder.root,
            diskSpaceProvider = DiskSpaceProvider { availableBytes },
            minimumFloorBytes = 0L,
        )
        val thermal = nominalThermal()
        val bridge = MediaEngineBridge(
            storageGuard = guard,
            thermalMonitor = thermal,
            onThermalLevelChanged = {},
            backgroundDispatcher = Dispatchers.Default,
        )

        // 1. Missing file or directory -> CORRUPTED_INPUT
        val missingRes = invokeCompress(
            bridge,
            request(taskId = "t_missing", inputPath = File(tempFolder.root, "missing.jpg").absolutePath),
        )
        assertEquals(CompressionStatus.FAILED, missingRes.status)
        assertEquals(CompressionErrorCode.CORRUPTED_INPUT, missingRes.errorCode)

        val dirRes = invokeCompress(
            bridge,
            request(taskId = "t_dir", inputPath = tempFolder.root.absolutePath),
        )
        assertEquals(CompressionStatus.FAILED, dirRes.status)
        assertEquals(CompressionErrorCode.CORRUPTED_INPUT, dirRes.errorCode)

        // 2. 0-byte file -> CORRUPTED_INPUT even when storage is zero
        availableBytes = 0L
        val zeroFile = File(tempFolder.root, "zero.jpg").apply { writeBytes(ByteArray(0)) }
        val zeroRes = invokeCompress(bridge, request(taskId = "t_zero", inputPath = zeroFile.absolutePath))
        assertEquals(CompressionStatus.FAILED, zeroRes.status)
        assertEquals(CompressionErrorCode.CORRUPTED_INPUT, zeroRes.errorCode)

        // 3. Non-empty file + insufficient storage -> INSUFFICIENT_STORAGE
        val realFile = File(tempFolder.root, "video.mp4").apply { writeBytes(ByteArray(1000)) }
        availableBytes = 1500L
        val lowSpaceRes = invokeCompress(
            bridge,
            request(taskId = "t_low", inputPath = realFile.absolutePath, mediaType = MediaType.VIDEO),
        )
        assertEquals(CompressionStatus.FAILED, lowSpaceRes.status)
        assertEquals(CompressionErrorCode.INSUFFICIENT_STORAGE, lowSpaceRes.errorCode)
        assertEquals(1000L, lowSpaceRes.originalSizeBytes)

        // 4. Video file + sufficient storage + unreadable container -> CORRUPTED_INPUT (real probe path)
        availableBytes = 1501L
        val videoProbeRes = invokeCompress(
            bridge,
            request(taskId = "t_vid", inputPath = realFile.absolutePath, mediaType = MediaType.VIDEO),
        )
        assertEquals(CompressionStatus.FAILED, videoProbeRes.status)
        assertEquals(CompressionErrorCode.CORRUPTED_INPUT, videoProbeRes.errorCode)
        assertEquals(1000L, videoProbeRes.originalSizeBytes)
        assertEquals(0, guard.workDirectory.listFiles()?.size ?: 0)
        bridge.dispose()
    }

    @Test
    fun videoPath_busyReject_disposeReleasesBackend_andCancelAbortsActiveEncode() {
        val guard = StorageGuard(
            workParentDir = tempFolder.newFolder("bridge_video_work"),
            diskSpaceProvider = DiskSpaceProvider { 500_000_000L },
        )
        val thermal = nominalThermal()
        val gate = VideoConcurrencyGate(thermal)

        val cancelHookInvoked = AtomicBoolean(false)
        val backendDisposed = AtomicBoolean(false)
        val encodeStarted = CountDownLatch(1)
        val releaseEncode = CountDownLatch(1)
        val activeCancelHook = AtomicReference<(() -> Unit)?>(null)
        val transcodeCalls = AtomicInteger(0)

        val backend = object : VideoTranscodeBackend {
            override suspend fun transcode(
                spec: VideoTranscodeJobSpec,
                onProgress: (Double) -> Unit,
                registerCancelHook: (() -> Unit) -> Unit,
            ): BackendTranscodeOutcome {
                transcodeCalls.incrementAndGet()
                val hook = {
                    cancelHookInvoked.set(true)
                    releaseEncode.countDown()
                }
                activeCancelHook.set(hook)
                registerCancelHook(hook)
                encodeStarted.countDown()
                assertTrue(
                    "Timed out waiting for cancel/dispose signal",
                    releaseEncode.await(5, TimeUnit.SECONDS),
                )
                return if (cancelHookInvoked.get()) {
                    BackendTranscodeOutcome.Cancelled
                } else {
                    spec.outputFile.writeBytes(ByteArray(2_000))
                    BackendTranscodeOutcome.Completed
                }
            }

            override fun dispose() {
                backendDisposed.set(true)
                activeCancelHook.get()?.invoke()
            }
        }

        val videoCompressor = HardwareVideoCompressor(
            storageGuard = guard,
            thermalMonitor = thermal,
            transcodeBackend = backend,
            codecDetector = HardwareCodecCapabilityDetector(
                object : CodecInfoSource {
                    override val sdkInt: Int = Build.VERSION_CODES.Q
                    override fun listCodecs(): List<CodecDescriptor> = listOf(
                        CodecDescriptor(
                            name = "c2.qti.hevc.encoder",
                            isEncoder = true,
                            isHardwareAccelerated = true,
                            isSoftwareOnly = false,
                            mimeCapabilities = listOf(
                                CodecMimeCapability(
                                    mimeType = MimeTypes.VIDEO_H265,
                                    sizeSupportChecker = { w, h -> w > 0 && h > 0 },
                                ),
                            ),
                        ),
                        CodecDescriptor(
                            name = "c2.qti.avc.encoder",
                            isEncoder = true,
                            isHardwareAccelerated = true,
                            isSoftwareOnly = false,
                            mimeCapabilities = listOf(
                                CodecMimeCapability(
                                    mimeType = MimeTypes.VIDEO_H264,
                                    sizeSupportChecker = { w, h -> w > 0 && h > 0 },
                                ),
                            ),
                        ),
                    )
                },
            ),
            probeProvider = VideoProbeProvider { _, _ ->
                VideoSourceProbe(
                    durationMs = 5_000L,
                    rawWidth = 1280,
                    rawHeight = 720,
                    rotationDegrees = 0,
                    sourceFps = 30.0,
                    sourceVideoBitrateBps = 4_000_000L,
                    hasAudio = true,
                )
            },
            outputValidator = { file ->
                if (!file.exists() || file.length() <= 0L) {
                    null
                } else {
                    OutputVideoInspection(
                        hasVideo = true,
                        hasAudio = false,
                        width = 1280,
                        height = 720,
                        durationMs = 5_000L,
                    )
                }
            },
        )

        val bridge = MediaEngineBridge(
            storageGuard = guard,
            thermalMonitor = thermal,
            onThermalLevelChanged = {},
            videoCompressor = videoCompressor,
            videoConcurrencyGate = gate,
            backgroundDispatcher = Dispatchers.Default,
        )

        val videoFile = File(tempFolder.root, "clip.mp4").apply { writeBytes(ByteArray(8_000)) }

        // 1. Busy reject while gate is held by another task
        assertTrue(gate.tryAcquire("holder"))
        val busyRes = invokeCompress(
            bridge,
            request(
                taskId = "busy_vid",
                inputPath = videoFile.absolutePath,
                mediaType = MediaType.VIDEO,
            ),
        )
        assertEquals(CompressionStatus.FAILED, busyRes.status)
        assertEquals(CompressionErrorCode.HARDWARE_ENCODER_BUSY, busyRes.errorCode)
        assertEquals(0, transcodeCalls.get())
        assertTrue(gate.release("holder"))

        // 2. Cancel aborts an in-flight encode through HardwareVideoCompressor.cancel
        val cancelLatch = CountDownLatch(1)
        val cancelResult = AtomicReference<CompressionResult?>(null)
        bridge.compressMedia(
            request(
                taskId = "cancel_vid",
                inputPath = videoFile.absolutePath,
                mediaType = MediaType.VIDEO,
            ),
        ) { result ->
            cancelResult.set(result.getOrThrow())
            cancelLatch.countDown()
        }
        assertTrue(encodeStarted.await(5, TimeUnit.SECONDS))
        bridge.cancelTask("cancel_vid")
        assertTrue(cancelLatch.await(5, TimeUnit.SECONDS))
        assertEquals(CompressionStatus.CANCELLED, cancelResult.get()!!.status)
        assertTrue(cancelHookInvoked.get())

        // 3. Dispose releases Media3/control backend (HandlerThread.quitSafely chain in production)
        bridge.dispose()
        assertTrue(backendDisposed.get())
    }

    @Test
    fun cancelTaskRaceGuard_deletesOutputAndReturnsCancelled() {
        val guard = StorageGuard(
            workParentDir = tempFolder.root,
            diskSpaceProvider = DiskSpaceProvider { 1_000_000L },
            minimumFloorBytes = 0L,
        )
        val thermal = nominalThermal()
        lateinit var bridge: MediaEngineBridge
        val racingEncoder = object : ImageFrameEncoder {
            override fun probeSource(sourceFile: File) =
                ImageSourceProbe(1000, 1000, false, false, emptyList())

            override fun encodeToFile(
                sourceFile: File,
                destFile: File,
                probe: ImageSourceProbe,
                targetFormat: EncodedImageFormat,
                maxLongEdgePx: Int?,
                quality: Int,
                stripPrivacyMetadata: Boolean,
            ): EncodedImageAttempt {
                destFile.writeBytes(ByteArray(200))
                // Simulate cancellation arriving right before final commit
                bridge.cancelTask("t_race")
                return EncodedImageAttempt(1000, 1000, 200L, true)
            }

            override fun validateOutputImage(outputFile: File) = true
        }
        bridge = MediaEngineBridge(
            storageGuard = guard,
            thermalMonitor = thermal,
            onThermalLevelChanged = {},
            imageCompressor = PerceptualImageCompressor(guard, racingEncoder),
            backgroundDispatcher = Dispatchers.Default,
        )

        val imgFile = File(tempFolder.root, "photo.jpg").apply { writeBytes(ByteArray(5000)) }
        val res = invokeCompress(bridge, request(taskId = "t_race", inputPath = imgFile.absolutePath))
        assertEquals(CompressionStatus.CANCELLED, res.status)
        assertNull(res.outputTempPath)
        assertFalse(File(guard.workDirectory, "t_race").exists())
        bridge.dispose()
    }

    @Test
    fun cancelTaskAndDispose_cleanUpListenersAndTempFilesAndThermalPauseWorks() {
        var listenerClosed = false
        var thermalStatus = ThermalMonitor.STATUS_MODERATE
        val guard = StorageGuard(
            workParentDir = tempFolder.root,
            diskSpaceProvider = DiskSpaceProvider { 100_000L },
            minimumFloorBytes = 0L,
        )
        val thermal = ThermalMonitor(
            object : ThermalStatusSource {
                override val sdkInt: Int = 34
                override fun getCurrentThermalStatus(): Int = thermalStatus
                override fun registerListener(onStatusChanged: (Int) -> Unit): AutoCloseable {
                    return AutoCloseable { listenerClosed = true }
                }
            },
        )
        val bridge = MediaEngineBridge(
            storageGuard = guard,
            thermalMonitor = thermal,
            onThermalLevelChanged = {},
            backgroundDispatcher = Dispatchers.Default,
        )
        bridge.start()

        assertEquals(DeviceThermalLevel.FAIR, bridge.getThermalLevel())

        val realFile = File(tempFolder.root, "photo.jpg").apply { writeBytes(ByteArray(500)) }
        bridge.cancelTask("t_cancel")
        val cancelledRes = invokeCompress(
            bridge,
            request(taskId = "t_cancel", inputPath = realFile.absolutePath),
        )
        assertEquals(CompressionStatus.CANCELLED, cancelledRes.status)
        assertEquals(CompressionErrorCode.NONE, cancelledRes.errorCode)

        // Thermal SEVERE pauses image task cleanly
        thermalStatus = ThermalMonitor.STATUS_SEVERE
        val pausedRes = invokeCompress(
            bridge,
            request(taskId = "t_thermal", inputPath = realFile.absolutePath),
        )
        assertEquals(CompressionStatus.THERMAL_PAUSED, pausedRes.status)
        assertEquals(CompressionErrorCode.THERMAL_THROTTLED, pausedRes.errorCode)

        bridge.dispose()
        assertTrue(listenerClosed)
    }

    private fun nominalThermal(): ThermalMonitor {
        return ThermalMonitor(
            object : ThermalStatusSource {
                override val sdkInt: Int = 34
                override fun getCurrentThermalStatus(): Int = ThermalMonitor.STATUS_NONE
                override fun registerListener(onStatusChanged: (Int) -> Unit): AutoCloseable? = null
            },
        )
    }

    private fun invokeCompress(bridge: MediaEngineBridge, req: CompressionRequest): CompressionResult {
        val latch = CountDownLatch(1)
        var captured: CompressionResult? = null
        bridge.compressMedia(req) { result ->
            captured = result.getOrThrow()
            latch.countDown()
        }
        assertTrue("Timed out waiting for compressMedia callback", latch.await(5, TimeUnit.SECONDS))
        assertNotNull(captured)
        return captured!!
    }

    private fun request(
        taskId: String,
        inputPath: String,
        mediaType: MediaType = MediaType.IMAGE,
    ): CompressionRequest {
        return CompressionRequest(
            taskId = taskId,
            inputPath = inputPath,
            mediaType = mediaType,
            preset = CompressionPreset.SMART_BALANCE,
            outputFormat = OutputFormat.AUTO_OPTIMAL,
            stripPrivacyMetadata = false,
            muteAudio = false,
        )
    }
}
