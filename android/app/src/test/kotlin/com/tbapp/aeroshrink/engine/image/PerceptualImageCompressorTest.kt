package com.tbapp.aeroshrink.engine.image

import com.tbapp.aeroshrink.bridge.CompressionErrorCode
import com.tbapp.aeroshrink.bridge.CompressionPreset
import com.tbapp.aeroshrink.bridge.CompressionRequest
import com.tbapp.aeroshrink.bridge.CompressionStatus
import com.tbapp.aeroshrink.bridge.MediaType
import com.tbapp.aeroshrink.bridge.OutputFormat
import com.tbapp.aeroshrink.engine.common.DiskSpaceProvider
import com.tbapp.aeroshrink.engine.common.StorageGuard
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import kotlin.math.max
import kotlin.math.roundToInt

class PerceptualImageCompressorTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    /**
     * Deterministic encoder abstraction for JVM unit testing (never uses ShadowBitmap.compress()).
     */
    private class DeterministicImageFrameEncoder(
        private val width: Int = 4000,
        private val height: Int = 3000,
        private val hasAlpha: Boolean = false,
        private val bytesPerPixelScale: Double = 0.05,
        private val probeFails: Boolean = false,
    ) : ImageFrameEncoder {
        var encodeCalls = 0
            private set
        var lastEncodedWidth = 0
            private set
        var lastEncodedHeight = 0
            private set
        var lastQuality = 0
            private set

        override fun probeSource(sourceFile: File): ImageSourceProbe? {
            if (probeFails) return null
            return ImageSourceProbe(
                width = width,
                height = height,
                hasAlpha = hasAlpha,
                isJpegWithIcc = false,
                jpegIccChunks = emptyList(),
            )
        }

        override fun encodeToFile(
            sourceFile: File,
            destFile: File,
            probe: ImageSourceProbe,
            targetFormat: EncodedImageFormat,
            maxLongEdgePx: Int?,
            quality: Int,
            stripPrivacyMetadata: Boolean,
        ): EncodedImageAttempt? {
            encodeCalls += 1
            val (outW, outH) = AndroidImageFrameEncoder.computeTargetDimensions(
                srcWidth = probe.width,
                srcHeight = probe.height,
                maxLongEdgePx = maxLongEdgePx,
            )
            lastEncodedWidth = outW
            lastEncodedHeight = outH
            lastQuality = quality
            // Realistic deterministic byte sizing proportional to pixel count * quality + simulated metadata bytes
            val metadataOverhead = if (stripPrivacyMetadata) 128 else 2048
            val payloadBytes = max(
                256,
                (outW.toDouble() * outH.toDouble() * bytesPerPixelScale * (quality / 100.0)).roundToInt(),
            )
            destFile.writeBytes(ByteArray(payloadBytes + metadataOverhead))
            return EncodedImageAttempt(
                width = outW,
                height = outH,
                sizeBytes = destFile.length(),
                pixelsAlreadyOriented = true,
            )
        }

        override fun validateOutputImage(outputFile: File): Boolean {
            return outputFile.exists() && outputFile.length() > 0L
        }
    }

    @Test
    fun targetSize_100KB_landsInsideWindowWithZeroLeftoverTrials() {
        val guard = StorageGuard(
            workParentDir = tempFolder.root,
            diskSpaceProvider = DiskSpaceProvider { 100_000_000L },
            minimumFloorBytes = 0L,
        )
        val inputFile = File(tempFolder.root, "48mp_source.jpg").apply {
            writeBytes(ByteArray(1_500_000))
        }
        val encoder = DeterministicImageFrameEncoder(
            width = 4000,
            height = 3000,
            bytesPerPixelScale = 0.015, // 12MP -> ~65KB..167KB across Q=35..92 (converges in Phase A)
        )
        val compressor = PerceptualImageCompressor(guard, encoder)

        val result = compressor.compress(
            request = CompressionRequest(
                taskId = "t_100kb",
                inputPath = inputFile.absolutePath,
                mediaType = MediaType.IMAGE,
                preset = CompressionPreset.TARGET_SIZE,
                outputFormat = OutputFormat.JPEG,
                stripPrivacyMetadata = false,
                targetSizeBytes = 100 * 1024L,
                muteAudio = false,
            ),
            originalSizeBytes = inputFile.length(),
            isCancelled = { false },
            onProgress = {},
        )

        assertEquals(CompressionStatus.SUCCESS, result.status)
        assertEquals(CompressionErrorCode.NONE, result.errorCode)
        assertTrue(
            "Expected compressedSizeBytes in [${85 * 1024}..${100 * 1024}], got ${result.compressedSizeBytes} after ${encoder.encodeCalls} calls",
            result.compressedSizeBytes in (85 * 1024L)..(100 * 1024L),
        )
        assertTrue(encoder.encodeCalls <= PerceptualImageCompressor.MAX_QUALITY_SEARCH_ITERS)
        assertEquals("image/jpeg", result.outputMimeType)

        // Only the 1 winning output file may remain inside task directory
        val taskDir = File(guard.workDirectory, "t_100kb")
        assertEquals(1, taskDir.listFiles()?.size ?: 0)
        assertEquals(result.outputTempPath, taskDir.listFiles()!!.first().absolutePath)

        // Phase B downscale + polish when Q=35 at full 12MP still exceeds 100 KB
        val heavyEncoder = DeterministicImageFrameEncoder(
            width = 4000,
            height = 3000,
            bytesPerPixelScale = 0.05,
        )
        val heavyCompressor = PerceptualImageCompressor(guard, heavyEncoder)
        val heavyResult = heavyCompressor.compress(
            request = CompressionRequest(
                taskId = "t_100kb_downscale",
                inputPath = inputFile.absolutePath,
                mediaType = MediaType.IMAGE,
                preset = CompressionPreset.TARGET_SIZE,
                outputFormat = OutputFormat.JPEG,
                stripPrivacyMetadata = false,
                targetSizeBytes = 100 * 1024L,
                muteAudio = false,
            ),
            originalSizeBytes = inputFile.length(),
            isCancelled = { false },
            onProgress = {},
        )
        assertEquals(CompressionStatus.SUCCESS, heavyResult.status)
        assertTrue(
            "Expected downscaled compressedSizeBytes in [${85 * 1024}..${100 * 1024}], got ${heavyResult.compressedSizeBytes}",
            heavyResult.compressedSizeBytes in (85 * 1024L)..(100 * 1024L),
        )
        val downscaleDir = File(guard.workDirectory, "t_100kb_downscale")
        assertEquals(1, downscaleDir.listFiles()?.size ?: 0)
    }

    @Test
    fun targetSize_validatesInvalidTargetAlreadyUnderCapAndImpossibleCap() {
        val guard = StorageGuard(
            workParentDir = tempFolder.root,
            diskSpaceProvider = DiskSpaceProvider { 10_000_000L },
            minimumFloorBytes = 0L,
        )
        val inputFile = File(tempFolder.root, "small.jpg").apply {
            writeBytes(ByteArray(50_000))
        }
        val compressor = PerceptualImageCompressor(guard, DeterministicImageFrameEncoder())

        // null or <= 0 target -> CORRUPTED_INPUT
        val invalidRes = compressor.compress(
            request = CompressionRequest(
                taskId = "t_bad_target",
                inputPath = inputFile.absolutePath,
                mediaType = MediaType.IMAGE,
                preset = CompressionPreset.TARGET_SIZE,
                outputFormat = OutputFormat.JPEG,
                stripPrivacyMetadata = false,
                targetSizeBytes = 0L,
                muteAudio = false,
            ),
            originalSizeBytes = inputFile.length(),
            isCancelled = { false },
            onProgress = {},
        )
        assertEquals(CompressionStatus.FAILED, invalidRes.status)
        assertEquals(CompressionErrorCode.CORRUPTED_INPUT, invalidRes.errorCode)

        // original <= target && !stripPrivacyMetadata -> SKIPPED_NO_GAIN
        val alreadySmallRes = compressor.compress(
            request = CompressionRequest(
                taskId = "t_already_small",
                inputPath = inputFile.absolutePath,
                mediaType = MediaType.IMAGE,
                preset = CompressionPreset.TARGET_SIZE,
                outputFormat = OutputFormat.JPEG,
                stripPrivacyMetadata = false,
                targetSizeBytes = 100_000L,
                muteAudio = false,
            ),
            originalSizeBytes = inputFile.length(),
            isCancelled = { false },
            onProgress = {},
        )
        assertEquals(CompressionStatus.SKIPPED_NO_GAIN, alreadySmallRes.status)
        assertNull(alreadySmallRes.outputTempPath)

        // Impossibly tiny target (100 bytes) -> OUTPUT_VALIDATION_FAILED with 0 leftover files
        val tinyCapRes = compressor.compress(
            request = CompressionRequest(
                taskId = "t_impossible",
                inputPath = inputFile.absolutePath,
                mediaType = MediaType.IMAGE,
                preset = CompressionPreset.TARGET_SIZE,
                outputFormat = OutputFormat.JPEG,
                stripPrivacyMetadata = false,
                targetSizeBytes = 100L,
                muteAudio = false,
            ),
            originalSizeBytes = inputFile.length(),
            isCancelled = { false },
            onProgress = {},
        )
        assertEquals(CompressionStatus.FAILED, tinyCapRes.status)
        assertEquals(CompressionErrorCode.OUTPUT_VALIDATION_FAILED, tinyCapRes.errorCode)
        assertFalse(File(guard.workDirectory, "t_impossible").exists())
    }

    @Test
    fun smartSkip_triggersWhenSavingsBelowTenPercentAndCleansTempFile() {
        val guard = StorageGuard(
            workParentDir = tempFolder.root,
            diskSpaceProvider = DiskSpaceProvider { 50_000_000L },
            minimumFloorBytes = 0L,
        )
        val inputFile = File(tempFolder.root, "already_compressed.jpg").apply {
            writeBytes(ByteArray(100_000))
        }
        // Encoder yields ~95 KB (< 10% savings over 100 KB)
        val encoder = DeterministicImageFrameEncoder(
            width = 1000,
            height = 1000,
            bytesPerPixelScale = 0.116,
        )
        val compressor = PerceptualImageCompressor(guard, encoder)

        val result = compressor.compress(
            request = CompressionRequest(
                taskId = "t_smart_skip",
                inputPath = inputFile.absolutePath,
                mediaType = MediaType.IMAGE,
                preset = CompressionPreset.MAX_CLARITY,
                outputFormat = OutputFormat.AUTO_OPTIMAL,
                stripPrivacyMetadata = false,
                muteAudio = false,
            ),
            originalSizeBytes = inputFile.length(),
            isCancelled = { false },
            onProgress = {},
        )

        assertEquals(CompressionStatus.SKIPPED_NO_GAIN, result.status)
        assertNull(result.outputTempPath)
        assertFalse(File(guard.workDirectory, "t_smart_skip").exists())
    }

    @Test
    fun unsupportedOutputFormats_and_corruptedInput_failCleanlyWithoutFallbackOrLeaks() {
        val guard = StorageGuard(
            workParentDir = tempFolder.root,
            diskSpaceProvider = DiskSpaceProvider { 50_000_000L },
            minimumFloorBytes = 0L,
        )
        val inputFile = File(tempFolder.root, "img.jpg").apply { writeBytes(ByteArray(10_000)) }

        val compressor = PerceptualImageCompressor(guard, DeterministicImageFrameEncoder())
        for (format in listOf(OutputFormat.HEIC, OutputFormat.HEVC, OutputFormat.H264)) {
            val res = compressor.compress(
                request = CompressionRequest(
                    taskId = "t_fmt_${format.name}",
                    inputPath = inputFile.absolutePath,
                    mediaType = MediaType.IMAGE,
                    preset = CompressionPreset.SMART_BALANCE,
                    outputFormat = format,
                    stripPrivacyMetadata = false,
                    muteAudio = false,
                ),
                originalSizeBytes = inputFile.length(),
                isCancelled = { false },
                onProgress = {},
            )
            assertEquals(CompressionStatus.FAILED, res.status)
            assertEquals(CompressionErrorCode.UNSUPPORTED_CODEC, res.errorCode)
            assertFalse(File(guard.workDirectory, "t_fmt_${format.name}").exists())
        }

        // Corrupted input -> CORRUPTED_INPUT and 0 temp leaks
        val corruptCompressor = PerceptualImageCompressor(guard, DeterministicImageFrameEncoder(probeFails = true))
        val corruptRes = corruptCompressor.compress(
            request = CompressionRequest(
                taskId = "t_corrupt",
                inputPath = inputFile.absolutePath,
                mediaType = MediaType.IMAGE,
                preset = CompressionPreset.SMART_BALANCE,
                outputFormat = OutputFormat.AUTO_OPTIMAL,
                stripPrivacyMetadata = false,
                muteAudio = false,
            ),
            originalSizeBytes = inputFile.length(),
            isCancelled = { false },
            onProgress = {},
        )
        assertEquals(CompressionStatus.FAILED, corruptRes.status)
        assertEquals(CompressionErrorCode.CORRUPTED_INPUT, corruptRes.errorCode)
        assertFalse(File(guard.workDirectory, "t_corrupt").exists())
    }

    @Test
    fun extractStillOnly_onPlainStaticImageWithoutPrivacyStrip_returnsSkippedNoGain() {
        val guard = StorageGuard(
            workParentDir = tempFolder.root,
            diskSpaceProvider = DiskSpaceProvider { 50_000_000L },
            minimumFloorBytes = 0L,
        )
        val plainStatic = File(tempFolder.root, "plain.jpg").apply { writeBytes(ByteArray(5_000)) }
        val encoder = DeterministicImageFrameEncoder()
        val compressor = PerceptualImageCompressor(guard, encoder)

        val res = compressor.compress(
            request = CompressionRequest(
                taskId = "t_static_extract",
                inputPath = plainStatic.absolutePath,
                mediaType = MediaType.MOTION_PHOTO,
                preset = CompressionPreset.EXTRACT_STILL_ONLY,
                outputFormat = OutputFormat.AUTO_OPTIMAL,
                stripPrivacyMetadata = false,
                muteAudio = false,
            ),
            originalSizeBytes = plainStatic.length(),
            isCancelled = { false },
            onProgress = {},
        )

        assertEquals(CompressionStatus.SKIPPED_NO_GAIN, res.status)
        assertNull(res.outputTempPath)
        assertEquals(0, encoder.encodeCalls)
    }

    @Test
    fun autoOptimal_selectsWebpForAlphaAndJpegForOpaque() {
        val guard = StorageGuard(
            workParentDir = tempFolder.root,
            diskSpaceProvider = DiskSpaceProvider { 100_000_000L },
            minimumFloorBytes = 0L,
        )
        val input = File(tempFolder.root, "src.png").apply { writeBytes(ByteArray(2_000_000)) }

        val alphaRes = PerceptualImageCompressor(
            guard,
            DeterministicImageFrameEncoder(hasAlpha = true),
        ).compress(
            request = CompressionRequest(
                taskId = "t_alpha",
                inputPath = input.absolutePath,
                mediaType = MediaType.IMAGE,
                preset = CompressionPreset.SMART_BALANCE,
                outputFormat = OutputFormat.AUTO_OPTIMAL,
                stripPrivacyMetadata = true,
                muteAudio = false,
            ),
            originalSizeBytes = input.length(),
            isCancelled = { false },
            onProgress = {},
        )
        assertEquals(CompressionStatus.SUCCESS, alphaRes.status)
        assertEquals("image/webp", alphaRes.outputMimeType)
        assertTrue(alphaRes.outputTempPath!!.endsWith(".webp"))

        val opaqueRes = PerceptualImageCompressor(
            guard,
            DeterministicImageFrameEncoder(hasAlpha = false),
        ).compress(
            request = CompressionRequest(
                taskId = "t_opaque",
                inputPath = input.absolutePath,
                mediaType = MediaType.IMAGE,
                preset = CompressionPreset.SMART_BALANCE,
                outputFormat = OutputFormat.AUTO_OPTIMAL,
                stripPrivacyMetadata = true,
                muteAudio = false,
            ),
            originalSizeBytes = input.length(),
            isCancelled = { false },
            onProgress = {},
        )
        assertEquals(CompressionStatus.SUCCESS, opaqueRes.status)
        assertEquals("image/jpeg", opaqueRes.outputMimeType)
        assertTrue(opaqueRes.outputTempPath!!.endsWith(".jpg"))
    }

    @Test
    fun extractStillOnly_withUnsupportedFormatHeic_failsBeforeMotionShortcut() {
        val guard = StorageGuard(
            workParentDir = tempFolder.root,
            diskSpaceProvider = DiskSpaceProvider { 100_000_000L },
            minimumFloorBytes = 0L,
        )
        val motion = File(tempFolder.root, "motion.jpg").apply { writeBytes(ByteArray(10_000)) }
        val res = PerceptualImageCompressor(guard, DeterministicImageFrameEncoder()).compress(
            request = CompressionRequest(
                taskId = "t_extract_heic",
                inputPath = motion.absolutePath,
                mediaType = MediaType.MOTION_PHOTO,
                preset = CompressionPreset.EXTRACT_STILL_ONLY,
                outputFormat = OutputFormat.HEIC,
                stripPrivacyMetadata = false,
                muteAudio = false,
            ),
            originalSizeBytes = motion.length(),
            isCancelled = { false },
            onProgress = {},
        )
        assertEquals(CompressionStatus.FAILED, res.status)
        assertEquals(CompressionErrorCode.UNSUPPORTED_CODEC, res.errorCode)
    }

    @Test
    fun targetSize_imageJustAbove320px_reachesLowerQualityAt320FloorInsteadOfBreakingEarly() {
        val guard = StorageGuard(
            workParentDir = tempFolder.root,
            diskSpaceProvider = DiskSpaceProvider { 50_000_000L },
            minimumFloorBytes = 0L,
        )
        val input = File(tempFolder.root, "small_above_floor.jpg").apply { writeBytes(ByteArray(12_000)) }
        val encoder = DeterministicImageFrameEncoder(
            width = 350,
            height = 280,
            bytesPerPixelScale = 0.12,
        )
        val res = PerceptualImageCompressor(guard, encoder).compress(
            request = CompressionRequest(
                taskId = "t_floor_320",
                inputPath = input.absolutePath,
                mediaType = MediaType.IMAGE,
                preset = CompressionPreset.TARGET_SIZE,
                outputFormat = OutputFormat.JPEG,
                stripPrivacyMetadata = true,
                targetSizeBytes = 4_000L,
                muteAudio = false,
            ),
            originalSizeBytes = input.length(),
            isCancelled = { false },
            onProgress = {},
        )
        assertEquals(CompressionStatus.SUCCESS, res.status)
        assertEquals(320, encoder.lastEncodedWidth)
        assertEquals(256, encoder.lastEncodedHeight)
        assertEquals(35, encoder.lastQuality)
        assertTrue(res.compressedSizeBytes <= 4_000L)
    }

    @Test
    fun targetSize_midLoopCancellation_returnsCancelledWithZeroLeakedTempFiles() {
        val guard = StorageGuard(
            workParentDir = tempFolder.root,
            diskSpaceProvider = DiskSpaceProvider { 100_000_000L },
            minimumFloorBytes = 0L,
        )
        val input = File(tempFolder.root, "cancel_mid_loop.jpg").apply { writeBytes(ByteArray(4_000_000)) }
        val encoder = DeterministicImageFrameEncoder(width = 4000, height = 3000, bytesPerPixelScale = 0.05)

        val res = PerceptualImageCompressor(guard, encoder).compress(
            request = CompressionRequest(
                taskId = "t_cancel_mid",
                inputPath = input.absolutePath,
                mediaType = MediaType.IMAGE,
                preset = CompressionPreset.TARGET_SIZE,
                outputFormat = OutputFormat.JPEG,
                stripPrivacyMetadata = true,
                targetSizeBytes = 100 * 1024L,
                muteAudio = false,
            ),
            originalSizeBytes = input.length(),
            isCancelled = { encoder.encodeCalls >= 2 },
            onProgress = {},
        )
        assertEquals(CompressionStatus.CANCELLED, res.status)
        assertNull(res.outputTempPath)
        assertFalse(File(guard.workDirectory, "t_cancel_mid").exists())
    }
}
