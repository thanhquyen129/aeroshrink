package com.tbapp.aeroshrink.share

import androidx.exifinterface.media.ExifInterface
import com.tbapp.aeroshrink.engine.metadata.MetadataHandler
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.File

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class SharePipelinePrivacyTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    @Test
    fun skippedNoGainPrivacyRewrite_stripsGpsAndPreservesOrientation() {
        val source = File(tempFolder.root, "staged.jpg").apply {
            writeBytes(minimalJpeg())
        }
        ExifInterface(source.absolutePath).apply {
            setAttribute(ExifInterface.TAG_MAKE, "OEM")
            setAttribute(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_ROTATE_90.toString())
            setLatLong(16.0, 108.0)
            saveAttributes()
        }
        val out = File(tempFolder.root, "share_out.jpg")
        assertTrue(MetadataHandler.rewriteFileWithPrivacyApplied(source, out))
        val exif = ExifInterface(out.absolutePath)
        assertNull(exif.latLong)
        assertNull(exif.getAttribute(ExifInterface.TAG_MAKE))
        assertEquals(
            ExifInterface.ORIENTATION_ROTATE_90.toString(),
            exif.getAttribute(ExifInterface.TAG_ORIENTATION),
        )
        assertTrue(MetadataHandler.isImagePrivacyStripped(out))
    }

    @Test
    fun sharePipelineSource_hasZeroMediaStoreGalleryInsertSurface() {
        // Architectural invariant: SharePipeline must never touch MediaStore inserts.
        val candidates = listOf(
            File("src/main/kotlin/com/tbapp/aeroshrink/share/SharePipeline.kt"),
            File("android/app/src/main/kotlin/com/tbapp/aeroshrink/share/SharePipeline.kt"),
            File("../src/main/kotlin/com/tbapp/aeroshrink/share/SharePipeline.kt"),
            File("f:/code/aeroshrink/android/app/src/main/kotlin/com/tbapp/aeroshrink/share/SharePipeline.kt"),
        )
        val pipelineFile = candidates.firstOrNull { it.isFile }
        assertTrue("SharePipeline.kt must exist for audit", pipelineFile != null && pipelineFile.isFile)
        val text = pipelineFile!!.readText()
        assertFalse(text.contains("MediaStore"))
        assertFalse(text.contains("contentResolver.insert"))
        assertFalse(text.contains("AndroidGalleryCommitter"))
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
