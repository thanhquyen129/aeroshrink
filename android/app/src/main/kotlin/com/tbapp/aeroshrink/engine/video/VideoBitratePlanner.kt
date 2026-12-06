package com.tbapp.aeroshrink.engine.video

import androidx.media3.common.MimeTypes
import com.tbapp.aeroshrink.bridge.CompressionErrorCode
import com.tbapp.aeroshrink.bridge.CompressionPreset
import com.tbapp.aeroshrink.bridge.CompressionRequest
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.roundToLong

data class VideoSourceProbe(
    val durationMs: Long,
    val rawWidth: Int,
    val rawHeight: Int,
    val rotationDegrees: Int,
    val sourceFps: Double,
    val sourceVideoBitrateBps: Long,
    val hasAudio: Boolean,
    val colorTransfer: Int? = null,
    val colorStandard: Int? = null,
    val creationDateString: String? = null,
    val locationIso6709: String? = null,
    val videoTrackDurationMs: Long = 0L,
) {
    val normalizedRotationDegrees: Int
        get() = ((rotationDegrees % 360) + 360) % 360

    val displayWidth: Int
        get() = if (normalizedRotationDegrees == 90 || normalizedRotationDegrees == 270) rawHeight else rawWidth

    val displayHeight: Int
        get() = if (normalizedRotationDegrees == 90 || normalizedRotationDegrees == 270) rawWidth else rawHeight

    val isHdrSource: Boolean
        get() = colorTransfer == COLOR_TRANSFER_HLG || colorTransfer == COLOR_TRANSFER_ST2084

    companion object {
        // Mirror MediaFormat.COLOR_TRANSFER_* / COLOR_STANDARD_* integer constants.
        const val COLOR_TRANSFER_ST2084: Int = 6
        const val COLOR_TRANSFER_HLG: Int = 7
        const val COLOR_STANDARD_BT2020: Int = 6
    }
}

data class VideoEncodePlan(
    val videoMimeType: String,
    val sourceDisplayWidth: Int,
    val sourceDisplayHeight: Int,
    val targetDisplayWidth: Int,
    val targetDisplayHeight: Int,
    val sourceFps: Double,
    val targetFps: Double,
    val shouldDropFrames: Boolean,
    val videoBitrateBps: Long,
    val audioBitrateBps: Long,
    val muteAudio: Boolean,
    val bitsPerPixel: Double,
) {
    val requiresResize: Boolean
        get() = targetDisplayWidth != sourceDisplayWidth || targetDisplayHeight != sourceDisplayHeight
}

sealed class VideoPlanOutcome {
    data class Ready(val plan: VideoEncodePlan) : VideoPlanOutcome()
    data class SkipNoGain(val reason: String) : VideoPlanOutcome()
    data class Failed(
        val errorCode: CompressionErrorCode,
        val reason: String,
    ) : VideoPlanOutcome()
}

/**
 * Calculates orientation-aware even/aligned target dimensions, adaptive perceptual HEVC/AVC
 * bitrates, and `TARGET_SIZE` bit budgets with automatic `0.05 BPP` resolution step-down.
 */
object VideoBitratePlanner {

    const val MIN_VIDEO_BITRATE_BPS: Long = 64_000L
    const val TARGET_SIZE_CONTAINER_MARGIN: Double = 0.92
    const val PASS2_OVERSHOOT_SAFETY_FACTOR: Double = 0.93
    const val VISUAL_BPP_FLOOR: Double = 0.05
    const val HIGH_FPS_STEPDOWN_BPP_THRESHOLD: Double = 0.08
    const val FRAME_DROP_HYSTERESIS_FPS: Double = 3.0
    const val HEVC_MULTIPLIER: Double = 1.0
    const val AVC_MULTIPLIER: Double = 1.55

    private val TARGET_SHORT_SIDE_LADDER = intArrayOf(1440, 1080, 720, 540, 480, 360)

