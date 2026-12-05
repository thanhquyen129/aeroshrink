package com.tbapp.aeroshrink.share

import com.tbapp.aeroshrink.bridge.CompressionPreset
import com.tbapp.aeroshrink.bridge.MediaType
import com.tbapp.aeroshrink.bridge.OutputFormat
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class SharePresetMappingTest {

    @Test
    fun zaloHdSharp_mapsToSmartBalanceWith1920Edge() {
        val req = SharePreset.ZaloHdSharp.toCompressionRequest(
            taskId = "t1",
            inputPath = "/tmp/a.jpg",
            mediaType = MediaType.IMAGE,
            stripPrivacyMetadata = true,
        )
        assertEquals(CompressionPreset.SMART_BALANCE, req.preset)
        assertEquals(SharePreset.ZALO_HD_MAX_EDGE_PX, req.maxDimensionPx)
        assertEquals(OutputFormat.AUTO_OPTIMAL, req.outputFormat)
    }

    @Test
    fun whatsappAndGmail_targetSizeBytesAreLocked() {
        val wa = SharePreset.WhatsApp16Mb.toCompressionRequest(
            taskId = "wa",
            inputPath = "/tmp/v.mp4",
            mediaType = MediaType.VIDEO,
            stripPrivacyMetadata = true,
        )
        assertEquals(CompressionPreset.TARGET_SIZE, wa.preset)
        assertEquals(SharePreset.WHATSAPP_TARGET_BYTES, wa.targetSizeBytes)

        val mg = SharePreset.MessengerGmail25Mb.toCompressionRequest(
            taskId = "mg",
            inputPath = "/tmp/v.mp4",
            mediaType = MediaType.VIDEO,
            stripPrivacyMetadata = true,
        )
        assertEquals(SharePreset.MESSENGER_GMAIL_TARGET_BYTES, mg.targetSizeBytes)
    }

    @Test
    fun govForm_presets_useJpegTargetSize() {
        val gov100 = SharePreset.GovForm100Kb.toCompressionRequest(
            taskId = "g100",
            inputPath = "/tmp/a.jpg",
            mediaType = MediaType.IMAGE,
            stripPrivacyMetadata = true,
        )
        assertEquals(OutputFormat.JPEG, gov100.outputFormat)
        assertEquals(SharePreset.GOV_100KB_BYTES, gov100.targetSizeBytes)

        val gov200 = SharePreset.GovForm200Kb.toCompressionRequest(
            taskId = "g200",
            inputPath = "/tmp/a.jpg",
            mediaType = MediaType.IMAGE,
            stripPrivacyMetadata = true,
        )
        assertEquals(SharePreset.GOV_200KB_BYTES, gov200.targetSizeBytes)
        assertNull(gov200.maxDimensionPx)
    }
}