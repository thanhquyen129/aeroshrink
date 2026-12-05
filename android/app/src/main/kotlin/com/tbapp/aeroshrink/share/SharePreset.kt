package com.tbapp.aeroshrink.share

import com.tbapp.aeroshrink.bridge.CompressionPreset
import com.tbapp.aeroshrink.bridge.CompressionRequest
import com.tbapp.aeroshrink.bridge.MediaType
import com.tbapp.aeroshrink.bridge.OutputFormat

/**
 * Share-sheet UI presets mapped to native [CompressionRequest] values (no Pigeon changes).
 */
enum class SharePreset(
    val displayLabelResName: String,
) {
    ZaloHdSharp("share_preset_zalo_hd"),
    WhatsApp16Mb("share_preset_whatsapp"),
    MessengerGmail25Mb("share_preset_messenger_gmail"),
    GovForm100Kb("share_preset_gov_100"),
    GovForm200Kb("share_preset_gov_200"),
    CustomTarget("share_preset_custom"),
    ;

    fun toCompressionRequest(
        taskId: String,
        inputPath: String,
        mediaType: MediaType,
        stripPrivacyMetadata: Boolean,
        customTargetBytes: Long? = null,
    ): CompressionRequest {
        return when (this) {
            ZaloHdSharp -> CompressionRequest(
                taskId = taskId,
                inputPath = inputPath,
                mediaType = mediaType,
                preset = CompressionPreset.SMART_BALANCE,
                outputFormat = OutputFormat.AUTO_OPTIMAL,
                stripPrivacyMetadata = stripPrivacyMetadata,
                targetSizeBytes = null,
                maxDimensionPx = ZALO_HD_MAX_EDGE_PX,
                muteAudio = false,
            )
            WhatsApp16Mb -> CompressionRequest(
                taskId = taskId,
                inputPath = inputPath,
                mediaType = mediaType,
                preset = CompressionPreset.TARGET_SIZE,
                outputFormat = if (mediaType == MediaType.VIDEO) OutputFormat.AUTO_OPTIMAL else OutputFormat.JPEG,
                stripPrivacyMetadata = stripPrivacyMetadata,
                targetSizeBytes = WHATSAPP_TARGET_BYTES,
                maxDimensionPx = null,
                muteAudio = false,
            )
            MessengerGmail25Mb -> CompressionRequest(
                taskId = taskId,
                inputPath = inputPath,
                mediaType = mediaType,
                preset = CompressionPreset.TARGET_SIZE,
                outputFormat = if (mediaType == MediaType.VIDEO) OutputFormat.AUTO_OPTIMAL else OutputFormat.JPEG,
                stripPrivacyMetadata = stripPrivacyMetadata,
                targetSizeBytes = MESSENGER_GMAIL_TARGET_BYTES,
                maxDimensionPx = null,
                muteAudio = false,
            )
            GovForm100Kb -> CompressionRequest(
                taskId = taskId,
                inputPath = inputPath,
                mediaType = mediaType,
                preset = CompressionPreset.TARGET_SIZE,
                outputFormat = OutputFormat.JPEG,
                stripPrivacyMetadata = stripPrivacyMetadata,
                targetSizeBytes = GOV_100KB_BYTES,
                maxDimensionPx = null,
                muteAudio = false,
            )
            GovForm200Kb -> CompressionRequest(
                taskId = taskId,
                inputPath = inputPath,
                mediaType = mediaType,
                preset = CompressionPreset.TARGET_SIZE,
                outputFormat = OutputFormat.JPEG,
                stripPrivacyMetadata = stripPrivacyMetadata,
                targetSizeBytes = GOV_200KB_BYTES,
                maxDimensionPx = null,
                muteAudio = false,
            )
            CustomTarget -> {
                val target = customTargetBytes
                    ?: throw IllegalArgumentException("customTargetBytes required for CustomTarget preset.")
                require(target > 0L) { "customTargetBytes must be > 0." }
                CompressionRequest(
                    taskId = taskId,
                    inputPath = inputPath,
                    mediaType = mediaType,
                    preset = CompressionPreset.TARGET_SIZE,
                    outputFormat = if (mediaType == MediaType.VIDEO) OutputFormat.AUTO_OPTIMAL else OutputFormat.JPEG,
                    stripPrivacyMetadata = stripPrivacyMetadata,
                    targetSizeBytes = target,
                    maxDimensionPx = null,
                    muteAudio = false,
                )
            }
        }
    }

    companion object {
        const val ZALO_HD_MAX_EDGE_PX: Long = 1920L
        const val WHATSAPP_TARGET_BYTES: Long = 16L * 1024L * 1024L
        const val MESSENGER_GMAIL_TARGET_BYTES: Long = 25L * 1024L * 1024L
        const val GOV_100KB_BYTES: Long = 102_400L
        const val GOV_200KB_BYTES: Long = 204_800L
        val DEFAULT: SharePreset = ZaloHdSharp
    }
}