    fun plan(
        request: CompressionRequest,
        probe: VideoSourceProbe,
        originalSizeBytes: Long,
        videoMimeType: String,
        widthAlignment: Int = 2,
        heightAlignment: Int = 2,
    ): VideoPlanOutcome {
        if (probe.durationMs <= 0L || probe.rawWidth <= 0 || probe.rawHeight <= 0) {
            return VideoPlanOutcome.Failed(
                errorCode = CompressionErrorCode.CORRUPTED_INPUT,
                reason = "Invalid source video probe: durationMs=${probe.durationMs}, size=${probe.rawWidth}x${probe.rawHeight}.",
            )
        }
        if (request.preset == CompressionPreset.EXTRACT_STILL_ONLY) {
            return VideoPlanOutcome.Failed(
                errorCode = CompressionErrorCode.UNSUPPORTED_CODEC,
                reason = "EXTRACT_STILL_ONLY is not supported for standalone video files.",
            )
        }

        val normWidthAlign = CodecMimeCapability.normalizeEvenAlignment(widthAlignment)
        val normHeightAlign = CodecMimeCapability.normalizeEvenAlignment(heightAlignment)
        val srcDisplayW = probe.displayWidth
        val srcDisplayH = probe.displayHeight
        val sanitizedSourceFps = sanitizeFps(probe.sourceFps)
        val maxDimCap = request.maxDimensionPx
            ?.takeIf { it > 0L }
            ?.coerceAtMost(Int.MAX_VALUE.toLong())
            ?.toInt()
        val effectiveMuteAudio = request.muteAudio || !probe.hasAudio

        if (request.preset == CompressionPreset.TARGET_SIZE) {
            return planTargetSize(
                request = request,
                probe = probe,
                originalSizeBytes = originalSizeBytes,
                videoMimeType = videoMimeType,
                srcDisplayW = srcDisplayW,
                srcDisplayH = srcDisplayH,
                sanitizedSourceFps = sanitizedSourceFps,
                maxDimCap = maxDimCap,
                effectiveMuteAudio = effectiveMuteAudio,
                widthAlignment = normWidthAlign,
                heightAlignment = normHeightAlign,
            )
        }

        val shortSideCap: Int? = when (request.preset) {
            CompressionPreset.MAX_CLARITY -> null
            CompressionPreset.SMART_BALANCE -> 1080
            CompressionPreset.ULTRA_SAVE -> 720
            CompressionPreset.TARGET_SIZE, CompressionPreset.EXTRACT_STILL_ONLY -> null
        }

        val (targetW, targetH) = computeAlignedScaledDimensions(
            srcDisplayWidth = srcDisplayW,
            srcDisplayHeight = srcDisplayH,
            shortSideCap = shortSideCap,
            longSideCap = maxDimCap,
            widthAlignment = normWidthAlign,
            heightAlignment = normHeightAlign,
        )

        val targetFps = when (request.preset) {
            CompressionPreset.MAX_CLARITY -> sanitizedSourceFps
            CompressionPreset.SMART_BALANCE, CompressionPreset.ULTRA_SAVE -> min(sanitizedSourceFps, 30.0)
            CompressionPreset.TARGET_SIZE, CompressionPreset.EXTRACT_STILL_ONLY -> sanitizedSourceFps
        }
        val shouldDropFrames = sanitizedSourceFps > targetFps + FRAME_DROP_HYSTERESIS_FPS

        val isHevc = videoMimeType.equals(MimeTypes.VIDEO_H265, ignoreCase = true)
        val codecMultiplier = if (isHevc) HEVC_MULTIPLIER else AVC_MULTIPLIER
        val motionFps = computeMotionFps(targetFps)
        val pixelRate = targetW.toDouble() * targetH.toDouble() * motionFps

        val (baseBpp, sourceCapFactor, floorBpp, defaultAudioBps) = when (request.preset) {
            CompressionPreset.MAX_CLARITY -> PresetFactors(
                baseBpp = 0.085,
                sourceCapFactor = if (isHevc) 0.60 else 0.80,
                floorBpp = 0.05,
                audioBitrateBps = 128_000L,
            )
            CompressionPreset.SMART_BALANCE -> PresetFactors(
                baseBpp = 0.068,
                sourceCapFactor = if (isHevc) 0.55 else 0.72,
                floorBpp = 0.05,
                audioBitrateBps = 128_000L,
            )
            CompressionPreset.ULTRA_SAVE -> PresetFactors(
                baseBpp = 0.052,
                sourceCapFactor = if (isHevc) 0.45 else 0.60,
                floorBpp = 0.045,
                audioBitrateBps = 96_000L,
            )
            CompressionPreset.TARGET_SIZE, CompressionPreset.EXTRACT_STILL_ONLY -> PresetFactors(
                baseBpp = 0.068,
                sourceCapFactor = if (isHevc) 0.55 else 0.72,
                floorBpp = 0.05,
                audioBitrateBps = 128_000L,
            )
        }

        val rawVideoBps = pixelRate * baseBpp * codecMultiplier
        val targetVideoBpsDouble = if (probe.sourceVideoBitrateBps > 0L) {
            val capped = min(rawVideoBps, probe.sourceVideoBitrateBps.toDouble() * sourceCapFactor)
            val floor = pixelRate * floorBpp
            max(capped, floor)
        } else {
            rawVideoBps
        }
        val videoBitrateBps = targetVideoBpsDouble
            .roundToLong()
            .coerceIn(MIN_VIDEO_BITRATE_BPS, MAX_VIDEO_BITRATE_BPS)
        val audioBitrateBps = if (effectiveMuteAudio) 0L else defaultAudioBps
        val bpp = videoBitrateBps.toDouble() / max(1.0, targetW.toDouble() * targetH.toDouble() * targetFps)

        return VideoPlanOutcome.Ready(
            VideoEncodePlan(
                videoMimeType = videoMimeType,
                sourceDisplayWidth = srcDisplayW,
                sourceDisplayHeight = srcDisplayH,
                targetDisplayWidth = targetW,
                targetDisplayHeight = targetH,
                sourceFps = sanitizedSourceFps,
                targetFps = targetFps,
                shouldDropFrames = shouldDropFrames,
                videoBitrateBps = videoBitrateBps,
                audioBitrateBps = audioBitrateBps,
                muteAudio = effectiveMuteAudio,
                bitsPerPixel = bpp,
            ),
        )
    }

