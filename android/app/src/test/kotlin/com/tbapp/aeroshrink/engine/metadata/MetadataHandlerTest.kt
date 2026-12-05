package com.tbapp.aeroshrink.engine.metadata

import androidx.exifinterface.media.ExifInterface
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.charset.StandardCharsets

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class MetadataHandlerTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    @Test
    fun libraryMode_preservesDateTimeOriginalGpsOrientationAndMultiChunkIcc() {
        val iccChunk1 = "ICC_PROFILE\u0000\u0001\u0002CHUNK_ONE".toByteArray(StandardCharsets.US_ASCII)
        val iccChunk2 = "ICC_PROFILE\u0000\u0002\u0002CHUNK_TWO".toByteArray(StandardCharsets.US_ASCII)
        val sourceFile = File(tempFolder.root, "source.jpg").apply {
            writeBytes(injectApp2ChunksIntoJpeg(minimalValid1x1Jpeg(), listOf(iccChunk1, iccChunk2)))
        }
        ExifInterface(sourceFile.absolutePath).apply {
            setAttribute(ExifInterface.TAG_DATETIME_ORIGINAL, "2025:06:15 14:30:00")
            setAttribute(ExifInterface.TAG_DATETIME_DIGITIZED, "2025:06:15 14:30:00")
            setAttribute(ExifInterface.TAG_MAKE, "Google")
            setAttribute(ExifInterface.TAG_MODEL, "Pixel 8 Pro")
            setAttribute(ExifInterface.TAG_LENS_MODEL, "Pixel Main 24mm")
            setAttribute(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_ROTATE_90.toString())
            setLatLong(35.6762, 139.6503)
            setAltitude(42.5)
            saveAttributes()
        }

        val iccChunks = MetadataHandler.extractJpegIccProfileChunks(sourceFile)
        assertEquals(2, iccChunks.size)

        // Case A: ImageDecoder (pixelsAlreadyOriented = true) -> Orientation normalized to 1, GPS & DateTimeOriginal preserved
        val destOriented = File(tempFolder.root, "dest_oriented.jpg").apply {
            writeBytes(minimalValid1x1Jpeg())
        }
        MetadataHandler.applyMetadata(
            sourceFile = sourceFile,
            destFile = destOriented,
            stripPrivacyMetadata = false,
            pixelsAlreadyOriented = true,
            cachedJpegIccChunks = iccChunks,
        )

        val exifOriented = ExifInterface(destOriented.absolutePath)
        assertEquals("2025:06:15 14:30:00", exifOriented.getAttribute(ExifInterface.TAG_DATETIME_ORIGINAL))
        assertEquals("Google", exifOriented.getAttribute(ExifInterface.TAG_MAKE))
        assertEquals("Pixel 8 Pro", exifOriented.getAttribute(ExifInterface.TAG_MODEL))
        assertEquals(ExifInterface.ORIENTATION_NORMAL.toString(), exifOriented.getAttribute(ExifInterface.TAG_ORIENTATION))
        val latLong = exifOriented.latLong!!
        assertEquals(35.6762, latLong[0], 0.001)
        assertEquals(139.6503, latLong[1], 0.001)

        val destIcc = MetadataHandler.extractJpegIccProfileChunks(destOriented)
        assertEquals(2, destIcc.size)
        assertArrayEquals(iccChunk1, destIcc[0])
        assertArrayEquals(iccChunk2, destIcc[1])

        // Case B: BitmapFactory API 26-27 (pixelsAlreadyOriented = false) -> preserves ORIENTATION_ROTATE_90
        val destRaw = File(tempFolder.root, "dest_raw.jpg").apply {
            writeBytes(minimalValid1x1Jpeg())
        }
        MetadataHandler.applyMetadata(
            sourceFile = sourceFile,
            destFile = destRaw,
            stripPrivacyMetadata = false,
            pixelsAlreadyOriented = false,
            cachedJpegIccChunks = iccChunks,
        )
        val exifRaw = ExifInterface(destRaw.absolutePath)
        assertEquals(ExifInterface.ORIENTATION_ROTATE_90.toString(), exifRaw.getAttribute(ExifInterface.TAG_ORIENTATION))
    }

    @Test
    fun privacyMode_erasesGpsAndCameraTagsWhileKeepingOrientationAndIcc() {
        val iccChunk = "ICC_PROFILE\u0000\u0001\u0001P3_PROFILE".toByteArray(StandardCharsets.US_ASCII)
        val sourceFile = File(tempFolder.root, "src_private.jpg").apply {
            writeBytes(injectApp2ChunksIntoJpeg(minimalValid1x1Jpeg(), listOf(iccChunk)))
        }
        ExifInterface(sourceFile.absolutePath).apply {
            setAttribute(ExifInterface.TAG_DATETIME_ORIGINAL, "2025:06:15 14:30:00")
            setAttribute(ExifInterface.TAG_MAKE, "Apple")
            setAttribute(ExifInterface.TAG_MODEL, "iPhone 15 Pro")
            setAttribute(ExifInterface.TAG_LENS_MODEL, "Main Camera")
            setAttribute(ExifInterface.TAG_SOFTWARE, "iOS 17.5")
            setAttribute(ExifInterface.TAG_USER_COMMENT, "Secret Location Note")
            setAttribute(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_ROTATE_180.toString())
            setLatLong(10.7769, 106.7009)
            saveAttributes()
        }

        val xmpPayload = ("http://ns.adobe.com/xap/1.0/\u0000" +
            "<x:xmpmeta><rdf:RDF><rdf:Description exif:GPSLatitude=\"35,40.5N\"/></rdf:RDF></x:xmpmeta>")
            .toByteArray(StandardCharsets.UTF_8)
        val extXmpPayload = ("http://ns.adobe.com/xmp/extension/\u0000" +
            "0123456789ABCDEF0123456789ABCDEFEXTENDED_XMP_SECRET")
            .toByteArray(StandardCharsets.UTF_8)
        val app13Payload = "Photoshop 3.0\u0000IPTC_SECRET_AUTHOR".toByteArray(StandardCharsets.US_ASCII)
        val comPayload = "CameraOwnerSecretComment".toByteArray(StandardCharsets.US_ASCII)

        val destFile = File(tempFolder.root, "dest_stripped.jpg").apply {
            // Simulate pre-existing EXIF + XMP + Extended XMP + IPTC APP13 + COM on destination
            val withApp1AndPrivacySegments = injectSegmentsIntoJpeg(
                baseJpeg = sourceFile.readBytes(),
                segments = listOf(
                    0xE1 to xmpPayload,
                    0xE1 to extXmpPayload,
                    0xED to app13Payload,
                    0xFE to comPayload,
                ),
            )
            writeBytes(withApp1AndPrivacySegments)
        }
        val iccChunks = MetadataHandler.extractJpegIccProfileChunks(sourceFile)
        MetadataHandler.applyMetadata(
            sourceFile = sourceFile,
            destFile = destFile,
            stripPrivacyMetadata = true,
            pixelsAlreadyOriented = false,
            cachedJpegIccChunks = iccChunks,
        )

        val destExif = ExifInterface(destFile.absolutePath)
        assertNull(destExif.latLong)
        assertNull(destExif.getAttribute(ExifInterface.TAG_GPS_LATITUDE))
        assertNull(destExif.getAttribute(ExifInterface.TAG_GPS_LONGITUDE))
        assertNull(destExif.getAttribute(ExifInterface.TAG_MAKE))
        assertNull(destExif.getAttribute(ExifInterface.TAG_MODEL))
        assertNull(destExif.getAttribute(ExifInterface.TAG_LENS_MODEL))
        assertNull(destExif.getAttribute(ExifInterface.TAG_SOFTWARE))
        assertNull(destExif.getAttribute(ExifInterface.TAG_USER_COMMENT))

        // Verify XMP / Extended XMP / APP13 / COM privacy segments are stripped at JPEG marker level
        val destLatin1 = destFile.readBytes().toString(StandardCharsets.ISO_8859_1)
        org.junit.Assert.assertFalse(destLatin1.contains("exif:GPSLatitude"))
        org.junit.Assert.assertFalse(destLatin1.contains("EXTENDED_XMP_SECRET"))
        org.junit.Assert.assertFalse(destLatin1.contains("IPTC_SECRET_AUTHOR"))
        org.junit.Assert.assertFalse(destLatin1.contains("CameraOwnerSecretComment"))

        // Visual orientation and ICC preserved cleanly
        assertEquals(ExifInterface.ORIENTATION_ROTATE_180.toString(), destExif.getAttribute(ExifInterface.TAG_ORIENTATION))
        val outIcc = MetadataHandler.extractJpegIccProfileChunks(destFile)
        assertEquals(1, outIcc.size)
        assertTrue(outIcc[0].contentEquals(iccChunk))
    }

    @Test
    fun rewriteFileWithPrivacyApplied_stripsGpsAndPreservesOrientation() {
        val sourceFile = File(tempFolder.root, "rewrite_source.jpg").apply {
            writeBytes(minimalValid1x1Jpeg())
        }
        ExifInterface(sourceFile.absolutePath).apply {
            setAttribute(ExifInterface.TAG_MAKE, "Samsung")
            setAttribute(ExifInterface.TAG_MODEL, "Galaxy S24")
            setAttribute(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_ROTATE_90.toString())
            setLatLong(21.0285, 105.8542)
            saveAttributes()
        }
        val destFile = File(tempFolder.root, "rewrite_dest.jpg")
        assertTrue(MetadataHandler.rewriteFileWithPrivacyApplied(sourceFile, destFile))

        val destExif = ExifInterface(destFile.absolutePath)
        assertNull(destExif.latLong)
        assertNull(destExif.getAttribute(ExifInterface.TAG_MAKE))
        assertEquals(
            ExifInterface.ORIENTATION_ROTATE_90.toString(),
            destExif.getAttribute(ExifInterface.TAG_ORIENTATION),
        )
    }

    private fun injectApp2ChunksIntoJpeg(baseJpeg: ByteArray, chunks: List<ByteArray>): ByteArray {
        return injectSegmentsIntoJpeg(baseJpeg, chunks.map { 0xE2 to it })
    }

    private fun injectSegmentsIntoJpeg(baseJpeg: ByteArray, segments: List<Pair<Int, ByteArray>>): ByteArray {
        val out = ByteArrayOutputStream()
        out.write(baseJpeg, 0, 2) // SOI
        for ((marker, chunk) in segments) {
            val len = chunk.size + 2
            out.write(0xFF)
            out.write(marker and 0xFF)
            out.write((len ushr 8) and 0xFF)
            out.write(len and 0xFF)
            out.write(chunk)
        }
        out.write(baseJpeg, 2, baseJpeg.size - 2)
        return out.toByteArray()
    }

    /**
     * Minimal valid 1x1 baseline JPEG for Robolectric ExifInterface testing.
     */
    private fun minimalValid1x1Jpeg(): ByteArray {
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
