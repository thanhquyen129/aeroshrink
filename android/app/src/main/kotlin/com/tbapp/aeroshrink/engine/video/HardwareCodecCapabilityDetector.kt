package com.tbapp.aeroshrink.engine.video

import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.os.Build
import androidx.annotation.RequiresApi
import androidx.media3.common.MimeTypes
import com.tbapp.aeroshrink.bridge.CompressionErrorCode
import com.tbapp.aeroshrink.bridge.CompressionPreset
import com.tbapp.aeroshrink.bridge.OutputFormat
import java.util.Locale

data class CodecMimeCapability(
    val mimeType: String,
    val widthAlignment: Int = 2,
    val heightAlignment: Int = 2,
    val profileLevels: List<Int> = emptyList(),
    val sizeSupportChecker: (width: Int, height: Int) -> Boolean = { w, h -> w > 0 && h > 0 },
) {
    fun normalizedWidthAlignment(): Int = normalizeEvenAlignment(widthAlignment)

    fun normalizedHeightAlignment(): Int = normalizeEvenAlignment(heightAlignment)

    fun isSizeSupported(width: Int, height: Int): Boolean {
        if (width <= 0 || height <= 0) {
            return false
        }
        return sizeSupportChecker(width, height) || sizeSupportChecker(height, width)
    }

    fun supportsHevc10BitHdr(): Boolean {
        if (!mimeType.equals(MimeTypes.VIDEO_H265, ignoreCase = true)) {
            return false
        }
        return profileLevels.any { profile ->
            profile == MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10 ||
                profile == MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10HDR10 ||
                profile == MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10HDR10Plus
        }
    }

    companion object {
        fun normalizeEvenAlignment(rawAlignment: Int): Int {
            val clamped = rawAlignment.coerceAtLeast(2)
            return if (clamped % 2 == 0) clamped else clamped * 2
        }
    }
}

data class CodecDescriptor(
    val name: String,
    val isEncoder: Boolean,
    val isHardwareAccelerated: Boolean? = null,
    val isSoftwareOnly: Boolean? = null,
    val mimeCapabilities: List<CodecMimeCapability>,
)

interface CodecInfoSource {
    val sdkInt: Int
    fun listCodecs(): List<CodecDescriptor>
}

class AndroidMediaCodecInfoSource : CodecInfoSource {
    override val sdkInt: Int
        get() = Build.VERSION.SDK_INT

    override fun listCodecs(): List<CodecDescriptor> {
        val infos = try {
            MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos
        } catch (_: Throwable) {
            emptyArray()
        }

        val descriptors = ArrayList<CodecDescriptor>(infos.size)
        for (codecInfo in infos) {
            val isEncoder = codecInfo.isEncoder
            val hwAccelerated: Boolean?
            val softwareOnly: Boolean?
            if (sdkInt >= Build.VERSION_CODES.Q) {
                hwAccelerated = Api29CodecFlags.isHardwareAccelerated(codecInfo)
                softwareOnly = Api29CodecFlags.isSoftwareOnly(codecInfo)
            } else {
                hwAccelerated = null
                softwareOnly = null
            }

            val mimeCaps = if (!isEncoder) {
                emptyList()
            } else {
                buildVideoMimeCapabilities(codecInfo)
            }

            descriptors.add(
                CodecDescriptor(
                    name = codecInfo.name ?: "",
                    isEncoder = isEncoder,
                    isHardwareAccelerated = hwAccelerated,
                    isSoftwareOnly = softwareOnly,
                    mimeCapabilities = mimeCaps,
                ),
            )
        }
        return descriptors
    }

