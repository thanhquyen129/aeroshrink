package com.tbapp.aeroshrink.engine.image

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.charset.StandardCharsets

class MotionPhotoExtractorTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    @Test
    fun extractPrimaryStill_pixelContainerDirectoryStripsMp4AndMotionXmpWhileKeepingExifAndIcc() {
        val fakeMp4 = byteArrayOf(0x00, 0x00, 0x00, 0x18, 'f'.code.toByte(), 't'.code.toByte(), 'y'.code.toByte(), 'p'.code.toByte()) +
            ByteArray(240) { 0x42 }
        val xmpBody = """
            <x:xmpmeta xmlns:x="adobe:ns:meta/">
              <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
                <rdf:Description GCamera:MotionPhoto="1" GCamera:MotionPhotoVersion="1"
                  xmlns:GCamera="http://ns.google.com/photos/1.0/camera/"
                  xmlns:Container="http://ns.google.com/photos/1.0/container/"
                  xmlns:Item="http://ns.google.com/photos/1.0/container/item/">
                  <Container:Directory>
                    <rdf:Seq>
                      <rdf:li rdf:parseType="Resource">
                        <Container:Item Item:Mime="image/jpeg" Item:Semantic="Primary"/>
                      </rdf:li>
                      <rdf:li rdf:parseType="Resource">
                        <Container:Item Item:Mime="video/mp4" Item:Semantic="MotionPhoto" Item:Length="${fakeMp4.size}"/>
                      </rdf:li>
                    </rdf:Seq>
                  </Container:Directory>
                </rdf:Description>
              </rdf:RDF>
            </x:xmpmeta>
        """.trimIndent()

        val jpegBytes = buildSyntheticJpeg(xmpPayload = xmpBody, includeExif = true, includeIcc = true)
        val combined = File(tempFolder.root, "PXL_motion.jpg").apply {
            writeBytes(jpegBytes + fakeMp4)
        }

        val inspection = MotionPhotoExtractor.inspect(combined)
        assertTrue(inspection.isMotionPhoto)
        assertEquals(jpegBytes.size.toLong(), inspection.primaryImageEndOffset)

        val outFile = File(tempFolder.root, "still.jpg")
        assertTrue(MotionPhotoExtractor.extractPrimaryStill(combined, outFile, inspection))
        val outBytes = outFile.readBytes()

        // Trailing MP4 bytes removed and valid SOI/EOI preserved
        assertTrue(outBytes.size < jpegBytes.size)
        assertEquals(0xFF.toByte(), outBytes[0])
        assertEquals(0xD8.toByte(), outBytes[1])
        assertEquals(0xFF.toByte(), outBytes[outBytes.size - 2])
        assertEquals(0xD9.toByte(), outBytes[outBytes.size - 1])

        // MotionPhoto XMP stripped while EXIF and ICC markers remain intact
        val outText = String(outBytes, StandardCharsets.ISO_8859_1)
        assertFalse(outText.contains("GCamera:MotionPhoto"))
        assertFalse(outText.contains("Container:Directory"))
        assertFalse(outText.contains("ftyp"))
        assertTrue(outText.contains("Exif"))
        assertTrue(outText.contains("ICC_PROFILE"))
    }

    @Test
    fun extractPrimaryStill_supportsLegacyMicroVideoOffsetAndSamsungTrailer() {
        val mp4Payload = byteArrayOf(0x00, 0x00, 0x00, 0x10, 'f'.code.toByte(), 't'.code.toByte(), 'y'.code.toByte(), 'p'.code.toByte()) +
            ByteArray(120) { 0x11 }
        val legacyXmp = """<x:xmpmeta><rdf:RDF><rdf:Description GCamera:MicroVideo="1" GCamera:MicroVideoOffset="${mp4Payload.size}"/></rdf:RDF></x:xmpmeta>"""
        val legacyJpeg = buildSyntheticJpeg(xmpPayload = legacyXmp, includeExif = true, includeIcc = false)
        val legacyFile = File(tempFolder.root, "legacy_micro.jpg").apply {
            writeBytes(legacyJpeg + mp4Payload)
        }

        val legacyInspection = MotionPhotoExtractor.inspect(legacyFile)
        assertTrue(legacyInspection.isMotionPhoto)
        assertEquals(legacyJpeg.size.toLong(), legacyInspection.primaryImageEndOffset)

        // Samsung trailer without XMP markers
        val samsungJpeg = buildSyntheticJpeg(xmpPayload = null, includeExif = true, includeIcc = false)
        val samsungTrailer = "MotionPhoto_Data".toByteArray(StandardCharsets.US_ASCII) + mp4Payload
        val samsungFile = File(tempFolder.root, "samsung_motion.jpg").apply {
            writeBytes(samsungJpeg + samsungTrailer)
        }
        val samsungInspection = MotionPhotoExtractor.inspect(samsungFile)
        assertTrue(samsungInspection.isMotionPhoto)
        assertEquals(samsungJpeg.size.toLong(), samsungInspection.primaryImageEndOffset)

        val outSamsung = File(tempFolder.root, "samsung_still.jpg")
        assertTrue(MotionPhotoExtractor.extractPrimaryStill(samsungFile, outSamsung, samsungInspection))
        assertArrayEquals(samsungJpeg, outSamsung.readBytes())
    }

    @Test
    fun inspect_returnsFalseForNormalJpegEmptyAndCorruptedInputs() {
        val plainJpeg = buildSyntheticJpeg(xmpPayload = null, includeExif = true, includeIcc = false)
        val plainFile = File(tempFolder.root, "plain.jpg").apply { writeBytes(plainJpeg) }
        assertFalse(MotionPhotoExtractor.inspect(plainFile).isMotionPhoto)

        val emptyFile = File(tempFolder.root, "empty.jpg").apply { writeBytes(ByteArray(0)) }
        assertFalse(MotionPhotoExtractor.inspect(emptyFile).isMotionPhoto)

        val garbageFile = File(tempFolder.root, "corrupt.jpg").apply { writeBytes(byteArrayOf(0x12, 0x34, 0x56, 0x78)) }
        assertFalse(MotionPhotoExtractor.inspect(garbageFile).isMotionPhoto)
    }

    private fun buildSyntheticJpeg(
        xmpPayload: String?,
        includeExif: Boolean,
        includeIcc: Boolean,
    ): ByteArray {
        val out = ByteArrayOutputStream()
        out.write(0xFF)
        out.write(0xD8) // SOI

        if (includeExif) {
            val exifPayload = "Exif\u0000\u0000FAKE_TIFF_PAYLOAD".toByteArray(StandardCharsets.US_ASCII)
            writeSegment(out, 0xE1, exifPayload)
        }
        if (xmpPayload != null) {
            val prefix = "http://ns.adobe.com/xap/1.0/\u0000".toByteArray(StandardCharsets.US_ASCII)
            writeSegment(out, 0xE1, prefix + xmpPayload.toByteArray(StandardCharsets.UTF_8))
        }
        if (includeIcc) {
            val iccPayload = "ICC_PROFILE\u0000\u0001\u0001DISPLAY_P3_DATA".toByteArray(StandardCharsets.US_ASCII)
            writeSegment(out, 0xE2, iccPayload)
        }

        // SOS + entropy scan + EOI
        writeSegment(out, 0xDA, byteArrayOf(0x01, 0x01, 0x00, 0x00, 0x3F, 0x00))
        out.write(byteArrayOf(0x12, 0x34, 0xFF.toByte(), 0x00, 0x56))
        out.write(0xFF)
        out.write(0xD9) // EOI
        return out.toByteArray()
    }

    private fun writeSegment(out: ByteArrayOutputStream, marker: Int, payload: ByteArray) {
        val len = payload.size + 2
        out.write(0xFF)
        out.write(marker)
        out.write((len ushr 8) and 0xFF)
        out.write(len and 0xFF)
        out.write(payload)
    }
}
