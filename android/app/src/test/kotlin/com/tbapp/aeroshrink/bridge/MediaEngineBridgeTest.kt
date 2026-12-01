package com.tbapp.aeroshrink.bridge

import com.tbapp.aeroshrink.engine.common.DiskSpaceProvider
import com.tbapp.aeroshrink.engine.common.StorageGuard
import com.tbapp.aeroshrink.engine.common.ThermalMonitor
import com.tbapp.aeroshrink.engine.common.ThermalStatusSource
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

class MediaEngineBridgeTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    @Test
    fun compressMedia_validatesMissingEmptyPreflightAndUnsupportedInExactOrder() {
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
        val realFile = File(tempFolder.root, "photo.jpg").apply { writeBytes(ByteArray(1000)) }
        availableBytes = 1500L
        val lowSpaceRes = invokeCompress(bridge, request(taskId = "t_low", inputPath = realFile.absolutePath))
        assertEquals(CompressionStatus.FAILED, lowSpaceRes.status)
        assertEquals(CompressionErrorCode.INSUFFICIENT_STORAGE, lowSpaceRes.errorCode)
        assertEquals(1000L, lowSpaceRes.originalSizeBytes)

        // 4. Non-empty file + sufficient storage -> UNSUPPORTED_CODEC
        availableBytes = 1501L
        val stubRes = invokeCompress(bridge, request(taskId = "t_ok", inputPath = realFile.absolutePath))
        assertEquals(CompressionStatus.FAILED, stubRes.status)
        assertEquals(CompressionErrorCode.UNSUPPORTED_CODEC, stubRes.errorCode)
        assertEquals(1000L, stubRes.originalSizeBytes)
        assertEquals(0, guard.workDirectory.listFiles()?.size ?: 0)
    }

    @Test
    fun cancelTaskAndDispose_cleanUpListenersAndTempFiles() {
        var listenerClosed = false
        val guard = StorageGuard(
            workParentDir = tempFolder.root,
            diskSpaceProvider = DiskSpaceProvider { 100_000L },
        )
        val thermal = ThermalMonitor(
            object : ThermalStatusSource {
                override val sdkInt: Int = 34
                override fun getCurrentThermalStatus(): Int = ThermalMonitor.STATUS_MODERATE
                override fun registerListener(onStatusChanged: (Int) -> Unit): AutoCloseable {
                    return AutoCloseable { listenerClosed = true }
                }
            },
        )
        val bridge = MediaEngineBridge(
            storageGuard = guard,
            thermalMonitor = thermal,
            onThermalLevelChanged = {},
        )
        bridge.start()

        assertEquals(DeviceThermalLevel.FAIR, bridge.getThermalLevel())

        val realFile = File(tempFolder.root, "video.mp4").apply { writeBytes(ByteArray(500)) }
        bridge.cancelTask("t_cancel")
        val cancelledRes = invokeCompress(
            bridge,
            request(taskId = "t_cancel", inputPath = realFile.absolutePath),
        )
        assertEquals(CompressionStatus.CANCELLED, cancelledRes.status)
        assertEquals(CompressionErrorCode.NONE, cancelledRes.errorCode)

        bridge.dispose()
        assertTrue(listenerClosed)
    }

    private fun invokeCompress(bridge: MediaEngineBridge, req: CompressionRequest): CompressionResult {
        var captured: CompressionResult? = null
        bridge.compressMedia(req) { result ->
            captured = result.getOrThrow()
        }
        assertNotNull(captured)
        return captured!!
    }

    private fun request(taskId: String, inputPath: String): CompressionRequest {
        return CompressionRequest(
            taskId = taskId,
            inputPath = inputPath,
            mediaType = MediaType.IMAGE,
            preset = CompressionPreset.SMART_BALANCE,
            outputFormat = OutputFormat.AUTO_OPTIMAL,
            stripPrivacyMetadata = false,
            muteAudio = false,
        )
    }
}