    private fun planTargetSize(
        request: CompressionRequest,
        probe: VideoSourceProbe,
        originalSizeBytes: Long,
        videoMimeType: String,
        srcDisplayW: Int,
        srcDisplayH: Int,
        sanitizedSourceFps: Double,
        maxDimCap: Int?,
        effectiveMuteAudio: Boolean,
        widthAlignment: Int,
        heightAlignment: Int,
    ): VideoPlanOutcome {
        val targetBytes = request.targetSizeBytes
        if (targetBytes == null || targetBytes <= 0L) {
            return VideoPlanOutcome.Failed(
                errorCode = CompressionErrorCode.CORRUPTED_INPUT,
                reason = "targetSizeBytes must be > 0 when preset is TARGET_SIZE.",
            )
        }

        if (originalSizeBytes in 1L..targetBytes &&
            !request.stripPrivacyMetadata &&
            !(request.muteAudio && probe.hasAudio)
        ) {
            return VideoPlanOutcome.SkipNoGain(
                reason = "Input video ($originalSizeBytes bytes) already fits within targetSizeBytes ($targetBytes bytes).",
            )
        }

        val durationSeconds = probe.durationMs.toDouble() / 1000.0
        if (durationSeconds <= 0.0 || !durationSeconds.isFinite()) {
            return VideoPlanOutcome.Failed(
                errorCode = CompressionErrorCode.CORRUPTED_INPUT,
                reason = "Invalid video duration for TARGET_SIZE calculation: ${probe.durationMs} ms.",
            )
        }

        val totalBudgetBps = ((targetBytes.toDouble() * 8.0 * TARGET_SIZE_CONTAINER_MARGIN) / durationSeconds).toLong()
        val audioBitrateBps = if (effectiveMuteAudio) {
            0L
        } else {
            when {
                totalBudgetBps >= 800_000L -> 128_000L
                totalBudgetBps >= 400_000L -> 96_000L
                totalBudgetBps >= 200_000L -> 64_000L
                else -> min(48_000L, (totalBudgetBps / 4L).coerceAtLeast(0L))
            }
        }

        val videoBitrateBps = (totalBudgetBps - audioBitrateBps).coerceAtMost(MAX_VIDEO_BITRATE_BPS)
        if (videoBitrateBps < MIN_VIDEO_BITRATE_BPS) {
            return VideoPlanOutcome.Failed(
                errorCode = CompressionErrorCode.OUTPUT_VALIDATION_FAILED,
                reason = "Target size $targetBytes bytes for ${probe.durationMs}ms yields videoBitrate=$videoBitrateBps bps (< $MIN_VIDEO_BITRATE_BPS bps minimum).",
            )
        }

        return buildTargetSizeLadderPlan(
            videoMimeType = videoMimeType,
            srcDisplayW = srcDisplayW,
            srcDisplayH = srcDisplayH,
            sanitizedSourceFps = sanitizedSourceFps,
            videoBitrateBps = videoBitrateBps,
            audioBitrateBps = audioBitrateBps,
            effectiveMuteAudio = effectiveMuteAudio,
            maxDimCap = maxDimCap,
            widthAlignment = widthAlignment,
            heightAlignment = heightAlignment,
        )
    }

