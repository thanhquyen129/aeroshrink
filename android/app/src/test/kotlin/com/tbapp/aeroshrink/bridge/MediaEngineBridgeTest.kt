package com.tbapp.aeroshrink.bridge

import com.tbapp.aeroshrink.engine.common.DiskSpaceProvider
import com.tbapp.aeroshrink.engine.common.StorageGuard
import com.tbapp.aeroshrink.engine.common.ThermalMonitor
import com.tbapp.aeroshrink.engine.common.ThermalStatusSource
import com.tbapp.aeroshrink.engine.image.EncodedImageAttempt
import com.tbapp.aeroshrink.engine.image.EncodedImageFormat
import com.tbapp.aeroshrink.engine.image.ImageFrameEncoder
import com.tbapp.aeroshrink.engine.image.ImageSourceProbe
import com.tbapp.aeroshrink.engine.image.PerceptualImageCompressor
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

class MediaEngineBridgeTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    @Test
    fun compressMedia_validatesMissingEmptyPreflightAndVideoUnsupportedInExactOrder() {
        var availableBytes = 10_000L
        val guard = StorageGuard(
            workParentDir = tempFolder.root,
            diskSpaceProvider = DiskSpaceProvider { availableBytes },
        )
        val thermal = ThermalMonitor(
            object : ThermalStatusSource {
                override val sdkInt: Int = 34
                override fun getCurrentThermalStatus(): Int = ThermalMonitor.STATUS_NONE
                override fun registerListener(onStatusChanged: (Int) -> Unit): AutoCloseable? = null
            },
        )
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

        // 4. Video file + sufficient storage -> UNSUPPORTED_CODEC until Prompt 02
        availableBytes = 1501L
        val videoStubRes = invokeCompress(
            bridge,
            request(taskId = "t_vid", inputPath = realFile.absolutePath, mediaType = MediaType.VIDEO),
        )
        assertEquals(CompressionStatus.FAILED, videoStubRes.status)
        assertEquals(CompressionErrorCode.UNSUPPORTED_CODEC, videoStubRes.errorCode)
        assertEquals(1000L, videoStubRes.originalSizeBytes)
        assertEquals(0, guard.workDirectory.listFiles()?.size ?: 0)
        bridge.dispose()
    }

    @Test
    fun cancelTaskRaceGuard_deletesOutputAndReturnsCancelled() {
        val guard = StorageGuard(
            workParentDir = tempFolder.root,
            diskSpaceProvider = DiskSpaceProvider { 1_000_000L },
        )
        val thermal = ThermalMonitor(
            object : ThermalStatusSource {
                override val sdkInt: Int = 34
                override fun getCurrentThermalStatus(): Int = ThermalMonitor.STATUS_NONE
                override fun registerListener(onStatusChanged: (Int) -> Unit): AutoCloseable? = null
            },
        )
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
