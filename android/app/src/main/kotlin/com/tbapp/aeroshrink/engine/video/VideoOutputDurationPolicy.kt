package com.tbapp.aeroshrink.engine.video

import kotlin.math.abs

/**
 * Post-encode duration check. Prefers the video-track clock from MediaExtractor.
 * A MediaMetadataRetriever failure must not discard a track that already opened.
 * Tolerance stays ±500 ms. Clips shorter than 25 s may also pass within 2%.
 */
object VideoOutputDurationPolicy {
    const val SHORT_CLIP_MS = 25_000L

    data class Reading(
        val extractorHasVideo: Boolean = false,
        val extractorWidth: Int = 0,
        val extractorHeight: Int = 0,
        val extractorDurationMs: Long = 0L,
        val extractorHasAudio: Boolean = false,
        val retrieverFailed: Boolean = false,
        val retrieverHasVideo: Boolean = false,
        val retrieverWidth: Int = 0,
        val retrieverHeight: Int = 0,
        val retrieverDurationMs: Long = 0L,
        val retrieverHasAudio: Boolean = false,
    )

    fun toleranceMs(sourceDurationMs: Long): Long {
        if (sourceDurationMs in 1 until SHORT_CLIP_MS) {
            val twoPercent = (sourceDurationMs * 2L) / 100L
            return maxOf(HardwareVideoCompressor.MAX_DURATION_DRIFT_MS, twoPercent)
        }
        return HardwareVideoCompressor.MAX_DURATION_DRIFT_MS
    }

    fun validationError(
        outputExists: Boolean,
        outputLength: Long,
        reading: Reading?,
        sourceTrackDurationMs: Long,
        muteAudioRequested: Boolean,
    ): String? {
        if (!outputExists || outputLength <= 0L) {
            return "Encoded output file is missing or empty (0 bytes)."
        }
        if (reading == null) {
            return "Encoded MP4 container failed MediaMetadataRetriever/MediaExtractor validation."
        }
        val extractorUsable = reading.extractorHasVideo &&
            reading.extractorWidth > 0 &&
            reading.extractorHeight > 0 &&
            reading.extractorDurationMs > 0L
        val retrieverUsable = !reading.retrieverFailed &&
            reading.retrieverHasVideo &&
            (reading.retrieverWidth > 0 || reading.extractorWidth > 0) &&
            (reading.retrieverHeight > 0 || reading.extractorHeight > 0)
        if (!extractorUsable && !retrieverUsable && !reading.extractorHasVideo && !reading.retrieverHasVideo) {
            return "Encoded MP4 container failed MediaMetadataRetriever/MediaExtractor validation."
        }
        val width = if (reading.extractorWidth > 0) reading.extractorWidth else reading.retrieverWidth
        val height = if (reading.extractorHeight > 0) reading.extractorHeight else reading.retrieverHeight
        val hasVideo = extractorUsable || reading.extractorHasVideo || retrieverUsable || reading.retrieverHasVideo
        if (!hasVideo || width <= 0 || height <= 0) {
            return "Encoded MP4 container is missing a valid video track (${width}x${height})."
        }
        val hasAudio = reading.extractorHasAudio || reading.retrieverHasAudio
        if (muteAudioRequested && hasAudio) {
            return "Encoded MP4 retained an audio track despite muteAudio=true."
        }
        val outputDuration = when {
            reading.extractorDurationMs > 0L -> reading.extractorDurationMs
            !reading.retrieverFailed && reading.retrieverDurationMs > 0L -> reading.retrieverDurationMs
            else -> 0L
        }
        if (outputDuration <= 0L) {
            return "Encoded MP4 container failed MediaMetadataRetriever/MediaExtractor validation."
        }
        if (sourceTrackDurationMs <= 0L) {
            return "Encoded duration could not be compared because the source video track duration is missing."
        }
        val driftMs = abs(outputDuration - sourceTrackDurationMs)
        val limit = toleranceMs(sourceTrackDurationMs)
        if (driftMs > limit) {
            return "Encoded duration (${outputDuration}ms) drifted by ${driftMs}ms from source track (${sourceTrackDurationMs}ms), exceeding ±${limit}ms."
        }
        return null
    }
}
