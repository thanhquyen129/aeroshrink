package com.tbapp.aeroshrink.engine.video

import android.content.Context
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import androidx.annotation.OptIn
import androidx.media3.common.Effect
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.FrameDropEffect
import androidx.media3.effect.Presentation
import androidx.media3.transformer.AudioEncoderSettings
import androidx.media3.transformer.Composition
import androidx.media3.transformer.DefaultEncoderFactory
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.EditedMediaItemSequence
import androidx.media3.transformer.Effects
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.InAppMp4Muxer
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.Transformer
import androidx.media3.transformer.VideoEncoderSettings
import com.tbapp.aeroshrink.bridge.CompressionErrorCode
import com.tbapp.aeroshrink.bridge.CompressionPreset
import com.tbapp.aeroshrink.bridge.CompressionRequest
import com.tbapp.aeroshrink.bridge.CompressionResult
import com.tbapp.aeroshrink.bridge.CompressionStatus
import com.tbapp.aeroshrink.bridge.DeviceThermalLevel
import com.tbapp.aeroshrink.bridge.OutputFormat
import com.tbapp.aeroshrink.engine.common.StorageGuard
import com.tbapp.aeroshrink.engine.common.ThermalMonitor
import com.tbapp.aeroshrink.engine.image.PerceptualImageCompressor
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.suspendCancellableCoroutine
import java.io.File
import java.io.IOException
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.coroutines.resume
fun interface VideoProbeProvider {
    fun probe(sourceFile: File, fileSizeBytes: Long): VideoSourceProbe?
}

class AndroidVideoProbeProvider : VideoProbeProvider {

    override fun probe(sourceFile: File, fileSizeBytes: Long): VideoSourceProbe? {
        val extractor = MediaExtractor()
        val retriever = MediaMetadataRetriever()
        try {
            var hasVideoTrack = false
            var extractorHasAudio = false
            var trackWidth: Int? = null
            var trackHeight: Int? = null
            var trackRotation: Int? = null
            var trackDurationUs: Long? = null
            var extractorFps: Double? = null
            var videoTrackBitrateBps: Long? = null
            var audioTrackBitrateBps: Long? = null
            var trackColorTransfer: Int? = null
            var trackColorStandard: Int? = null

            runCatching {
                extractor.setDataSource(sourceFile.absolutePath)
                val trackCount = extractor.trackCount
                for (index in 0 until trackCount) {
                    val format = extractor.getTrackFormat(index)
                    val mime = format.getString(MediaFormat.KEY_MIME) ?: continue
                    if (!hasVideoTrack && mime.startsWith("video/", ignoreCase = true)) {
                        hasVideoTrack = true
                        trackWidth = readSafeInt(format, MediaFormat.KEY_WIDTH)
                        trackHeight = readSafeInt(format, MediaFormat.KEY_HEIGHT)
                        trackRotation = readSafeInt(format, MediaFormat.KEY_ROTATION)
                        trackDurationUs = readSafeLong(format, MediaFormat.KEY_DURATION)
                        extractorFps = readSafeFrameRate(format)
                        videoTrackBitrateBps = readSafeLong(format, MediaFormat.KEY_BIT_RATE)
                        trackColorTransfer = readSafeInt(format, MediaFormat.KEY_COLOR_TRANSFER)
                        trackColorStandard = readSafeInt(format, MediaFormat.KEY_COLOR_STANDARD)
                    } else if (!extractorHasAudio && mime.startsWith("audio/", ignoreCase = true)) {
                        extractorHasAudio = true
                        audioTrackBitrateBps = readSafeLong(format, MediaFormat.KEY_BIT_RATE)
                    }
                }
            }

            retriever.setDataSource(sourceFile.absolutePath)
            val hasVideoMeta = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_VIDEO)
            val hasAudioMeta = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO)
            val durationMsMeta = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull()
            val widthMeta = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull()
            val heightMeta = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull()
            val rotationMeta = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull()
            val containerBitrateMeta = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_BITRATE)?.toLongOrNull()
            val frameCountMeta = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_FRAME_COUNT)?.toLongOrNull()
            } else {
                null
            }
            val colorTransferMeta = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_COLOR_TRANSFER)?.toIntOrNull()
            } else {
                null
            }
            val colorStandardMeta = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_COLOR_STANDARD)?.toIntOrNull()
            } else {
                null
            }
            val dateString = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DATE)
            val locationIso6709 = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_LOCATION)

            val hasVideo = hasVideoTrack || hasVideoMeta.equals("yes", ignoreCase = true)
            val durationMs = durationMsMeta?.takeIf { it > 0L } ?: ((trackDurationUs ?: 0L) / 1000L)
            val rawWidth = widthMeta?.takeIf { it > 0 } ?: (trackWidth ?: 0)
            val rawHeight = heightMeta?.takeIf { it > 0 } ?: (trackHeight ?: 0)

            if (!hasVideo || durationMs <= 0L || rawWidth <= 0 || rawHeight <= 0) {
                return null
            }

            val rotationDegrees = rotationMeta ?: trackRotation ?: 0
            val hasAudio = extractorHasAudio || hasAudioMeta.equals("yes", ignoreCase = true)
            val durationSec = durationMs.toDouble() / 1000.0

            // FPS priority: 1) MediaExtractor KEY_FRAME_RATE, 2) frameCount / durationSec, 3) 30.0
            val resolvedFps = when {
                extractorFps != null && extractorFps!! > 0.0 -> extractorFps!!
                frameCountMeta != null && frameCountMeta > 0L && durationSec > 0.0 ->
                    (frameCountMeta.toDouble() / durationSec).coerceIn(1.0, 240.0)
                else -> 30.0
            }

            // Separate sourceVideoBps from audio bitrate.
            val resolvedVideoBps = if (videoTrackBitrateBps != null && videoTrackBitrateBps!! > 0L) {
                videoTrackBitrateBps!!
            } else {
                val containerBps = containerBitrateMeta?.takeIf { it > 0L }
                    ?: if (durationSec > 0.0 && fileSizeBytes > 0L) {
                        ((fileSizeBytes.toDouble() * 8.0) / durationSec).toLong()
                    } else {
                        0L
                    }
                val estimatedAudioBps = if (!hasAudio) {
                    0L
                } else {
                    audioTrackBitrateBps?.takeIf { it > 0L } ?: DEFAULT_AUDIO_BITRATE_ESTIMATE_BPS
                }
                (containerBps - estimatedAudioBps).coerceAtLeast(0L)
            }

            val trackDurationMs = ((trackDurationUs ?: 0L) / 1000L).coerceAtLeast(0L)
            return VideoSourceProbe(
                durationMs = durationMs,
                rawWidth = rawWidth,
                rawHeight = rawHeight,
                rotationDegrees = rotationDegrees,
                sourceFps = resolvedFps,
                sourceVideoBitrateBps = resolvedVideoBps,
                hasAudio = hasAudio,
                colorTransfer = colorTransferMeta ?: trackColorTransfer,
                colorStandard = colorStandardMeta ?: trackColorStandard,
                creationDateString = dateString,
                locationIso6709 = locationIso6709,
                videoTrackDurationMs = trackDurationMs,
            )
        } catch (_: Throwable) {
            return null
        } finally {
            runCatching { extractor.release() }
            runCatching { retriever.release() }
        }
    }

    companion object {
        private const val DEFAULT_AUDIO_BITRATE_ESTIMATE_BPS = 128_000L

        fun readSafeFrameRate(format: MediaFormat): Double? {
            if (!format.containsKey(MediaFormat.KEY_FRAME_RATE)) {
                return null
            }
            runCatching {
                val asFloat = format.getFloat(MediaFormat.KEY_FRAME_RATE)
                if (asFloat.isFinite() && asFloat > 0f) {
                    return asFloat.toDouble()
                }
            }
            runCatching {
                val asInt = format.getInteger(MediaFormat.KEY_FRAME_RATE)
                if (asInt > 0) {
                    return asInt.toDouble()
                }
            }
            return null
        }

        private fun readSafeInt(format: MediaFormat, key: String): Int? {
            if (!format.containsKey(key)) return null
            runCatching { return format.getInteger(key) }
            runCatching { return format.getLong(key).toInt() }
            return null
        }

        private fun readSafeLong(format: MediaFormat, key: String): Long? {
            if (!format.containsKey(key)) return null
            runCatching { return format.getLong(key) }
            runCatching { return format.getInteger(key).toLong() }
            return null
        }
    }
}