    private fun buildVideoMimeCapabilities(codecInfo: MediaCodecInfo): List<CodecMimeCapability> {
        val types = try {
            codecInfo.supportedTypes
        } catch (_: Throwable) {
            emptyArray()
        }
        val result = ArrayList<CodecMimeCapability>()
        for (rawType in types) {
            val normalizedMime = when {
                rawType.equals(MimeTypes.VIDEO_H265, ignoreCase = true) -> MimeTypes.VIDEO_H265
                rawType.equals(MimeTypes.VIDEO_H264, ignoreCase = true) -> MimeTypes.VIDEO_H264
                else -> continue
            }
            val caps = try {
                codecInfo.getCapabilitiesForType(rawType)
            } catch (_: Throwable) {
                continue
            }
            val videoCaps = caps.videoCapabilities ?: continue
            val wAlign = videoCaps.widthAlignment
            val hAlign = videoCaps.heightAlignment
            val profiles = caps.profileLevels?.map { it.profile } ?: emptyList()

            result.add(
                CodecMimeCapability(
                    mimeType = normalizedMime,
                    widthAlignment = wAlign,
                    heightAlignment = hAlign,
                    profileLevels = profiles,
                    sizeSupportChecker = { w, h ->
                        try {
                            videoCaps.isSizeSupported(w, h)
                        } catch (_: Throwable) {
                            false
                        }
                    },
                ),
            )
        }
        return result
    }

    @RequiresApi(Build.VERSION_CODES.Q)
    private object Api29CodecFlags {
        fun isHardwareAccelerated(codecInfo: MediaCodecInfo): Boolean = codecInfo.isHardwareAccelerated
        fun isSoftwareOnly(codecInfo: MediaCodecInfo): Boolean = codecInfo.isSoftwareOnly
    }
}

data class SelectedHardwareCodec(
    val encoderName: String,
    val mimeType: String,
    val widthAlignment: Int,
    val heightAlignment: Int,
    val supportsHdr10Bit: Boolean,
    val usedAutoFallbackToAvc: Boolean,
)

sealed class CodecSelectionOutcome {
    data class Supported(val codec: SelectedHardwareCodec) : CodecSelectionOutcome()
    data class Unsupported(
        val errorCode: CompressionErrorCode,
        val reason: String,
    ) : CodecSelectionOutcome()
}

/**
 * Probes `MediaCodecList(REGULAR_CODECS)` and strictly filters for 100% hardware-accelerated
 * video encoders (`video/hevc` and `video/avc`), rejecting software encoders on all API levels.
 */