    fun replanTargetSizePass2(
        pass1Plan: VideoEncodePlan,
        probe: VideoSourceProbe,
        targetSizeBytes: Long,
        pass1Bytes: Long,
        maxDimensionPx: Long?,
        widthAlignment: Int = 2,
        heightAlignment: Int = 2,
    ): VideoPlanOutcome {
        if (pass1Bytes <= 0L || targetSizeBytes <= 0L) {
            return VideoPlanOutcome.Failed(
                errorCode = CompressionErrorCode.OUTPUT_VALIDATION_FAILED,
                reason = "Invalid byte counts for Pass 2 replanning.",
            )
        }
        val scaleRatio = (targetSizeBytes.toDouble() * PASS2_OVERSHOOT_SAFETY_FACTOR) / pass1Bytes.toDouble()
        val adjustedVideoBps = (pass1Plan.videoBitrateBps.toDouble() * scaleRatio.coerceIn(0.10, 0.95)).toLong()
        if (adjustedVideoBps < MIN_VIDEO_BITRATE_BPS) {
            return VideoPlanOutcome.Failed(
                errorCode = CompressionErrorCode.OUTPUT_VALIDATION_FAILED,
                reason = "Pass 2 adjusted videoBitrate=$adjustedVideoBps bps fell below $MIN_VIDEO_BITRATE_BPS bps floor.",
            )
        }

        val maxDimCap = maxDimensionPx
            ?.takeIf { it > 0L }
            ?.coerceAtMost(Int.MAX_VALUE.toLong())
            ?.toInt()
        val normW = CodecMimeCapability.normalizeEvenAlignment(widthAlignment)
        val normH = CodecMimeCapability.normalizeEvenAlignment(heightAlignment)

        return buildTargetSizeLadderPlan(
            videoMimeType = pass1Plan.videoMimeType,
            srcDisplayW = probe.displayWidth,
            srcDisplayH = probe.displayHeight,
            sanitizedSourceFps = sanitizeFps(probe.sourceFps),
            videoBitrateBps = adjustedVideoBps.coerceAtMost(MAX_VIDEO_BITRATE_BPS),
            audioBitrateBps = pass1Plan.audioBitrateBps,
            effectiveMuteAudio = pass1Plan.muteAudio,
            maxDimCap = maxDimCap,
            widthAlignment = normW,
            heightAlignment = normH,
        )
    }

    private fun buildTargetSizeLadderPlan(
        videoMimeType: String,
        srcDisplayW: Int,
        srcDisplayH: Int,
        sanitizedSourceFps: Double,
        videoBitrateBps: Long,
        audioBitrateBps: Long,
        effectiveMuteAudio: Boolean,
        maxDimCap: Int?,
        widthAlignment: Int,
        heightAlignment: Int,
    ): VideoPlanOutcome.Ready {
        val sourceBpp = videoBitrateBps.toDouble() /
            max(1.0, srcDisplayW.toDouble() * srcDisplayH.toDouble() * sanitizedSourceFps)
        val effectiveFps = if (sanitizedSourceFps > 30.0 && sourceBpp < HIGH_FPS_STEPDOWN_BPP_THRESHOLD) {
            30.0
        } else {
            sanitizedSourceFps
        }
        val shouldDropFrames = sanitizedSourceFps > effectiveFps + FRAME_DROP_HYSTERESIS_FPS

        val (baseW, baseH) = computeAlignedScaledDimensions(
            srcDisplayWidth = srcDisplayW,
            srcDisplayHeight = srcDisplayH,
            shortSideCap = null,
            longSideCap = maxDimCap,
            widthAlignment = widthAlignment,
            heightAlignment = heightAlignment,
        )
        val baseShortSide = min(baseW, baseH)

        val candidateTiers = ArrayList<Int>(TARGET_SHORT_SIDE_LADDER.size + 1)
        candidateTiers.add(baseShortSide)
        for (tier in TARGET_SHORT_SIDE_LADDER) {
            if (tier < baseShortSide) {
                candidateTiers.add(tier)
            }
        }

        var chosenW = baseW
        var chosenH = baseH
        var chosenBpp = videoBitrateBps.toDouble() / max(1.0, baseW.toDouble() * baseH.toDouble() * effectiveFps)

        for (tierShortSide in candidateTiers) {
            val (candW, candH) = computeAlignedScaledDimensions(
                srcDisplayWidth = srcDisplayW,
                srcDisplayHeight = srcDisplayH,
                shortSideCap = tierShortSide,
                longSideCap = maxDimCap,
                widthAlignment = widthAlignment,
                heightAlignment = heightAlignment,
            )
            val candBpp = videoBitrateBps.toDouble() /
                max(1.0, candW.toDouble() * candH.toDouble() * effectiveFps)
            chosenW = candW
            chosenH = candH
            chosenBpp = candBpp
            if (candBpp >= VISUAL_BPP_FLOOR) {
                break
            }
        }

        return VideoPlanOutcome.Ready(
            VideoEncodePlan(
                videoMimeType = videoMimeType,
                sourceDisplayWidth = srcDisplayW,
                sourceDisplayHeight = srcDisplayH,
                targetDisplayWidth = chosenW,
                targetDisplayHeight = chosenH,
                sourceFps = sanitizedSourceFps,
                targetFps = effectiveFps,
                shouldDropFrames = shouldDropFrames,
                videoBitrateBps = videoBitrateBps,
                audioBitrateBps = audioBitrateBps,
                muteAudio = effectiveMuteAudio,
                bitsPerPixel = chosenBpp,
            ),
        )
    }

