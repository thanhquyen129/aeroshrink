package com.tbapp.aeroshrink.share

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ShareUriStagerTest {

    @Test
    fun sniffMimeFromHeader_detectsCommonFormatsIncludingHeicAndWebp() {
        val jpegHeader = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0x00, 0x00)
        assertEquals("image/jpeg", ShareUriStager.sniffMimeFromHeader(jpegHeader, jpegHeader.size))

        val pngHeader = byteArrayOf(
            0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        )
        assertEquals("image/png", ShareUriStager.sniffMimeFromHeader(pngHeader, pngHeader.size))

        val webpHeader = byteArrayOf(
            'R'.code.toByte(), 'I'.code.toByte(), 'F'.code.toByte(), 'F'.code.toByte(),
            0, 0, 0, 0,
            'W'.code.toByte(), 'E'.code.toByte(), 'B'.code.toByte(), 'P'.code.toByte(),
        )
        assertEquals("image/webp", ShareUriStager.sniffMimeFromHeader(webpHeader, webpHeader.size))

        val heicHeader = "....ftypheic".toByteArray(Charsets.US_ASCII)
        assertEquals("image/heic", ShareUriStager.sniffMimeFromHeader(heicHeader, heicHeader.size))

        val mp4Header = "....ftypmp42".toByteArray(Charsets.US_ASCII)
        assertEquals("video/mp4", ShareUriStager.sniffMimeFromHeader(mp4Header, mp4Header.size))
    }

    @Test
    fun maxShareLimits_areTenImagesOrOneVideo() {
        assertEquals(10, ShareUriStager.MAX_SHARE_IMAGES)
        assertEquals(1, ShareUriStager.MAX_SHARE_VIDEOS)
    }

    @Test
    fun validateBatchCounts_rejectsMixOverLimitAndMultiVideo() {
        assertNull(ShareUriStager.validateBatchCounts(imageCount = 3, videoCount = 0))
        assertNull(ShareUriStager.validateBatchCounts(imageCount = 0, videoCount = 1))
        assertNull(ShareUriStager.validateBatchCounts(imageCount = 10, videoCount = 0))

        val mix = ShareUriStager.validateBatchCounts(imageCount = 1, videoCount = 1)
        assertTrue(mix!!.contains("mix", ignoreCase = true))

        val multiVideo = ShareUriStager.validateBatchCounts(imageCount = 0, videoCount = 2)
        assertTrue(multiVideo!!.contains("one video", ignoreCase = true))

        val tooMany = ShareUriStager.validateBatchCounts(imageCount = 11, videoCount = 0)
        assertTrue(tooMany!!.contains("10"))
    }
}