class HardwareCodecCapabilityDetector(
    private val codecInfoSource: CodecInfoSource = AndroidMediaCodecInfoSource(),
) {
    val sdkInt: Int
        get() = codecInfoSource.sdkInt

    fun validatePresetAndFormat(
        preset: CompressionPreset,
        outputFormat: OutputFormat,
    ): CodecSelectionOutcome.Unsupported? {
        if (preset == CompressionPreset.EXTRACT_STILL_ONLY) {
            return CodecSelectionOutcome.Unsupported(
                errorCode = CompressionErrorCode.UNSUPPORTED_CODEC,
                reason = "Preset EXTRACT_STILL_ONLY is only supported for Motion/Live Photos, not standalone videos.",
            )
        }
        return when (outputFormat) {
            OutputFormat.AUTO_OPTIMAL, OutputFormat.HEVC, OutputFormat.H264 -> null
            OutputFormat.JPEG, OutputFormat.WEBP, OutputFormat.HEIC -> CodecSelectionOutcome.Unsupported(
                errorCode = CompressionErrorCode.UNSUPPORTED_CODEC,
                reason = "OutputFormat ${outputFormat.name} is an image format and cannot be used for video compression.",
            )
        }
    }

    fun candidateMimeTypes(
        preset: CompressionPreset,
        outputFormat: OutputFormat,
    ): List<String> {
        if (validatePresetAndFormat(preset, outputFormat) != null) {
            return emptyList()
        }
        return when (outputFormat) {
            OutputFormat.AUTO_OPTIMAL -> listOf(MimeTypes.VIDEO_H265, MimeTypes.VIDEO_H264)
            OutputFormat.HEVC -> listOf(MimeTypes.VIDEO_H265)
            OutputFormat.H264 -> listOf(MimeTypes.VIDEO_H264)
            OutputFormat.JPEG, OutputFormat.WEBP, OutputFormat.HEIC -> emptyList()
        }
    }

    fun findHardwareEncoders(mimeType: String): List<Pair<CodecDescriptor, CodecMimeCapability>> {
        val currentSdk = codecInfoSource.sdkInt
        val codecs = codecInfoSource.listCodecs()
        val matches = ArrayList<Pair<CodecDescriptor, CodecMimeCapability>>()
        for (descriptor in codecs) {
            if (!isStrictHardwareEncoder(descriptor, currentSdk)) {
                continue
            }
            for (cap in descriptor.mimeCapabilities) {
                if (cap.mimeType.equals(mimeType, ignoreCase = true)) {
                    matches.add(descriptor to cap)
                }
            }
        }
        return matches
    }

    fun selectCodec(
        preset: CompressionPreset,
        outputFormat: OutputFormat,
        targetWidth: Int,
        targetHeight: Int,
    ): CodecSelectionOutcome {
        validatePresetAndFormat(preset, outputFormat)?.let { return it }

        if (targetWidth <= 0 || targetHeight <= 0) {
            return CodecSelectionOutcome.Unsupported(
                errorCode = CompressionErrorCode.CORRUPTED_INPUT,
                reason = "Invalid target video dimensions: ${targetWidth}x${targetHeight}.",
            )
        }

        val candidates = candidateMimeTypes(preset, outputFormat)
        for ((index, mime) in candidates.withIndex()) {
            val outcome = selectCodecForMimeType(
                mimeType = mime,
                targetWidth = targetWidth,
                targetHeight = targetHeight,
                usedAutoFallbackToAvc = outputFormat == OutputFormat.AUTO_OPTIMAL && index > 0,
            )
            if (outcome is CodecSelectionOutcome.Supported) {
                return outcome
            }
        }

        val reason = when (outputFormat) {
            OutputFormat.HEVC ->
                "Explicit HEVC requested, but no hardware HEVC encoder supports ${targetWidth}x${targetHeight}."
            OutputFormat.H264 ->
                "Explicit H.264 requested, but no hardware AVC encoder supports ${targetWidth}x${targetHeight}."
            else ->
                "No hardware HEVC or H.264 encoder supports ${targetWidth}x${targetHeight} on this device."
        }
        return CodecSelectionOutcome.Unsupported(
            errorCode = CompressionErrorCode.UNSUPPORTED_CODEC,
            reason = reason,
        )
    }

    fun selectCodecForMimeType(
        mimeType: String,
        targetWidth: Int,
        targetHeight: Int,
        usedAutoFallbackToAvc: Boolean = false,
    ): CodecSelectionOutcome {
        if (targetWidth <= 0 || targetHeight <= 0) {
            return CodecSelectionOutcome.Unsupported(
                errorCode = CompressionErrorCode.CORRUPTED_INPUT,
                reason = "Invalid target video dimensions: ${targetWidth}x${targetHeight}.",
            )
        }
        val encoders = findHardwareEncoders(mimeType)
        for ((descriptor, cap) in encoders) {
            if (cap.isSizeSupported(targetWidth, targetHeight)) {
                return CodecSelectionOutcome.Supported(
                    SelectedHardwareCodec(
                        encoderName = descriptor.name,
                        mimeType = cap.mimeType,
                        widthAlignment = cap.normalizedWidthAlignment(),
                        heightAlignment = cap.normalizedHeightAlignment(),
                        supportsHdr10Bit = cap.supportsHevc10BitHdr(),
                        usedAutoFallbackToAvc = usedAutoFallbackToAvc,
                    ),
                )
            }
        }
        return CodecSelectionOutcome.Unsupported(
            errorCode = CompressionErrorCode.UNSUPPORTED_CODEC,
            reason = "No hardware encoder for $mimeType supports ${targetWidth}x${targetHeight}.",
        )
    }

    companion object {
        fun isStrictHardwareEncoder(descriptor: CodecDescriptor, sdkInt: Int): Boolean {
            if (!descriptor.isEncoder) {
                return false
            }
            if (isKnownSoftwareCodecName(descriptor.name)) {
                return false
            }
            if (sdkInt >= Build.VERSION_CODES.Q) {
                return descriptor.isHardwareAccelerated == true && descriptor.isSoftwareOnly == false
            }
            if (descriptor.isSoftwareOnly == true) {
                return false
            }
            return true
        }

        fun isKnownSoftwareCodecName(name: String): Boolean {
            val normalized = name.trim().lowercase(Locale.US)
            if (normalized.isEmpty()) {
                return true
            }
            return normalized.startsWith("omx.google.") ||
                normalized.startsWith("c2.android.") ||
                normalized.startsWith("omx.ffmpeg.") ||
                normalized.contains(".sw.") ||
                normalized.endsWith(".sw") ||
                normalized.contains("swvdec") ||
                normalized.contains("swvenc")
        }
    }
}
