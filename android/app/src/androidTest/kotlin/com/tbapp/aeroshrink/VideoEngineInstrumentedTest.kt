package com.tbapp.aeroshrink

import android.content.res.AssetManager
import android.media.MediaCodecList
import androidx.media3.common.MimeTypes
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.tbapp.aeroshrink.bridge.CompressionErrorCode
import com.tbapp.aeroshrink.bridge.CompressionPreset
import com.tbapp.aeroshrink.bridge.CompressionRequest
import com.tbapp.aeroshrink.bridge.CompressionStatus
import com.tbapp.aeroshrink.bridge.MediaType
import com.tbapp.aeroshrink.bridge.OutputFormat
import com.tbapp.aeroshrink.engine.common.StorageGuard
import com.tbapp.aeroshrink.engine.common.ThermalMonitor
import com.tbapp.aeroshrink.engine.video.HardwareCodecCapabilityDetector
import com.tbapp.aeroshrink.engine.video.HardwareVideoCompressor
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.io.FileOutputStream

/**
 * Device/emulator instrumentation skeleton for the Media3 hardware video engine.
 *
 * Requires either:
 * - `androidTest/assets/sample_video.mp4`, or
 * - instrumentation args `-e sample_video_path /sdcard/.../clip.mp4`
 *
 * Skips gracefully via [assumeTrue] when no sample asset is available so CI stays green
 * without fabricating encode results.
 */
@RunWith(AndroidJUnit4::class)
class VideoEngineInstrumentedTest {

    @Test
    fun hardwareCodecDetector_listsOnlyNonSoftwareEncodersOnDevice() {
        val detector = HardwareCodecCapabilityDetector()
        val hevc = detector.findHardwareEncoders(MimeTypes.VIDEO_H265)
        val avc = detector.findHardwareEncoders(MimeTypes.VIDEO_H264)

        for ((descriptor, _) in hevc + avc) {
            assertFalse(
                "Software-named encoder leaked into hardware list: ${descriptor.name}",
                HardwareCodecCapabilityDetector.isKnownSoftwareCodecName(descriptor.name),
            )
            assertTrue(descriptor.isEncoder)
        }

        // Device must expose at least one hardware AVC or HEVC encoder for Media3 Transformer.
        assumeTrue(
            "Device has no hardware AVC/HEVC encoder; skipping Media3 readiness assertion",
            hevc.isNotEmpty() || avc.isNotEmpty(),
        )
        assertTrue(MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos.isNotEmpty())
    }

    @Test
    fun media3Compress_smartBalance_succeedsWhenSampleAssetPresent() = runBlocking {
        val ctx = InstrumentationRegistry.getInstrumentation().targetContext
        val workRoot = File(ctx.cacheDir, "video_instrumented_work").apply {
            deleteRecursively()
            mkdirs()
        }

        try {
            val sample = resolveSampleVideo(workRoot)
            assumeTrue(
                "No sample_video.mp4 in androidTest assets and no sample_video_path arg; " +
                    "skipping real Media3 encode. Provide assets/sample_video.mp4 for device verification.",
                sample != null && sample.exists() && sample.length() > 0L,
            )
            val source = sample!!

            val guard = StorageGuard(workRoot)
            val thermal = ThermalMonitor(ctx)
            val compressor = HardwareVideoCompressor(
                applicationContext = ctx,
                storageGuard = guard,
                thermalMonitor = thermal,
            )

            try {
                val progress = mutableListOf<Double>()
                val result = compressor.compress(
                    request = CompressionRequest(
                        taskId = "inst_video_smart",
                        inputPath = source.absolutePath,
                        mediaType = MediaType.VIDEO,
                        preset = CompressionPreset.SMART_BALANCE,
                        outputFormat = OutputFormat.AUTO_OPTIMAL,
                        stripPrivacyMetadata = false,
                        muteAudio = false,
                    ),
                    originalSizeBytes = source.length(),
                    isCancelled = { false },
                    onProgress = { progress.add(it) },
                )

                assertTrue(
                    "Unexpected video status=${result.status} code=${result.errorCode} msg=${result.errorMessage}",
                    result.status == CompressionStatus.SUCCESS ||
                        result.status == CompressionStatus.SKIPPED_NO_GAIN ||
                        (
                            result.status == CompressionStatus.FAILED &&
                                result.errorCode == CompressionErrorCode.UNSUPPORTED_CODEC
                            ),
                )

                if (result.status == CompressionStatus.SUCCESS) {
                    assertNotNull(result.outputTempPath)
                    val out = File(result.outputTempPath!!)
                    assertTrue(out.exists())
                    assertTrue(out.length() > 0L)
                    assertTrue(progress.isNotEmpty())
                    assertEquals(1.0, progress.last(), 0.001)
                }

                // Corrupted input must not leave scratch dirs behind.
                val corrupt = File(workRoot, "corrupt.mp4").apply { writeBytes(byteArrayOf(0x00, 0x01, 0x02)) }
                val corruptRes = compressor.compress(
                    request = CompressionRequest(
                        taskId = "inst_video_corrupt",
                        inputPath = corrupt.absolutePath,
                        mediaType = MediaType.VIDEO,
                        preset = CompressionPreset.SMART_BALANCE,
                        outputFormat = OutputFormat.AUTO_OPTIMAL,
                        stripPrivacyMetadata = false,
                        muteAudio = false,
                    ),
                    originalSizeBytes = corrupt.length(),
                    isCancelled = { false },
                    onProgress = {},
                )
                assertEquals(CompressionStatus.FAILED, corruptRes.status)
                assertEquals(CompressionErrorCode.CORRUPTED_INPUT, corruptRes.errorCode)
                assertFalse(File(guard.workDirectory, "inst_video_corrupt").exists())
            } finally {
                compressor.dispose()
            }
        } finally {
            workRoot.deleteRecursively()
        }
    }

