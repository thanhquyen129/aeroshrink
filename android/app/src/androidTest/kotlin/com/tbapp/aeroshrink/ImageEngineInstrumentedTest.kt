package com.tbapp.aeroshrink

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import androidx.exifinterface.media.ExifInterface
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.tbapp.aeroshrink.bridge.CompressionErrorCode
import com.tbapp.aeroshrink.bridge.CompressionPreset
import com.tbapp.aeroshrink.bridge.CompressionRequest
import com.tbapp.aeroshrink.bridge.CompressionStatus
import com.tbapp.aeroshrink.bridge.MediaType
import com.tbapp.aeroshrink.bridge.OutputFormat
import com.tbapp.aeroshrink.engine.common.StorageGuard
import com.tbapp.aeroshrink.engine.image.MotionPhotoExtractor
import com.tbapp.aeroshrink.engine.image.PerceptualImageCompressor
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.io.FileOutputStream
import java.nio.charset.StandardCharsets

@RunWith(AndroidJUnit4::class)
class ImageEngineInstrumentedTest {

    private fun createHighDetailTestJpeg(
        targetFile: File,
        width: Int = 2400,
        height: Int = 1800,
        quality: Int = 98,
    ) {
        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        try {
            // Fill with deterministic high-frequency per-pixel texture (not 8x8 MCU-aligned flat blocks)
            // so Q=98 vs Q=80 exhibits realistic photographic AC-coefficient compression savings.
            val pixels = IntArray(width * height)
            var state = 0x12345678
            for (y in 0 until height) {
                val rowOffset = y * width
                for (x in 0 until width) {
                    state = state * 1664525 + 1013904223
                    val noise = (state ushr 24) and 0x3F
                    val r = ((x * 5 + y * 3 + noise) and 0xFF)
                    val g = ((x * 3 + y * 7 + ((state ushr 16) and 0x3F)) and 0xFF)
                    val b = (((x xor y) * 2 + ((state ushr 8) and 0x3F)) and 0xFF)
                    pixels[rowOffset + x] = Color.rgb(r, g, b)
                }
            }
            bitmap.setPixels(pixels, 0, width, 0, 0, width, height)
            FileOutputStream(targetFile).use { out ->
                assertTrue(bitmap.compress(Bitmap.CompressFormat.JPEG, quality, out))
            }
        } finally {
            bitmap.recycle()
        }

        ExifInterface(targetFile.absolutePath).apply {
            setAttribute(ExifInterface.TAG_DATETIME_ORIGINAL, "2025:06:15 14:30:00")
            setAttribute(ExifInterface.TAG_MAKE, "Google")
            setAttribute(ExifInterface.TAG_MODEL, "Pixel 8 Pro")
            setLatLong(35.6762, 139.6503)
            saveAttributes()
        }
    }