    fun computeMotionFps(effectiveFps: Double): Double {
        return if (effectiveFps <= 30.0) {
            effectiveFps
        } else {
            30.0 + (effectiveFps - 30.0) * 0.60
        }
    }

    fun computeAlignedScaledDimensions(
        srcDisplayWidth: Int,
        srcDisplayHeight: Int,
        shortSideCap: Int?,
        longSideCap: Int?,
        widthAlignment: Int = 2,
        heightAlignment: Int = 2,
    ): Pair<Int, Int> {
        val wAlign = CodecMimeCapability.normalizeEvenAlignment(widthAlignment)
        val hAlign = CodecMimeCapability.normalizeEvenAlignment(heightAlignment)
        val safeSrcW = max(wAlign, srcDisplayWidth)
        val safeSrcH = max(hAlign, srcDisplayHeight)

        val srcShort = min(safeSrcW, safeSrcH)
        val srcLong = max(safeSrcW, safeSrcH)

        var scale = 1.0
        if (shortSideCap != null && shortSideCap > 0 && srcShort > shortSideCap) {
            scale = min(scale, shortSideCap.toDouble() / srcShort.toDouble())
        }
        if (longSideCap != null && longSideCap > 0 && srcLong > longSideCap) {
            scale = min(scale, longSideCap.toDouble() / srcLong.toDouble())
        }

        val maxAllowedW = max(wAlign, (safeSrcW / wAlign) * wAlign)
        val maxAllowedH = max(hAlign, (safeSrcH / hAlign) * hAlign)

        var alignedW = alignNearest(safeSrcW * scale, wAlign).coerceIn(wAlign, maxAllowedW)
        var alignedH = alignNearest(safeSrcH * scale, hAlign).coerceIn(hAlign, maxAllowedH)

        // Ensure rounding never pushes shortSide or longSide above explicit caps.
        val isWidthShort = safeSrcW <= safeSrcH
        if (shortSideCap != null && shortSideCap > 0) {
            if (isWidthShort && alignedW > shortSideCap) {
                alignedW = max(wAlign, (shortSideCap / wAlign) * wAlign)
            } else if (!isWidthShort && alignedH > shortSideCap) {
                alignedH = max(hAlign, (shortSideCap / hAlign) * hAlign)
            }
        }
        if (longSideCap != null && longSideCap > 0) {
            if (!isWidthShort && alignedW > longSideCap) {
                alignedW = max(wAlign, (longSideCap / wAlign) * wAlign)
            } else if (isWidthShort && alignedH > longSideCap) {
                alignedH = max(hAlign, (longSideCap / hAlign) * hAlign)
            }
        }

        return alignedW to alignedH
    }

    private fun alignNearest(value: Double, alignment: Int): Int {
        val units = (value / alignment.toDouble()).roundToInt().coerceAtLeast(1)
        return units * alignment
    }

    private fun sanitizeFps(rawFps: Double): Double {
        if (!rawFps.isFinite() || rawFps <= 0.0) {
            return 30.0
        }
        return rawFps.coerceIn(1.0, 240.0)
    }

    private data class PresetFactors(
        val baseBpp: Double,
        val sourceCapFactor: Double,
        val floorBpp: Double,
        val audioBitrateBps: Long,
    )

    private const val MAX_VIDEO_BITRATE_BPS: Long = 200_000_000L
}