    @Test
    fun explicitHevc_failsCleanlyWhenHardwareHevcUnavailable() = runBlocking {
        val ctx = InstrumentationRegistry.getInstrumentation().targetContext
        val detector = HardwareCodecCapabilityDetector()
        val hasHwHevc = detector.findHardwareEncoders(MimeTypes.VIDEO_H265).isNotEmpty()
        assumeTrue(
            "Device has hardware HEVC; this negative-path test only runs when HEVC HW is absent",
            !hasHwHevc,
        )

        val workRoot = File(ctx.cacheDir, "video_instrumented_hevc_neg").apply {
            deleteRecursively()
            mkdirs()
        }
        try {
            val sample = resolveSampleVideo(workRoot)
            assumeTrue("No sample video for explicit HEVC negative path", sample != null)

            val guard = StorageGuard(workRoot)
            val compressor = HardwareVideoCompressor(
                applicationContext = ctx,
                storageGuard = guard,
                thermalMonitor = ThermalMonitor(ctx),
            )
            try {
                val result = compressor.compress(
                    request = CompressionRequest(
                        taskId = "inst_hevc_explicit",
                        inputPath = sample!!.absolutePath,
                        mediaType = MediaType.VIDEO,
                        preset = CompressionPreset.SMART_BALANCE,
                        outputFormat = OutputFormat.HEVC,
                        stripPrivacyMetadata = false,
                        muteAudio = false,
                    ),
                    originalSizeBytes = sample.length(),
                    isCancelled = { false },
                    onProgress = {},
                )
                assertEquals(CompressionStatus.FAILED, result.status)
                assertEquals(CompressionErrorCode.UNSUPPORTED_CODEC, result.errorCode)
            } finally {
                compressor.dispose()
            }
        } finally {
            workRoot.deleteRecursively()
        }
    }

    private fun resolveSampleVideo(workRoot: File): File? {
        val args = InstrumentationRegistry.getArguments()
        val externalPath = args.getString("sample_video_path")
        if (!externalPath.isNullOrBlank()) {
            val external = File(externalPath)
            if (external.exists() && external.isFile && external.length() > 0L) {
                return external
            }
        }

        val assets: AssetManager = InstrumentationRegistry.getInstrumentation().context.assets
        val assetNames = runCatching { assets.list("")?.toList().orEmpty() }.getOrDefault(emptyList())
        if (!assetNames.contains(SAMPLE_ASSET_NAME)) {
            return null
        }

        val dest = File(workRoot, SAMPLE_ASSET_NAME)
        assets.open(SAMPLE_ASSET_NAME).use { input ->
            FileOutputStream(dest).use { output ->
                input.copyTo(output)
            }
        }
        return dest.takeIf { it.exists() && it.length() > 0L }
    }

    companion object {
        private const val SAMPLE_ASSET_NAME = "sample_video.mp4"
    }
}