data class OutputVideoInspection(
    val hasVideo: Boolean,
    val hasAudio: Boolean,
    val width: Int,
    val height: Int,
    val durationMs: Long,
    val reading: VideoOutputDurationPolicy.Reading? = null,
)

fun interface VideoOutputValidator {
    fun inspect(outputFile: File): OutputVideoInspection?
}

class AndroidVideoOutputValidator : VideoOutputValidator {
    override fun inspect(outputFile: File): OutputVideoInspection? {
        if (!outputFile.exists() || outputFile.length() <= 0L) {
            return null
        }
        val extractor = MediaExtractor()
        val retriever = MediaMetadataRetriever()
        try {
            var extractorHasVideo = false
            var extractorHasAudio = false
            var trackWidth = 0
            var trackHeight = 0
            var trackDurationMs = 0L

            runCatching {
                extractor.setDataSource(outputFile.absolutePath)
                for (i in 0 until extractor.trackCount) {
                    val format = extractor.getTrackFormat(i)
                    val mime = format.getString(MediaFormat.KEY_MIME) ?: continue
                    if (!extractorHasVideo && mime.startsWith("video/", ignoreCase = true)) {
                        extractorHasVideo = true
                        trackWidth = runCatching { format.getInteger(MediaFormat.KEY_WIDTH) }.getOrDefault(0)
                        trackHeight = runCatching { format.getInteger(MediaFormat.KEY_HEIGHT) }.getOrDefault(0)
                        trackDurationMs = runCatching { format.getLong(MediaFormat.KEY_DURATION) / 1000L }.getOrDefault(0L)
                    } else if (!extractorHasAudio && mime.startsWith("audio/", ignoreCase = true)) {
                        extractorHasAudio = true
                    }
                }
            }

            var retrieverFailed = false
            var hasVideoMeta = false
            var hasAudioMeta = false
            var widthMeta = 0
            var heightMeta = 0
            var durationMeta = 0L
            try {
                retriever.setDataSource(outputFile.absolutePath)
                hasVideoMeta = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_VIDEO)
                    .equals("yes", ignoreCase = true)
                hasAudioMeta = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO)
                    .equals("yes", ignoreCase = true)
                widthMeta = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull() ?: 0
                heightMeta = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull() ?: 0
                durationMeta = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L
            } catch (_: Throwable) {
                retrieverFailed = true
            }

            val reading = VideoOutputDurationPolicy.Reading(
                extractorHasVideo = extractorHasVideo,
                extractorWidth = trackWidth,
                extractorHeight = trackHeight,
                extractorDurationMs = trackDurationMs,
                extractorHasAudio = extractorHasAudio,
                retrieverFailed = retrieverFailed,
                retrieverHasVideo = hasVideoMeta,
                retrieverWidth = widthMeta,
                retrieverHeight = heightMeta,
                retrieverDurationMs = durationMeta,
                retrieverHasAudio = hasAudioMeta,
            )
            val width = if (trackWidth > 0) trackWidth else widthMeta
            val height = if (trackHeight > 0) trackHeight else heightMeta
            val durationMs = when {
                trackDurationMs > 0L -> trackDurationMs
                !retrieverFailed && durationMeta > 0L -> durationMeta
                else -> 0L
            }
            if (!extractorHasVideo && !hasVideoMeta) {
                return null
            }
            return OutputVideoInspection(
                hasVideo = extractorHasVideo || hasVideoMeta,
                hasAudio = extractorHasAudio || hasAudioMeta,
                width = width,
                height = height,
                durationMs = durationMs,
                reading = reading,
            )
        } catch (_: Throwable) {
            return null
        } finally {
            runCatching { extractor.release() }
            runCatching { retriever.release() }
        }
    }
}

enum class VideoHdrStrategy {
    SDR_PASS_THROUGH,
    KEEP_HDR_10BIT,
    TONE_MAP_HDR_TO_SDR_OPENGL,
}

data class VideoTranscodeJobSpec(
    val taskId: String,
    val inputFile: File,
    val outputFile: File,
    val probe: VideoSourceProbe,
    val plan: VideoEncodePlan,
    val selectedCodec: SelectedHardwareCodec,
    val hdrStrategy: VideoHdrStrategy,
    val stripPrivacyMetadata: Boolean,
)

sealed class BackendTranscodeOutcome {
    data object Completed : BackendTranscodeOutcome()
    data object Cancelled : BackendTranscodeOutcome()
    data class Failed(
        val errorCode: CompressionErrorCode,
        val message: String,
        val isEncoderOrFormatFailure: Boolean = false,
    ) : BackendTranscodeOutcome()
}

interface VideoTranscodeBackend {
    suspend fun transcode(
        spec: VideoTranscodeJobSpec,
        onProgress: (Double) -> Unit,
        registerCancelHook: (() -> Unit) -> Unit,
    ): BackendTranscodeOutcome

    fun dispose()
}

class UnconfiguredVideoTranscodeBackend : VideoTranscodeBackend {
    override suspend fun transcode(
        spec: VideoTranscodeJobSpec,
        onProgress: (Double) -> Unit,
        registerCancelHook: (() -> Unit) -> Unit,
    ): BackendTranscodeOutcome {
        return BackendTranscodeOutcome.Failed(
            errorCode = CompressionErrorCode.UNSUPPORTED_CODEC,
            message = "Media3TransformerBackend requires an Android application Context.",
        )
    }

    override fun dispose() = Unit
}