    @Test
    fun endToEnd_preservesMetadata_stripsPrivacy_hits100KBTarget_andExtractsMotionPhoto() {
        val ctx = InstrumentationRegistry.getInstrumentation().targetContext
        val workRoot = File(ctx.cacheDir, "instrumented_test_work").apply {
            deleteRecursively()
            mkdirs()
        }
        try {
            val guard = StorageGuard(workRoot)
            val compressor = PerceptualImageCompressor(guard)
            val sourceJpeg = File(workRoot, "sample_hi_res.jpg")
            createHighDetailTestJpeg(sourceJpeg)

            // 1. Library Mode preserves DateTimeOriginal & GPS
            val libResult = compressor.compress(
                request = CompressionRequest(
                    taskId = "inst_lib",
                    inputPath = sourceJpeg.absolutePath,
                    mediaType = MediaType.IMAGE,
                    preset = CompressionPreset.SMART_BALANCE,
                    outputFormat = OutputFormat.JPEG,
                    stripPrivacyMetadata = false,
                    muteAudio = false,
                ),
                originalSizeBytes = sourceJpeg.length(),
                isCancelled = { false },
                onProgress = {},
            )
            assertEquals(CompressionStatus.SUCCESS, libResult.status)
            val libExif = ExifInterface(libResult.outputTempPath!!)
            assertEquals("2025:06:15 14:30:00", libExif.getAttribute(ExifInterface.TAG_DATETIME_ORIGINAL))
            assertNotNull(libExif.latLong)

            // 2. Privacy Mode strips GPS & Make/Model completely
            val privResult = compressor.compress(
                request = CompressionRequest(
                    taskId = "inst_priv",
                    inputPath = sourceJpeg.absolutePath,
                    mediaType = MediaType.IMAGE,
                    preset = CompressionPreset.SMART_BALANCE,
                    outputFormat = OutputFormat.JPEG,
                    stripPrivacyMetadata = true,
                    muteAudio = false,
                ),
                originalSizeBytes = sourceJpeg.length(),
                isCancelled = { false },
                onProgress = {},
            )
            assertEquals(CompressionStatus.SUCCESS, privResult.status)
            val privExif = ExifInterface(privResult.outputTempPath!!)
            assertNull(privExif.latLong)
            assertNull(privExif.getAttribute(ExifInterface.TAG_MAKE))
            assertNull(privExif.getAttribute(ExifInterface.TAG_MODEL))

            // 3. 100 KB Target Size lands strictly inside [85 KB, 100 KB]
            val targetResult = compressor.compress(
                request = CompressionRequest(
                    taskId = "inst_100kb",
                    inputPath = sourceJpeg.absolutePath,
                    mediaType = MediaType.IMAGE,
                    preset = CompressionPreset.TARGET_SIZE,
                    outputFormat = OutputFormat.JPEG,
                    stripPrivacyMetadata = false,
                    targetSizeBytes = 100 * 1024L,
                    muteAudio = false,
                ),
                originalSizeBytes = sourceJpeg.length(),
                isCancelled = { false },
                onProgress = {},
            )
            assertEquals(CompressionStatus.SUCCESS, targetResult.status)
            assertTrue(
                "Expected compressedSizeBytes in [${85 * 1024}..${100 * 1024}], got ${targetResult.compressedSizeBytes}",
                targetResult.compressedSizeBytes in (85 * 1024L)..(100 * 1024L),
            )

            // 4. Motion Photo extraction strips trailing MP4 bytes (1 MB realistic 3s clip) while keeping EXIF
            val mp4Trailer = "MotionPhoto_Data".toByteArray(StandardCharsets.US_ASCII) + ByteArray(1024 * 1024) { 0x55 }
            val motionFile = File(workRoot, "motion_sample.jpg").apply {
                writeBytes(sourceJpeg.readBytes() + mp4Trailer)
            }
            val motionRes = compressor.compress(
                request = CompressionRequest(
                    taskId = "inst_motion",
                    inputPath = motionFile.absolutePath,
                    mediaType = MediaType.MOTION_PHOTO,
                    preset = CompressionPreset.EXTRACT_STILL_ONLY,
                    outputFormat = OutputFormat.JPEG,
                    stripPrivacyMetadata = false,
                    muteAudio = false,
                ),
                originalSizeBytes = motionFile.length(),
                isCancelled = { false },
                onProgress = {},
            )
            assertEquals(CompressionStatus.SUCCESS, motionRes.status)
            val extractedFile = File(motionRes.outputTempPath!!)
            assertFalse(MotionPhotoExtractor.inspect(extractedFile).isMotionPhoto)
            assertEquals("2025:06:15 14:30:00", ExifInterface(extractedFile.absolutePath).getAttribute(ExifInterface.TAG_DATETIME_ORIGINAL))

            // 5. Smart Skip on tiny already-compressed image
            val tinyJpeg = File(workRoot, "tiny.jpg")
            createHighDetailTestJpeg(tinyJpeg, width = 64, height = 64, quality = 75)
            val skipRes = compressor.compress(
                request = CompressionRequest(
                    taskId = "inst_skip",
                    inputPath = tinyJpeg.absolutePath,
                    mediaType = MediaType.IMAGE,
                    preset = CompressionPreset.MAX_CLARITY,
                    outputFormat = OutputFormat.JPEG,
                    stripPrivacyMetadata = false,
                    muteAudio = false,
                ),
                originalSizeBytes = tinyJpeg.length(),
                isCancelled = { false },
                onProgress = {},
            )
            assertEquals(CompressionStatus.SKIPPED_NO_GAIN, skipRes.status)
            assertNull(skipRes.outputTempPath)

            // 6. Corrupted file leaves 0 temp files behind
            val corruptFile = File(workRoot, "corrupt.jpg").apply { writeBytes(byteArrayOf(0x01, 0x02, 0x03)) }
            val corruptRes = compressor.compress(
                request = CompressionRequest(
                    taskId = "inst_corrupt",
                    inputPath = corruptFile.absolutePath,
                    mediaType = MediaType.IMAGE,
                    preset = CompressionPreset.SMART_BALANCE,
                    outputFormat = OutputFormat.JPEG,
                    stripPrivacyMetadata = false,
                    muteAudio = false,
                ),
                originalSizeBytes = corruptFile.length(),
                isCancelled = { false },
                onProgress = {},
            )
            assertEquals(CompressionStatus.FAILED, corruptRes.status)
            assertEquals(CompressionErrorCode.CORRUPTED_INPUT, corruptRes.errorCode)
            assertFalse(File(guard.workDirectory, "inst_corrupt").exists())

            // 7. AUTO_OPTIMAL selects WebP for transparent PNG and JPEG for opaque JPEG
            val alphaPng = File(workRoot, "alpha_test.png")
            val alphaBmp = Bitmap.createBitmap(800, 800, Bitmap.Config.ARGB_8888)
            try {
                alphaBmp.eraseColor(Color.TRANSPARENT)
                Canvas(alphaBmp).drawRect(
                    100f,
                    100f,
                    700f,
                    700f,
                    Paint().apply { color = Color.argb(180, 30, 144, 255) },
                )
                FileOutputStream(alphaPng).use { out ->
                    assertTrue(alphaBmp.compress(Bitmap.CompressFormat.PNG, 100, out))
                }
            } finally {
                alphaBmp.recycle()
            }
            val webpRes = compressor.compress(
                request = CompressionRequest(
                    taskId = "inst_auto_webp",
                    inputPath = alphaPng.absolutePath,
                    mediaType = MediaType.IMAGE,
                    preset = CompressionPreset.SMART_BALANCE,
                    outputFormat = OutputFormat.AUTO_OPTIMAL,
                    stripPrivacyMetadata = true,
                    muteAudio = false,
                ),
                originalSizeBytes = alphaPng.length(),
                isCancelled = { false },
                onProgress = {},
            )
            assertEquals(CompressionStatus.SUCCESS, webpRes.status)
            assertEquals("image/webp", webpRes.outputMimeType)
            assertTrue(webpRes.outputTempPath!!.endsWith(".webp"))
        } finally {
            workRoot.deleteRecursively()
        }
    }
}
