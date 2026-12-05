package com.tbapp.aeroshrink.engine.image

import androidx.exifinterface.media.ExifInterface
import com.tbapp.aeroshrink.bridge.CompressionPreset
import com.tbapp.aeroshrink.bridge.CompressionRequest
import com.tbapp.aeroshrink.bridge.CompressionStatus
import com.tbapp.aeroshrink.bridge.MediaType
import com.tbapp.aeroshrink.bridge.OutputFormat
import com.tbapp.aeroshrink.engine.common.DiskSpaceProvider
import com.tbapp.aeroshrink.engine.common.StorageGuard
import com.tbapp.aeroshrink.engine.metadata.MetadataHandler
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.File

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class PerceptualImageCompressorPrivacyPassthroughTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    @Test
    fun smartSkip_withPrivacyPassthrough_rewritesWithoutGps() {
        val source = File(tempFolder.root, "source.jpg").apply {
            writeBytes(minimalJpeg())
        }
        ExifInterface(source.absolutePath).apply {
            setAttribute(ExifInterface.TAG_MAKE, "Pixel")
            setAttribute(ExifInterface.TAG_MODEL, "9 Pro")
            setAttribute(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_ROTATE_90.toString())
            setLatLong(10.0, 106.0)
            saveAttributes()
        }

        val guard = StorageGuard(
            workParentDir = tempFolder.root,
            diskSpaceProvider = DiskSpaceProvider { 100_000_000L },
            minimumFloorBytes = 0L,
        )
        val encoder = object : ImageFrameEncoder by AndroidImageFrameEncoder() {
            override fun encodeToFile(
                sourceFile: File,
                destFile: File,
                probe: ImageSourceProbe,
                targetFormat: EncodedImageFormat,
                maxLongEdgePx: Int?,
                quality: Int,
                stripPrivacyMetadata: Boolean,
            ): EncodedImageAttempt? {
                sourceFile.copyTo(destFile, overwrite = true)
                return EncodedImageAttempt(
                    width = probe.width,
                    height = probe.height,
                    sizeBytes = destFile.length(),
                    pixelsAlreadyOriented = false,
                )
            }
        }

        val compressor = PerceptualImageCompressor(guard, encoder)
        val result = compressor.compress(
            request = CompressionRequest(
                taskId = "privacy_passthrough",
                inputPath = source.absolutePath,
                mediaType = MediaType.IMAGE,
                preset = CompressionPreset.SMART_BALANCE,
                outputFormat = OutputFormat.JPEG,
                stripPrivacyMetadata = true,
                muteAudio = false,
            ),
            originalSizeBytes = source.length(),
            isCancelled = { false },
            onProgress = {},
            privacyPassthroughOnNoGain = true,
        )

        assertEquals(CompressionStatus.SUCCESS, result.status)
        assertNotNull(result.outputTempPath)
        val out = File(result.outputTempPath!!)
        val outExif = ExifInterface(out.absolutePath)
        assertNull(outExif.latLong)
        assertNull(outExif.getAttribute(ExifInterface.TAG_MAKE))
        assertEquals(
            ExifInterface.ORIENTATION_ROTATE_90.toString(),
            outExif.getAttribute(ExifInterface.TAG_ORIENTATION),
        )
    }

    @Test
    fun smartSkip_withoutPrivacyPassthrough_returnsSkippedNoGain() {
        val source = File(tempFolder.root, "source2.jpg").apply {
            writeBytes(minimalJpeg())
        }
        val guard = StorageGuard(
            workParentDir = tempFolder.root,
            diskSpaceProvider = DiskSpaceProvider { 100_000_000L },
            minimumFloorBytes = 0L,
        )
        val encoder = object : ImageFrameEncoder by AndroidImageFrameEncoder() {
            override fun encodeToFile(
                sourceFile: File,
                destFile: File,
                probe: ImageSourceProbe,
                targetFormat: EncodedImageFormat,
                maxLongEdgePx: Int?,
                quality: Int,
                stripPrivacyMetadata: Boolean,
            ): EncodedImageAttempt? {
                sourceFile.copyTo(destFile, overwrite = true)
                return EncodedImageAttempt(
                    width = probe.width,
                    height = probe.height,
                    sizeBytes = destFile.length(),
                    pixelsAlreadyOriented = false,
                )
            }
        }
        val result = PerceptualImageCompressor(guard, encoder).compress(
            request = CompressionRequest(
                taskId = "no_passthrough",
                inputPath = source.absolutePath,
                mediaType = MediaType.IMAGE,
                preset = CompressionPreset.SMART_BALANCE,
                outputFormat = OutputFormat.JPEG,
                stripPrivacyMetadata = true,
                muteAudio = false,
            ),
            originalSizeBytes = source.length(),
            isCancelled = { false },
            onProgress = {},
            privacyPassthroughOnNoGain = false,
        )
        assertEquals(CompressionStatus.SKIPPED_NO_GAIN, result.status)
        assertNull(result.outputTempPath)
    }

    private fun minimalJpeg(): ByteArray {
        val ints = intArrayOf(
            0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01, 0x01, 0x01, 0x00, 0x48,
            0x00, 0x48, 0x00, 0x00, 0xFF, 0xDB, 0x00, 0x43, 0x00, 0x03, 0x02, 0x02, 0x03, 0x02, 0x02, 0x03,
            0x03, 0x03, 0x03, 0x04, 0x03, 0x03, 0x04, 0x05, 0x08, 0x05, 0x05, 0x04, 0x04, 0x05, 0x0A, 0x07,
            0x07, 0x06, 0x08, 0x0C, 0x0A, 0x0C, 0x0C, 0x0B, 0x0A, 0x0B, 0x0B, 0x0D, 0x0E, 0x12, 0x10, 0x0D,
            0x0E, 0x11, 0x0E, 0x0B, 0x0B, 0x10, 0x16, 0x10, 0x11, 0x13, 0x14, 0x15, 0x15, 0x15, 0x0C, 0x0F,
            0x17, 0x18, 0x16, 0x14, 0x18, 0x12, 0x14, 0x15, 0x14, 0xFF, 0xC0, 0x00, 0x0B, 0x08, 0x00, 0x01,
            0x00, 0x01, 0x01, 0x01, 0x11, 0x00, 0xFF, 0xC4, 0x00, 0x14, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x09, 0xFF, 0xC4, 0x00, 0x14,
            0x10, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0xFF, 0xDA, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3F, 0x00, 0xD2, 0xCF, 0x20, 0xFF,
            0xD9,
        )
        return ByteArray(ints.size) { ints[it].toByte() }
    }
}