@OptIn(UnstableApi::class)
class Media3TransformerBackend(
    applicationContext: Context,
) : VideoTranscodeBackend {

    private val appContext: Context = applicationContext.applicationContext
    private val threadLock = Any()
    private val disposed = AtomicBoolean(false)
    private var ctrlThread: HandlerThread? = null
    private var ctrlHandler: Handler? = null

    private fun ensureControlHandler(): Handler? {
        if (disposed.get()) {
            return null
        }
        synchronized(threadLock) {
            if (disposed.get()) {
                return null
            }
            val existing = ctrlHandler
            if (existing != null && ctrlThread?.isAlive == true) {
                return existing
            }
            val thread = HandlerThread(VIDEO_CTRL_THREAD_NAME).apply { start() }
            val handler = Handler(thread.looper)
            ctrlThread = thread
            ctrlHandler = handler
            return handler
        }
    }

    override suspend fun transcode(
        spec: VideoTranscodeJobSpec,
        onProgress: (Double) -> Unit,
        registerCancelHook: (() -> Unit) -> Unit,
    ): BackendTranscodeOutcome {
        val handler = ensureControlHandler()
            ?: return BackendTranscodeOutcome.Cancelled

        // StorageGuard pre-creates a 0-byte placeholder file inside taskId scratch dir;
        // delete the 0-byte placeholder right before Transformer opens its muxer output path.
        if (spec.outputFile.exists() && spec.outputFile.length() == 0L) {
            runCatching { spec.outputFile.delete() }
        }

        return suspendCancellableCoroutine { continuation ->
            val finished = AtomicBoolean(false)
            var activeTransformer: Transformer? = null
            var pollRunnable: Runnable? = null

            fun stopPolling() {
                pollRunnable?.let { handler.removeCallbacks(it) }
                pollRunnable = null
            }

            val cancelOnControlThread = {
                handler.post {
                    stopPolling()
                    val t = activeTransformer
                    activeTransformer = null
                    if (t != null) {
                        runCatching { t.cancel() }
                    }
                    if (finished.compareAndSet(false, true) && continuation.isActive) {
                        continuation.resume(BackendTranscodeOutcome.Cancelled)
                    }
                }
                Unit
            }

            registerCancelHook(cancelOnControlThread)
            continuation.invokeOnCancellation {
                cancelOnControlThread()
            }

            val posted = handler.post {
                if (finished.get() || !continuation.isActive || disposed.get()) {
                    if (finished.compareAndSet(false, true) && continuation.isActive) {
                        continuation.resume(BackendTranscodeOutcome.Cancelled)
                    }
                    return@post
                }

                try {
                    val videoEffects = ArrayList<Effect>(2)
                    if (spec.plan.shouldDropFrames) {
                        videoEffects.add(
                            FrameDropEffect.createDefaultFrameDropEffect(spec.plan.targetFps.toFloat()),
                        )
                    }
                    if (spec.plan.requiresResize) {
                        videoEffects.add(
                            Presentation.createForWidthAndHeight(
                                spec.plan.targetDisplayWidth,
                                spec.plan.targetDisplayHeight,
                                Presentation.LAYOUT_SCALE_TO_FIT,
                            ),
                        )
                    }

                    val mediaItem = MediaItem.fromUri(Uri.fromFile(spec.inputFile))
                    val editedMediaItem = EditedMediaItem.Builder(mediaItem)
                        .setRemoveAudio(spec.plan.muteAudio || !spec.probe.hasAudio)
                        .setEffects(Effects(emptyList(), videoEffects))
                        .build()

                    val sequence = EditedMediaItemSequence.Builder(editedMediaItem).build()
                    val compositionBuilder = Composition.Builder(sequence)
                    when (spec.hdrStrategy) {
                        VideoHdrStrategy.KEEP_HDR_10BIT ->
                            compositionBuilder.setHdrMode(Composition.HDR_MODE_KEEP_HDR)
                        VideoHdrStrategy.TONE_MAP_HDR_TO_SDR_OPENGL ->
                            compositionBuilder.setHdrMode(Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_OPEN_GL)
                        VideoHdrStrategy.SDR_PASS_THROUGH -> Unit
                    }
                    val composition = compositionBuilder.build()

                    val clampedVideoBitrate = spec.plan.videoBitrateBps
                        .coerceIn(VideoBitratePlanner.MIN_VIDEO_BITRATE_BPS, Int.MAX_VALUE.toLong())
                        .toInt()
                    val videoEncoderSettings = VideoEncoderSettings.Builder()
                        .setBitrate(clampedVideoBitrate)
                        .build()

                    val encoderFactoryBuilder = DefaultEncoderFactory.Builder(appContext)
                        .setRequestedVideoEncoderSettings(videoEncoderSettings)
                    if (!spec.plan.muteAudio && spec.plan.audioBitrateBps > 0L) {
                        val clampedAudioBitrate = spec.plan.audioBitrateBps
                            .coerceIn(32_000L, 512_000L)
                            .toInt()
                        encoderFactoryBuilder.setRequestedAudioEncoderSettings(
                            AudioEncoderSettings.Builder()
                                .setBitrate(clampedAudioBitrate)
                                .build(),
                        )
                    }

                    val metadataProvider = VideoMetadataHelper.createMetadataProvider(
                        probe = spec.probe,
                        stripPrivacyMetadata = spec.stripPrivacyMetadata,
                    )

                    val listener = object : Transformer.Listener {
                        override fun onCompleted(composition: Composition, exportResult: ExportResult) {
                            stopPolling()
                            activeTransformer = null
                            if (finished.compareAndSet(false, true) && continuation.isActive) {
                                continuation.resume(BackendTranscodeOutcome.Completed)
                            }
                        }

                        override fun onError(
                            composition: Composition,
                            exportResult: ExportResult,
                            exportException: ExportException,
                        ) {
                            stopPolling()
                            activeTransformer = null
                            if (finished.compareAndSet(false, true) && continuation.isActive) {
                                continuation.resume(mapExportException(exportException))
                            }
                        }
                    }

                    val transformerBuilder = Transformer.Builder(appContext)
                        .setLooper(handler.looper)
                        .setVideoMimeType(spec.plan.videoMimeType)
                        .setEncoderFactory(encoderFactoryBuilder.build())
                        .setMuxerFactory(InAppMp4Muxer.Factory(metadataProvider))
                        .addListener(listener)

                    if (!spec.plan.muteAudio && spec.probe.hasAudio) {
                        transformerBuilder.setAudioMimeType(MimeTypes.AUDIO_AAC)
                    }

                    val transformer = transformerBuilder.build()
                    activeTransformer = transformer
                    transformer.start(composition, spec.outputFile.absolutePath)

                    val progressHolder = ProgressHolder()
                    val poller = object : Runnable {
                        override fun run() {
                            val current = activeTransformer ?: return
                            if (finished.get() || disposed.get()) {
                                return
                            }
                            val state = runCatching { current.getProgress(progressHolder) }
                                .getOrDefault(Transformer.PROGRESS_STATE_NOT_STARTED)
                            if (state == Transformer.PROGRESS_STATE_AVAILABLE) {
                                val fraction = progressHolder.progress.coerceIn(0, 100).toDouble() / 100.0
                                onProgress(fraction)
                            }
                            if (!finished.get() && !disposed.get()) {
                                handler.postDelayed(this, PROGRESS_POLL_INTERVAL_MS)
                            }
                        }
                    }
                    pollRunnable = poller
                    handler.postDelayed(poller, PROGRESS_POLL_INTERVAL_MS)
                } catch (oom: OutOfMemoryError) {
                    stopPolling()
                    activeTransformer = null
                    if (finished.compareAndSet(false, true) && continuation.isActive) {
                        continuation.resume(
                            BackendTranscodeOutcome.Failed(
                                errorCode = CompressionErrorCode.UNKNOWN,
                                message = oom.message ?: "Out of memory initializing Media3 Transformer.",
                            ),
                        )
                    }
                } catch (sec: SecurityException) {
                    stopPolling()
                    activeTransformer = null
                    if (finished.compareAndSet(false, true) && continuation.isActive) {
                        continuation.resume(
                            BackendTranscodeOutcome.Failed(
                                errorCode = CompressionErrorCode.PERMISSION_DENIED,
                                message = sec.message ?: "Permission denied during video transcode.",
                            ),
                        )
                    }
                } catch (t: Throwable) {
                    stopPolling()
                    activeTransformer = null
                    if (finished.compareAndSet(false, true) && continuation.isActive) {
                        continuation.resume(
                            BackendTranscodeOutcome.Failed(
                                errorCode = CompressionErrorCode.UNKNOWN,
                                message = t.message ?: "Unexpected failure starting Media3 Transformer.",
                            ),
                        )
                    }
                }
            }

            if (!posted && finished.compareAndSet(false, true) && continuation.isActive) {
                continuation.resume(BackendTranscodeOutcome.Cancelled)
            }
        }
    }

    override fun dispose() {
        if (!disposed.compareAndSet(false, true)) {
            return
        }
        synchronized(threadLock) {
            ctrlHandler?.removeCallbacksAndMessages(null)
            ctrlThread?.quitSafely()
            ctrlHandler = null
            ctrlThread = null
        }
    }

    companion object {
        const val VIDEO_CTRL_THREAD_NAME = "AeroShrinkVideoCtrl"
        const val PROGRESS_POLL_INTERVAL_MS = 125L

        @OptIn(UnstableApi::class)
        fun mapExportException(exception: ExportException): BackendTranscodeOutcome.Failed {
            val causeMessage = buildString {
                append(exception.message ?: "ExportException(${exception.errorCode})")
                exception.cause?.message?.let { append(" | cause: ").append(it) }
            }
            val lower = causeMessage.lowercase(Locale.US)
            if (lower.contains("enospc") || lower.contains("no space left")) {
                return BackendTranscodeOutcome.Failed(
                    errorCode = CompressionErrorCode.INSUFFICIENT_STORAGE,
                    message = causeMessage,
                    isEncoderOrFormatFailure = false,
                )
            }

            return when (exception.errorCode) {
                ExportException.ERROR_CODE_IO_NO_PERMISSION -> BackendTranscodeOutcome.Failed(
                    errorCode = CompressionErrorCode.PERMISSION_DENIED,
                    message = causeMessage,
                )
                ExportException.ERROR_CODE_IO_FILE_NOT_FOUND,
                ExportException.ERROR_CODE_DECODER_INIT_FAILED,
                ExportException.ERROR_CODE_DECODING_FAILED,
                ExportException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED -> BackendTranscodeOutcome.Failed(
                    errorCode = CompressionErrorCode.CORRUPTED_INPUT,
                    message = causeMessage,
                )
                ExportException.ERROR_CODE_ENCODER_INIT_FAILED,
                ExportException.ERROR_CODE_ENCODING_FAILED,
                ExportException.ERROR_CODE_ENCODING_FORMAT_UNSUPPORTED -> BackendTranscodeOutcome.Failed(
                    errorCode = CompressionErrorCode.UNSUPPORTED_CODEC,
                    message = causeMessage,
                    isEncoderOrFormatFailure = true,
                )
                ExportException.ERROR_CODE_MUXING_FAILED -> BackendTranscodeOutcome.Failed(
                    errorCode = CompressionErrorCode.OUTPUT_VALIDATION_FAILED,
                    message = causeMessage,
                )
                else -> BackendTranscodeOutcome.Failed(
                    errorCode = CompressionErrorCode.UNKNOWN,
                    message = causeMessage,
                    isEncoderOrFormatFailure = lower.contains("codec") ||
                        lower.contains("hdr") ||
                        lower.contains("color") ||
                        lower.contains("configure"),
                )
            }
        }
    }
}

