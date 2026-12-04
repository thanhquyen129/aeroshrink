package com.tbapp.aeroshrink.engine.scanner

import android.content.Context
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.media.MediaMuxer
import android.net.Uri
import java.io.File
import java.nio.ByteBuffer

/**
 * Cuts a ~3s "Before" preview sample using MediaExtractor + MediaMuxer (no FFmpeg).
 * Applies [MediaMuxer.setOrientationHint] from source rotation metadata.
 */
class VideoPreviewSampleCutter(
    private val context: Context,
) {
    fun cutSample(
        sourceUri: String,
        outputFile: File,
        durationMs: Long = 3000L,
    ): File {
        outputFile.parentFile?.mkdirs()
        if (outputFile.exists()) {
            outputFile.delete()
        }

        val extractor = MediaExtractor()
        val retriever = MediaMetadataRetriever()
        var muxer: MediaMuxer? = null
        try {
            val uri = Uri.parse(sourceUri)
            if (sourceUri.startsWith("content://")) {
                extractor.setDataSource(context, uri, null)
                retriever.setDataSource(context, uri)
            } else {
                extractor.setDataSource(sourceUri)
                retriever.setDataSource(sourceUri)
            }

            val rotation = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)
                ?.toIntOrNull()
                ?: 0

            val trackIndexMap = HashMap<Int, Int>()
            muxer = MediaMuxer(outputFile.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            if (rotation != 0) {
                muxer.setOrientationHint(rotation)
            }

            var hasVideo = false
            for (i in 0 until extractor.trackCount) {
                val format = extractor.getTrackFormat(i)
                val mime = format.getString(MediaFormat.KEY_MIME) ?: continue
                if (mime.startsWith("video/") || mime.startsWith("audio/")) {
                    val dst = muxer.addTrack(format)
                    trackIndexMap[i] = dst
                    if (mime.startsWith("video/")) hasVideo = true
                }
            }
            if (!hasVideo || trackIndexMap.isEmpty()) {
                throw IllegalStateException("No muxable A/V tracks in $sourceUri")
            }

            muxer.start()
            val maxUs = durationMs.coerceAtLeast(500L) * 1000L
            val buffer = ByteBuffer.allocate(1024 * 1024)
            val info = MediaCodec.BufferInfo()

            for ((srcTrack, dstTrack) in trackIndexMap) {
                extractor.selectTrack(srcTrack)
                extractor.seekTo(0L, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
                while (true) {
                    val sampleSize = extractor.readSampleData(buffer, 0)
                    if (sampleSize < 0) break
                    val timeUs = extractor.sampleTime
                    if (timeUs > maxUs) break
                    info.offset = 0
                    info.size = sampleSize
                    info.presentationTimeUs = timeUs.coerceAtLeast(0L)
                    info.flags = extractor.sampleFlags
                    muxer.writeSampleData(dstTrack, buffer, info)
                    if (!extractor.advance()) break
                }
                extractor.unselectTrack(srcTrack)
            }
            muxer.stop()
            return outputFile
        } catch (t: Throwable) {
            if (outputFile.exists()) {
                outputFile.delete()
            }
            throw t
        } finally {
            runCatching { muxer?.release() }
            runCatching { extractor.release() }
            runCatching { retriever.release() }
        }
    }
}