/**
 * Hardware-accelerated Android video compression engine powered by Jetpack Media3 Transformer.
 * Enforces hardware-only HEVC/AVC selection, orientation-safe resizing, 10-bit HDR / OpenGL SDR
 * tone-mapping, 125 ms monotonic progress throttling, instant cancellation, TargetSize Pass-2
 * overshoot recovery, strict ±0.5s container validation, and <10% Smart Skip.
 */
class HardwareVideoCompressor(
    private val storageGuard: StorageGuard,
    private val thermalMonitor: ThermalMonitor,
    private val transcodeBackend: VideoTranscodeBackend = UnconfiguredVideoTranscodeBackend(),
    private val codecDetector: HardwareCodecCapabilityDetector = HardwareCodecCapabilityDetector(),
    private val probeProvider: VideoProbeProvider = AndroidVideoProbeProvider(),
    private val outputValidator: VideoOutputValidator = AndroidVideoOutputValidator(),
    private val clockMillis: () -> Long = { System.nanoTime() / 1_000_000L },
) {
    constructor(
        applicationContext: Context,
        storageGuard: StorageGuard,
        thermalMonitor: ThermalMonitor,
    ) : this(
        storageGuard = storageGuard,
        thermalMonitor = thermalMonitor,
        transcodeBackend = Media3TransformerBackend(applicationContext.applicationContext),
    )

    private val activeCancelHooks = ConcurrentHashMap<String, () -> Unit>()

    suspend fun compress(
        request: CompressionRequest,
        originalSizeBytes: Long,
        isCancelled: () -> Boolean,
        onProgress: (Double) -> Unit,
        privacyPassthroughOnNoGain: Boolean = false,
    ): CompressionResult {
        val startedAt = clockMillis()
        var winningOutput: File? = null
        val scratchFiles = ArrayList<File>(3)

        try {
            if (isCancelled()) {
                return cancelledResult(request.taskId, originalSizeBytes, elapsedSince(startedAt))
            }

            // 1. Validate OutputFormat & Preset early before touching decoders/codecs.
            codecDetector.validatePresetAndFormat(request.preset, request.outputFormat)?.let { invalid ->
                return failedResult(
                    taskId = request.taskId,
                    originalSizeBytes = originalSizeBytes,
                    durationMs = elapsedSince(startedAt),
                    errorCode = invalid.errorCode,
                    errorMessage = invalid.reason,
                )
            }

            if (request.preset == CompressionPreset.TARGET_SIZE &&
                (request.targetSizeBytes == null || request.targetSizeBytes <= 0L)
            ) {
                return failedResult(
                    taskId = request.taskId,
                    originalSizeBytes = originalSizeBytes,
                    durationMs = elapsedSince(startedAt),
                    errorCode = CompressionErrorCode.CORRUPTED_INPUT,
                    errorMessage = "targetSizeBytes must be > 0 for TARGET_SIZE video preset.",
                )
            }

            // 2. Probe source video metadata, FPS, video/audio bitrates, HDR, GPS, creation time.
            val inputFile = File(request.inputPath)
            val probe = probeProvider.probe(inputFile, originalSizeBytes)
                ?: return failedResult(
                    taskId = request.taskId,
                    originalSizeBytes = originalSizeBytes,
                    durationMs = elapsedSince(startedAt),
                    errorCode = CompressionErrorCode.CORRUPTED_INPUT,
                    errorMessage = "Input file has no readable video track or valid duration/dimensions.",
                )

            if (isCancelled()) {
                return cancelledResult(request.taskId, originalSizeBytes, elapsedSince(startedAt))
            }

            // 3. Select hardware encoder + compute aligned perceptual/targetSize bitrate plan.
            val selection = resolveInitialCodecAndPlan(request, probe, originalSizeBytes)
            when (selection) {
                is InitialPlanSelection.SkipNoGain -> {
                    return skippedNoGainResult(
                        taskId = request.taskId,
                        originalSizeBytes = originalSizeBytes,
                        durationMs = elapsedSince(startedAt),
                        message = selection.reason,
                    )
                }
                is InitialPlanSelection.Failed -> {
                    return failedResult(
                        taskId = request.taskId,
                        originalSizeBytes = originalSizeBytes,
                        durationMs = elapsedSince(startedAt),
                        errorCode = selection.errorCode,
                        errorMessage = selection.reason,
                    )
                }
                is InitialPlanSelection.Ready -> Unit
            }

            var activeCodec = (selection as InitialPlanSelection.Ready).codec
            var activePlan = selection.plan
            var activeHdrStrategy = resolveHdrStrategy(
                preset = request.preset,
                probe = probe,
                codec = activeCodec,
                forceSdrToneMap = false,
            )

            val progressTracker = ThrottledMonotonicProgressEmitter(
                clockMillis = clockMillis,
                minIntervalMs = PROGRESS_EMIT_MIN_INTERVAL_MS,
                downstream = onProgress,
            )
            progressTracker.emitBounded(0.02)

            val pass1Ceiling = if (request.preset == CompressionPreset.TARGET_SIZE) 0.90 else 0.99

            // 4. Execute Pass 1 (with automatic HDR->SDR and AUTO_OPTIMAL HEVC->AVC runtime resilience).
            val pass1Run = executeWithRuntimeFallback(
                request = request,
                inputFile = inputFile,
                probe = probe,
                originalSizeBytes = originalSizeBytes,
                initialCodec = activeCodec,
                initialPlan = activePlan,
                initialHdrStrategy = activeHdrStrategy,
                progressFloor = 0.02,
                progressCeiling = pass1Ceiling,
                progressTracker = progressTracker,
                scratchFiles = scratchFiles,
                isCancelled = isCancelled,
            )

            when (pass1Run) {
                is TranscodePassRun.Cancelled -> {
                    return cancelledResult(request.taskId, originalSizeBytes, elapsedSince(startedAt))
                }
                is TranscodePassRun.ThermalPaused -> {
                    return thermalPausedResult(request.taskId, originalSizeBytes, elapsedSince(startedAt))
                }
                is TranscodePassRun.Failed -> {
                    return failedResult(
                        taskId = request.taskId,
                        originalSizeBytes = originalSizeBytes,
                        durationMs = elapsedSince(startedAt),
                        errorCode = pass1Run.errorCode,
                        errorMessage = pass1Run.message,
                    )
                }
                is TranscodePassRun.Succeeded -> {
                    activeCodec = pass1Run.codec
                    activePlan = pass1Run.plan
                    activeHdrStrategy = pass1Run.hdrStrategy
                }
            }

            var candidateFile = (pass1Run as TranscodePassRun.Succeeded).outputFile

            // 5. TargetSize Pass-2 Overshoot Retry (Max 1 Retry).
            if (request.preset == CompressionPreset.TARGET_SIZE) {
                val targetBytes = request.targetSizeBytes!!
                val pass1Bytes = candidateFile.length()
                if (pass1Bytes > targetBytes) {
                    // Delete Pass 1 temp file IMMEDIATELY before starting Pass 2.
                    runCatching { candidateFile.delete() }

                    if (isCancelled()) {
                        return cancelledResult(request.taskId, originalSizeBytes, elapsedSince(startedAt))
                    }
                    if (isThermalSevereOrCritical()) {
                        return thermalPausedResult(request.taskId, originalSizeBytes, elapsedSince(startedAt))
                    }

                    val pass2PlanOutcome = VideoBitratePlanner.replanTargetSizePass2(
                        pass1Plan = activePlan,
                        probe = probe,
                        targetSizeBytes = targetBytes,
                        pass1Bytes = pass1Bytes,
                        maxDimensionPx = request.maxDimensionPx,
                        widthAlignment = activeCodec.widthAlignment,
                        heightAlignment = activeCodec.heightAlignment,
                    )
                    val pass2Plan = when (pass2PlanOutcome) {
                        is VideoPlanOutcome.Ready -> pass2PlanOutcome.plan
                        is VideoPlanOutcome.Failed -> return failedResult(
                            taskId = request.taskId,
                            originalSizeBytes = originalSizeBytes,
                            durationMs = elapsedSince(startedAt),
                            errorCode = pass2PlanOutcome.errorCode,
                            errorMessage = pass2PlanOutcome.reason,
                        )
                        is VideoPlanOutcome.SkipNoGain -> return skippedNoGainResult(
                            taskId = request.taskId,
                            originalSizeBytes = originalSizeBytes,
                            durationMs = elapsedSince(startedAt),
                            message = pass2PlanOutcome.reason,
                        )
                    }

                    val pass2CodecCheck = codecDetector.selectCodecForMimeType(
                        mimeType = pass2Plan.videoMimeType,
                        targetWidth = pass2Plan.targetDisplayWidth,
                        targetHeight = pass2Plan.targetDisplayHeight,
                        usedAutoFallbackToAvc = activeCodec.usedAutoFallbackToAvc,
                    )
                    val pass2Codec = when (pass2CodecCheck) {
                        is CodecSelectionOutcome.Supported -> pass2CodecCheck.codec
                        is CodecSelectionOutcome.Unsupported -> return failedResult(
                            taskId = request.taskId,
                            originalSizeBytes = originalSizeBytes,
                            durationMs = elapsedSince(startedAt),
                            errorCode = CompressionErrorCode.OUTPUT_VALIDATION_FAILED,
                            errorMessage = pass2CodecCheck.reason,
                        )
                    }

                    val pass2File = storageGuard.createTempOutputFile(request.taskId, MP4_EXTENSION)
                    scratchFiles.add(pass2File)

                    val pass2Outcome = runSingleBackendTranscode(
                        spec = VideoTranscodeJobSpec(
                            taskId = request.taskId,
                            inputFile = inputFile,
                            outputFile = pass2File,
                            probe = probe,
                            plan = pass2Plan,
                            selectedCodec = pass2Codec,
                            hdrStrategy = activeHdrStrategy,
                            stripPrivacyMetadata = request.stripPrivacyMetadata,
                        ),
                        progressFloor = 0.90,
                        progressCeiling = 0.99,
                        progressTracker = progressTracker,
                    )

                    when (pass2Outcome) {
                        is BackendTranscodeOutcome.Cancelled -> {
                            runCatching { pass2File.delete() }
                            return cancelledResult(request.taskId, originalSizeBytes, elapsedSince(startedAt))
                        }
                        is BackendTranscodeOutcome.Failed -> {
                            runCatching { pass2File.delete() }
                            return failedResult(
                                taskId = request.taskId,
                                originalSizeBytes = originalSizeBytes,
                                durationMs = elapsedSince(startedAt),
                                errorCode = pass2Outcome.errorCode,
                                errorMessage = pass2Outcome.message,
                            )
                        }
                        is BackendTranscodeOutcome.Completed -> Unit
                    }

                    if (pass2File.length() > targetBytes) {
                        val overshootBytes = pass2File.length()
                        runCatching { pass2File.delete() }
                        return failedResult(
                            taskId = request.taskId,
                            originalSizeBytes = originalSizeBytes,
                            durationMs = elapsedSince(startedAt),
                            errorCode = CompressionErrorCode.OUTPUT_VALIDATION_FAILED,
                            errorMessage = "TargetSize Pass 2 output ($overshootBytes bytes) still exceeded target ($targetBytes bytes).",
                        )
                    }
                    candidateFile = pass2File
                }
            }

            if (isCancelled()) {
                runCatching { candidateFile.delete() }
                return cancelledResult(request.taskId, originalSizeBytes, elapsedSince(startedAt))
            }

            // 6. Strict Post-Encode Container & Duration (±0.5s) Validation.
            val sourceTrackDurationMs = probe.videoTrackDurationMs.takeIf { it > 0L } ?: probe.durationMs
            val validationError = validateEncodedOutput(
                outputFile = candidateFile,
                sourceTrackDurationMs = sourceTrackDurationMs,
                muteAudioRequested = request.muteAudio,
            )
            if (validationError != null) {
                runCatching { candidateFile.delete() }
                return failedResult(
                    taskId = request.taskId,
                    originalSizeBytes = originalSizeBytes,
                    durationMs = elapsedSince(startedAt),
                    errorCode = CompressionErrorCode.OUTPUT_VALIDATION_FAILED,
                    errorMessage = validationError,
                )
            }

            val compressedSizeBytes = candidateFile.length()

            // 7. Smart Skip Rule (< 10% gain), bypassed for TARGET_SIZE or intentional audio mute.
            val bypassSmartSkip = request.preset == CompressionPreset.TARGET_SIZE ||
                (request.muteAudio && probe.hasAudio && compressedSizeBytes <= originalSizeBytes)
            if (!bypassSmartSkip && PerceptualImageCompressor.shouldSmartSkip(originalSizeBytes, compressedSizeBytes)) {
                if (privacyPassthroughOnNoGain &&
                    request.stripPrivacyMetadata &&
                    VideoMetadataHelper.isOutputPrivacyStripped(candidateFile) &&
                    compressedSizeBytes <= originalSizeBytes
                ) {
                    winningOutput = candidateFile
                    progressTracker.emitFinalComplete()
                    return CompressionResult(
                        taskId = request.taskId,
                        status = CompressionStatus.SUCCESS,
                        originalSizeBytes = originalSizeBytes,
                        compressedSizeBytes = compressedSizeBytes,
                        durationMs = elapsedSince(startedAt),
                        errorCode = CompressionErrorCode.NONE,
                        outputTempPath = candidateFile.absolutePath,
                        outputMimeType = MimeTypes.VIDEO_MP4,
                        errorMessage = null,
                    )
                }
                runCatching { candidateFile.delete() }
                return skippedNoGainResult(
                    taskId = request.taskId,
                    originalSizeBytes = originalSizeBytes,
                    durationMs = elapsedSince(startedAt),
                    message = "Savings below 10% threshold; keeping original video untouched.",
                )
            }

            if (isCancelled()) {
                runCatching { candidateFile.delete() }
                return cancelledResult(request.taskId, originalSizeBytes, elapsedSince(startedAt))
            }

            winningOutput = candidateFile
            progressTracker.emitFinalComplete()
            return CompressionResult(
                taskId = request.taskId,
                status = CompressionStatus.SUCCESS,
                originalSizeBytes = originalSizeBytes,
                compressedSizeBytes = compressedSizeBytes,
                durationMs = elapsedSince(startedAt),
                errorCode = CompressionErrorCode.NONE,
                outputTempPath = candidateFile.absolutePath,
                outputMimeType = MimeTypes.VIDEO_MP4,
                errorMessage = null,
            )
        } catch (ce: CancellationException) {
            throw ce
        } catch (sec: SecurityException) {
            return failedResult(
                taskId = request.taskId,
                originalSizeBytes = originalSizeBytes,
                durationMs = elapsedSince(startedAt),
                errorCode = CompressionErrorCode.PERMISSION_DENIED,
                errorMessage = sec.message ?: "Permission denied during video compression.",
            )
        } catch (ioe: IOException) {
            val lower = (ioe.message ?: "").lowercase(Locale.US)
            val code = if (lower.contains("enospc") || lower.contains("no space left")) {
                CompressionErrorCode.INSUFFICIENT_STORAGE
            } else {
                CompressionErrorCode.OUTPUT_VALIDATION_FAILED
            }
            return failedResult(
                taskId = request.taskId,
                originalSizeBytes = originalSizeBytes,
                durationMs = elapsedSince(startedAt),
                errorCode = code,
                errorMessage = ioe.message ?: "I/O failure during video compression.",
            )
        } catch (oom: OutOfMemoryError) {
            return failedResult(
                taskId = request.taskId,
                originalSizeBytes = originalSizeBytes,
                durationMs = elapsedSince(startedAt),
                errorCode = CompressionErrorCode.UNKNOWN,
                errorMessage = oom.message ?: "Out of memory during video compression.",
            )
        } catch (t: Throwable) {
            return failedResult(
                taskId = request.taskId,
                originalSizeBytes = originalSizeBytes,
                durationMs = elapsedSince(startedAt),
                errorCode = CompressionErrorCode.UNKNOWN,
                errorMessage = t.message ?: "Unexpected error during video compression.",
            )
        } finally {
            activeCancelHooks.remove(request.taskId)
            for (file in scratchFiles) {
                if (winningOutput == null || file.absolutePath != winningOutput.absolutePath) {
                    runCatching { file.delete() }
                }
            }
            if (winningOutput == null) {
                runCatching { storageGuard.cleanupTaskFiles(request.taskId) }
            }
        }
    }

    /**
     * Immediately aborts an in-flight hardware video transcode if [taskId] is active.
     */
    fun cancel(taskId: String) {
        activeCancelHooks.remove(taskId)?.invoke()
    }

    fun dispose() {
        val hooks = activeCancelHooks.values.toList()
        activeCancelHooks.clear()
        for (hook in hooks) {
            runCatching { hook.invoke() }
        }
        transcodeBackend.dispose()
    }

    private suspend fun executeWithRuntimeFallback(
        request: CompressionRequest,
        inputFile: File,
        probe: VideoSourceProbe,
        originalSizeBytes: Long,
        initialCodec: SelectedHardwareCodec,
        initialPlan: VideoEncodePlan,
        initialHdrStrategy: VideoHdrStrategy,
        progressFloor: Double,
        progressCeiling: Double,
        progressTracker: ThrottledMonotonicProgressEmitter,
        scratchFiles: MutableList<File>,
        isCancelled: () -> Boolean,
    ): TranscodePassRun {
        val attempt1File = storageGuard.createTempOutputFile(request.taskId, MP4_EXTENSION)
        scratchFiles.add(attempt1File)

        val outcome1 = runSingleBackendTranscode(
            spec = VideoTranscodeJobSpec(
                taskId = request.taskId,
                inputFile = inputFile,
                outputFile = attempt1File,
                probe = probe,
                plan = initialPlan,
                selectedCodec = initialCodec,
                hdrStrategy = initialHdrStrategy,
                stripPrivacyMetadata = request.stripPrivacyMetadata,
            ),
            progressFloor = progressFloor,
            progressCeiling = progressCeiling,
            progressTracker = progressTracker,
        )

        when (outcome1) {
            is BackendTranscodeOutcome.Completed -> {
                return TranscodePassRun.Succeeded(attempt1File, initialCodec, initialPlan, initialHdrStrategy)
            }
            is BackendTranscodeOutcome.Cancelled -> {
                runCatching { attempt1File.delete() }
                return TranscodePassRun.Cancelled
            }
            is BackendTranscodeOutcome.Failed -> {
                runCatching { attempt1File.delete() }
                if (isCancelled()) {
                    return TranscodePassRun.Cancelled
                }
                if (isThermalSevereOrCritical()) {
                    return TranscodePassRun.ThermalPaused
                }

                // API 26-28 lacks OpenGL HDR->SDR tone-mapping; map HDR failure cleanly to UNSUPPORTED_CODEC.
                if (probe.isHdrSource && codecDetector.sdkInt < Build.VERSION_CODES.Q) {
                    return TranscodePassRun.Failed(
                        errorCode = CompressionErrorCode.UNSUPPORTED_CODEC,
                        message = "10-bit HDR transcoding/tone-mapping requires Android 10+ (API 29+) hardware support.",
                    )
                }

                if (!outcome1.isEncoderOrFormatFailure) {
                    return TranscodePassRun.Failed(outcome1.errorCode, outcome1.message)
                }

                // Runtime Fallback A: If KEEP_HDR_10BIT failed on API 29+, retry with OpenGL SDR tone-map.
                if (initialHdrStrategy == VideoHdrStrategy.KEEP_HDR_10BIT &&
                    codecDetector.sdkInt >= Build.VERSION_CODES.Q
                ) {
                    val sdrStrategy = VideoHdrStrategy.TONE_MAP_HDR_TO_SDR_OPENGL
                    val hdrFallbackFile = storageGuard.createTempOutputFile(request.taskId, MP4_EXTENSION)
                    scratchFiles.add(hdrFallbackFile)
                    val hdrFallbackOutcome = runSingleBackendTranscode(
                        spec = VideoTranscodeJobSpec(
                            taskId = request.taskId,
                            inputFile = inputFile,
                            outputFile = hdrFallbackFile,
                            probe = probe,
                            plan = initialPlan,
                            selectedCodec = initialCodec,
                            hdrStrategy = sdrStrategy,
                            stripPrivacyMetadata = request.stripPrivacyMetadata,
                        ),
                        progressFloor = progressFloor,
                        progressCeiling = progressCeiling,
                        progressTracker = progressTracker,
                    )
                    when (hdrFallbackOutcome) {
                        is BackendTranscodeOutcome.Completed -> {
                            return TranscodePassRun.Succeeded(hdrFallbackFile, initialCodec, initialPlan, sdrStrategy)
                        }
                        is BackendTranscodeOutcome.Cancelled -> {
                            runCatching { hdrFallbackFile.delete() }
                            return TranscodePassRun.Cancelled
                        }
                        is BackendTranscodeOutcome.Failed -> {
                            runCatching { hdrFallbackFile.delete() }
                            if (!hdrFallbackOutcome.isEncoderOrFormatFailure ||
                                request.outputFormat != OutputFormat.AUTO_OPTIMAL ||
                                !initialPlan.videoMimeType.equals(MimeTypes.VIDEO_H265, ignoreCase = true)
                            ) {
                                return TranscodePassRun.Failed(
                                    hdrFallbackOutcome.errorCode,
                                    hdrFallbackOutcome.message,
                                )
                            }
                        }
                    }
                }

                // Runtime Fallback B: Only when AUTO_OPTIMAL was requested and HEVC failed at runtime,
                // fallback once to hardware AVC (H.264) + SDR tone-map if needed.
                if (request.outputFormat == OutputFormat.AUTO_OPTIMAL &&
                    initialPlan.videoMimeType.equals(MimeTypes.VIDEO_H265, ignoreCase = true)
                ) {
                    if (isCancelled()) return TranscodePassRun.Cancelled
                    if (isThermalSevereOrCritical()) return TranscodePassRun.ThermalPaused

                    val avcSelection = planForSingleMimeType(
                        request = request,
                        probe = probe,
                        originalSizeBytes = originalSizeBytes,
                        mimeType = MimeTypes.VIDEO_H264,
                        usedAutoFallbackToAvc = true,
                    )
                    if (avcSelection is InitialPlanSelection.Ready) {
                        val avcHdr = resolveHdrStrategy(
                            preset = request.preset,
                            probe = probe,
                            codec = avcSelection.codec,
                            forceSdrToneMap = true,
                        )
                        val avcFile = storageGuard.createTempOutputFile(request.taskId, MP4_EXTENSION)
                        scratchFiles.add(avcFile)
                        val avcOutcome = runSingleBackendTranscode(
                            spec = VideoTranscodeJobSpec(
                                taskId = request.taskId,
                                inputFile = inputFile,
                                outputFile = avcFile,
                                probe = probe,
                                plan = avcSelection.plan,
                                selectedCodec = avcSelection.codec,
                                hdrStrategy = avcHdr,
                                stripPrivacyMetadata = request.stripPrivacyMetadata,
                            ),
                            progressFloor = progressFloor,
                            progressCeiling = progressCeiling,
                            progressTracker = progressTracker,
                        )
                        return when (avcOutcome) {
                            is BackendTranscodeOutcome.Completed ->
                                TranscodePassRun.Succeeded(avcFile, avcSelection.codec, avcSelection.plan, avcHdr)
                            is BackendTranscodeOutcome.Cancelled -> {
                                runCatching { avcFile.delete() }
                                TranscodePassRun.Cancelled
                            }
                            is BackendTranscodeOutcome.Failed -> {
                                runCatching { avcFile.delete() }
                                TranscodePassRun.Failed(avcOutcome.errorCode, avcOutcome.message)
                            }
                        }
                    }
                }

                return TranscodePassRun.Failed(outcome1.errorCode, outcome1.message)
            }
        }
    }

    private suspend fun runSingleBackendTranscode(
        spec: VideoTranscodeJobSpec,
        progressFloor: Double,
        progressCeiling: Double,
        progressTracker: ThrottledMonotonicProgressEmitter,
    ): BackendTranscodeOutcome {
        val span = (progressCeiling - progressFloor).coerceAtLeast(0.0)
        return try {
            transcodeBackend.transcode(
                spec = spec,
                onProgress = { backendFraction ->
                    val clamped = backendFraction.coerceIn(0.0, 1.0)
                    progressTracker.emitBounded(progressFloor + clamped * span)
                },
                registerCancelHook = { hook ->
                    activeCancelHooks[spec.taskId] = hook
                },
            )
        } finally {
            activeCancelHooks.remove(spec.taskId)
        }
    }

    private fun resolveInitialCodecAndPlan(
        request: CompressionRequest,
        probe: VideoSourceProbe,
        originalSizeBytes: Long,
    ): InitialPlanSelection {
        val candidateMimes = codecDetector.candidateMimeTypes(request.preset, request.outputFormat)
        if (candidateMimes.isEmpty()) {
            return InitialPlanSelection.Failed(
                errorCode = CompressionErrorCode.UNSUPPORTED_CODEC,
                reason = "Unsupported preset/outputFormat (${request.preset.name} / ${request.outputFormat.name}) for video.",
            )
        }

        var lastFailureReason = "No compatible hardware video encoder available."
        for ((index, mime) in candidateMimes.withIndex()) {
            val candidateOutcome = planForSingleMimeType(
                request = request,
                probe = probe,
                originalSizeBytes = originalSizeBytes,
                mimeType = mime,
                usedAutoFallbackToAvc = request.outputFormat == OutputFormat.AUTO_OPTIMAL && index > 0,
            )
            when (candidateOutcome) {
                is InitialPlanSelection.Ready -> return candidateOutcome
                is InitialPlanSelection.SkipNoGain -> return candidateOutcome
                is InitialPlanSelection.Failed -> {
                    // Non-codec planning failures (e.g. targetSize <= 0 or < 64kbps) abort immediately.
                    if (candidateOutcome.errorCode != CompressionErrorCode.UNSUPPORTED_CODEC) {
                        return candidateOutcome
                    }
                    lastFailureReason = candidateOutcome.reason
                }
            }
        }

        return InitialPlanSelection.Failed(
            errorCode = CompressionErrorCode.UNSUPPORTED_CODEC,
            reason = lastFailureReason,
        )
    }

    private fun planForSingleMimeType(
        request: CompressionRequest,
        probe: VideoSourceProbe,
        originalSizeBytes: Long,
        mimeType: String,
        usedAutoFallbackToAvc: Boolean,
    ): InitialPlanSelection {
        val encoders = codecDetector.findHardwareEncoders(mimeType)
        if (encoders.isEmpty()) {
            // Still run planner first when TARGET_SIZE might short-circuit as SkipNoGain or InvalidInput.
            val dryRunPlan = VideoBitratePlanner.plan(
                request = request,
                probe = probe,
                originalSizeBytes = originalSizeBytes,
                videoMimeType = mimeType,
            )
            if (dryRunPlan is VideoPlanOutcome.SkipNoGain) {
                return InitialPlanSelection.SkipNoGain(dryRunPlan.reason)
            }
            if (dryRunPlan is VideoPlanOutcome.Failed &&
                dryRunPlan.errorCode != CompressionErrorCode.UNSUPPORTED_CODEC
            ) {
                return InitialPlanSelection.Failed(dryRunPlan.errorCode, dryRunPlan.reason)
            }
            return InitialPlanSelection.Failed(
                errorCode = CompressionErrorCode.UNSUPPORTED_CODEC,
                reason = "No hardware encoder available for $mimeType.",
            )
        }

        for ((descriptor, capability) in encoders) {
            val planOutcome = VideoBitratePlanner.plan(
                request = request,
                probe = probe,
                originalSizeBytes = originalSizeBytes,
                videoMimeType = mimeType,
                widthAlignment = capability.normalizedWidthAlignment(),
                heightAlignment = capability.normalizedHeightAlignment(),
            )
            when (planOutcome) {
                is VideoPlanOutcome.SkipNoGain -> return InitialPlanSelection.SkipNoGain(planOutcome.reason)
                is VideoPlanOutcome.Failed -> return InitialPlanSelection.Failed(
                    errorCode = planOutcome.errorCode,
                    reason = planOutcome.reason,
                )
                is VideoPlanOutcome.Ready -> {
                    val plan = planOutcome.plan
                    if (capability.isSizeSupported(plan.targetDisplayWidth, plan.targetDisplayHeight)) {
                        return InitialPlanSelection.Ready(
                            codec = SelectedHardwareCodec(
                                encoderName = descriptor.name,
                                mimeType = capability.mimeType,
                                widthAlignment = capability.normalizedWidthAlignment(),
                                heightAlignment = capability.normalizedHeightAlignment(),
                                supportsHdr10Bit = capability.supportsHevc10BitHdr(),
                                usedAutoFallbackToAvc = usedAutoFallbackToAvc,
                            ),
                            plan = plan,
                        )
                    }
                }
            }
        }

        return InitialPlanSelection.Failed(
            errorCode = CompressionErrorCode.UNSUPPORTED_CODEC,
            reason = "Hardware $mimeType encoder does not support target video dimensions.",
        )
    }

    private fun resolveHdrStrategy(
        preset: CompressionPreset,
        probe: VideoSourceProbe,
        codec: SelectedHardwareCodec,
        forceSdrToneMap: Boolean,
    ): VideoHdrStrategy {
        if (!probe.isHdrSource) {
            return VideoHdrStrategy.SDR_PASS_THROUGH
        }
        if (codecDetector.sdkInt < Build.VERSION_CODES.Q) {
            return VideoHdrStrategy.KEEP_HDR_10BIT
        }
        val keepEligiblePreset = preset == CompressionPreset.MAX_CLARITY || preset == CompressionPreset.SMART_BALANCE
        val keepEligibleCodec = codec.mimeType.equals(MimeTypes.VIDEO_H265, ignoreCase = true) && codec.supportsHdr10Bit
        return if (!forceSdrToneMap && keepEligiblePreset && keepEligibleCodec) {
            VideoHdrStrategy.KEEP_HDR_10BIT
        } else {
            VideoHdrStrategy.TONE_MAP_HDR_TO_SDR_OPENGL
        }
    }

    private fun validateEncodedOutput(
        outputFile: File,
        sourceTrackDurationMs: Long,
        muteAudioRequested: Boolean,
    ): String? {
        val inspection = if (outputFile.exists() && outputFile.length() > 0L) {
            outputValidator.inspect(outputFile)
        } else {
            null
        }
        val reading = inspection?.reading ?: inspection?.let {
            VideoOutputDurationPolicy.Reading(
                extractorHasVideo = it.hasVideo,
                extractorWidth = it.width,
                extractorHeight = it.height,
                extractorDurationMs = it.durationMs,
                extractorHasAudio = it.hasAudio,
            )
        }
        return VideoOutputDurationPolicy.validationError(
            outputExists = outputFile.exists(),
            outputLength = outputFile.length(),
            reading = reading,
            sourceTrackDurationMs = sourceTrackDurationMs,
            muteAudioRequested = muteAudioRequested,
        )
    }

    private fun isThermalSevereOrCritical(): Boolean {
        return when (thermalMonitor.currentThermalLevel()) {
            DeviceThermalLevel.SERIOUS, DeviceThermalLevel.CRITICAL -> true
            DeviceThermalLevel.NOMINAL, DeviceThermalLevel.FAIR -> false
        }
    }

    private fun elapsedSince(startedAt: Long): Long = (clockMillis() - startedAt).coerceAtLeast(0L)

    private fun skippedNoGainResult(
        taskId: String,
        originalSizeBytes: Long,
        durationMs: Long,
        message: String,
    ): CompressionResult {
        return CompressionResult(
            taskId = taskId,
            status = CompressionStatus.SKIPPED_NO_GAIN,
            originalSizeBytes = originalSizeBytes,
            compressedSizeBytes = 0L,
            durationMs = durationMs,
            errorCode = CompressionErrorCode.NONE,
            outputTempPath = null,
            outputMimeType = null,
            errorMessage = message,
        )
    }

    private fun cancelledResult(
        taskId: String,
        originalSizeBytes: Long,
        durationMs: Long,
    ): CompressionResult {
        return CompressionResult(
            taskId = taskId,
            status = CompressionStatus.CANCELLED,
            originalSizeBytes = originalSizeBytes,
            compressedSizeBytes = 0L,
            durationMs = durationMs,
            errorCode = CompressionErrorCode.NONE,
            outputTempPath = null,
            outputMimeType = null,
            errorMessage = "Video compression cancelled.",
        )
    }

    private fun thermalPausedResult(
        taskId: String,
        originalSizeBytes: Long,
        durationMs: Long,
    ): CompressionResult {
        return CompressionResult(
            taskId = taskId,
            status = CompressionStatus.THERMAL_PAUSED,
            originalSizeBytes = originalSizeBytes,
            compressedSizeBytes = 0L,
            durationMs = durationMs,
            errorCode = CompressionErrorCode.THERMAL_THROTTLED,
            outputTempPath = null,
            outputMimeType = null,
            errorMessage = "Paused hardware video compression due to severe device thermal state.",
        )
    }

    private fun failedResult(
        taskId: String,
        originalSizeBytes: Long,
        durationMs: Long,
        errorCode: CompressionErrorCode,
        errorMessage: String,
    ): CompressionResult {
        return CompressionResult(
            taskId = taskId,
            status = CompressionStatus.FAILED,
            originalSizeBytes = originalSizeBytes,
            compressedSizeBytes = 0L,
            durationMs = durationMs,
            errorCode = errorCode,
            outputTempPath = null,
            outputMimeType = null,
            errorMessage = errorMessage,
        )
    }

    private sealed class InitialPlanSelection {
        data class Ready(
            val codec: SelectedHardwareCodec,
            val plan: VideoEncodePlan,
        ) : InitialPlanSelection()

        data class SkipNoGain(val reason: String) : InitialPlanSelection()
        data class Failed(
            val errorCode: CompressionErrorCode,
            val reason: String,
        ) : InitialPlanSelection()
    }

    private sealed class TranscodePassRun {
        data class Succeeded(
            val outputFile: File,
            val codec: SelectedHardwareCodec,
            val plan: VideoEncodePlan,
            val hdrStrategy: VideoHdrStrategy,
        ) : TranscodePassRun()

        data object Cancelled : TranscodePassRun()
        data object ThermalPaused : TranscodePassRun()
        data class Failed(
            val errorCode: CompressionErrorCode,
            val message: String,
        ) : TranscodePassRun()
    }

    private class ThrottledMonotonicProgressEmitter(
        private val clockMillis: () -> Long,
        private val minIntervalMs: Long,
        private val downstream: (Double) -> Unit,
    ) {
        private var highestProgress = 0.0
        private var lastEmitAtMs = Long.MIN_VALUE

        @Synchronized
        fun emitBounded(rawProgress: Double) {
            val clamped = rawProgress.coerceIn(0.0, 0.99)
            if (clamped < highestProgress + MIN_PROGRESS_STEP) {
                return
            }
            val now = clockMillis()
            if (lastEmitAtMs != Long.MIN_VALUE && now - lastEmitAtMs < minIntervalMs) {
                return
            }
            highestProgress = clamped
            lastEmitAtMs = now
            downstream(clamped)
        }

        @Synchronized
        fun emitFinalComplete() {
            highestProgress = 1.0
            lastEmitAtMs = clockMillis()
            downstream(1.0)
        }

        companion object {
            private const val MIN_PROGRESS_STEP = 0.01
        }
    }

    companion object {
        const val MP4_EXTENSION = "mp4"
        const val MAX_DURATION_DRIFT_MS = 500L
        const val PROGRESS_EMIT_MIN_INTERVAL_MS = 125L
    }
}
