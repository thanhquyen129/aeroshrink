package com.tbapp.aeroshrink.engine.image

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ColorSpace
import android.graphics.ImageDecoder
import android.os.Build
import com.tbapp.aeroshrink.bridge.CompressionErrorCode
import com.tbapp.aeroshrink.bridge.CompressionPreset
import com.tbapp.aeroshrink.bridge.CompressionRequest
import com.tbapp.aeroshrink.bridge.CompressionResult
import com.tbapp.aeroshrink.bridge.CompressionStatus
import com.tbapp.aeroshrink.bridge.MediaType
import com.tbapp.aeroshrink.bridge.OutputFormat
import com.tbapp.aeroshrink.engine.common.StorageGuard
import com.tbapp.aeroshrink.engine.metadata.MetadataHandler
import java.io.File
import java.io.FileOutputStream
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

enum class EncodedImageFormat(
    val extension: String,
    val mimeType: String,
) {
    JPEG("jpg", "image/jpeg"),
    WEBP("webp", "image/webp"),
}

data class ImageSourceProbe(
    val width: Int,
    val height: Int,
    val hasAlpha: Boolean,
    val isJpegWithIcc: Boolean,
    val jpegIccChunks: List<ByteArray>,
)

data class EncodedImageAttempt(
    val width: Int,
    val height: Int,
    val sizeBytes: Long,
    val pixelsAlreadyOriented: Boolean,
)

interface ImageFrameEncoder {
    fun probeSource(sourceFile: File): ImageSourceProbe?
    fun encodeToFile(
        sourceFile: File,
        destFile: File,
        probe: ImageSourceProbe,
        targetFormat: EncodedImageFormat,
        maxLongEdgePx: Int?,
        quality: Int,
        stripPrivacyMetadata: Boolean,
    ): EncodedImageAttempt?

    fun validateOutputImage(outputFile: File): Boolean
}

class AndroidImageFrameEncoder : ImageFrameEncoder {

    override fun probeSource(sourceFile: File): ImageSourceProbe? {
        val jpegIccChunks = MetadataHandler.extractJpegIccProfileChunks(sourceFile)
        val isJpegWithIcc = jpegIccChunks.isNotEmpty()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            return try {
                var width = 0
                var height = 0
                var hasAlpha = false
                val source = ImageDecoder.createSource(sourceFile)
                val probeBitmap = ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
                    width = info.size.width
                    height = info.size.height
                    decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                    // Decode tiny 1x1 thumbnail only to inspect alpha cleanly if needed.
                    decoder.setTargetSize(1, 1)
                }
                try {
                    hasAlpha = probeBitmap.hasAlpha()
                } finally {
                    probeBitmap.recycle()
                }
                if (width <= 0 || height <= 0) null
                else ImageSourceProbe(
                    width = width,
                    height = height,
                    hasAlpha = hasAlpha,
                    isJpegWithIcc = isJpegWithIcc,
                    jpegIccChunks = jpegIccChunks,
                )
            } catch (_: Throwable) {
                probeWithBitmapFactory(sourceFile, isJpegWithIcc, jpegIccChunks)
            }
        }
        return probeWithBitmapFactory(sourceFile, isJpegWithIcc, jpegIccChunks)
    }

    private fun probeWithBitmapFactory(
        sourceFile: File,
        isJpegWithIcc: Boolean,
        jpegIccChunks: List<ByteArray>,
    ): ImageSourceProbe? {
        val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(sourceFile.absolutePath, opts)
        if (opts.outWidth <= 0 || opts.outHeight <= 0) {
            return null
        }
        val mime = (opts.outMimeType ?: "").lowercase()
        val hasAlpha = mime.contains("png") || mime.contains("webp")
        return ImageSourceProbe(
            width = opts.outWidth,
            height = opts.outHeight,
            hasAlpha = hasAlpha,
            isJpegWithIcc = isJpegWithIcc,
            jpegIccChunks = jpegIccChunks,
        )
    }

    override fun encodeToFile(
        sourceFile: File,
        destFile: File,
        probe: ImageSourceProbe,
        targetFormat: EncodedImageFormat,
        maxLongEdgePx: Int?,
        quality: Int,
        stripPrivacyMetadata: Boolean,
    ): EncodedImageAttempt? {
        var bitmap: Bitmap? = null
        var pixelsAlreadyOriented = false
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                val decoded = decodeWithImageDecoder(
                    sourceFile = sourceFile,
                    probe = probe,
                    targetFormat = targetFormat,
                    maxLongEdgePx = maxLongEdgePx,
                )
                bitmap = decoded.first
                pixelsAlreadyOriented = decoded.second
            } else {
                bitmap = decodeWithBitmapFactory(
                    sourceFile = sourceFile,
                    probe = probe,
                    maxLongEdgePx = maxLongEdgePx,
                )
                pixelsAlreadyOriented = false
            }

            val targetBitmap = bitmap ?: return null
            if (targetBitmap.width <= 0 || targetBitmap.height <= 0) {
                return null
            }

            val compressFormat = when (targetFormat) {
                EncodedImageFormat.JPEG -> Bitmap.CompressFormat.JPEG
                EncodedImageFormat.WEBP -> if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    Bitmap.CompressFormat.WEBP_LOSSY
                } else {
                    @Suppress("DEPRECATION")
                    Bitmap.CompressFormat.WEBP
                }
            }

            FileOutputStream(destFile).use { out ->
                val ok = targetBitmap.compress(compressFormat, quality.coerceIn(1, 100), out)
                out.flush()
                if (!ok) {
                    return null
                }
            }

            val iccChunks = if (targetFormat == EncodedImageFormat.JPEG && probe.isJpegWithIcc) {
                probe.jpegIccChunks
            } else {
                emptyList()
            }
            MetadataHandler.applyMetadata(
                sourceFile = sourceFile,
                destFile = destFile,
                stripPrivacyMetadata = stripPrivacyMetadata,
                pixelsAlreadyOriented = pixelsAlreadyOriented,
                cachedJpegIccChunks = iccChunks,
            )

            return EncodedImageAttempt(
                width = targetBitmap.width,
                height = targetBitmap.height,
                sizeBytes = destFile.length(),
                pixelsAlreadyOriented = pixelsAlreadyOriented,
            )
        } catch (_: OutOfMemoryError) {
            return null
        } catch (_: Throwable) {
            return null
        } finally {
            bitmap?.recycle()
        }
    }

    override fun validateOutputImage(outputFile: File): Boolean {
        if (!outputFile.exists() || outputFile.length() <= 0L) return false
        val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(outputFile.absolutePath, opts)
        return opts.outWidth > 0 && opts.outHeight > 0
    }

    private fun decodeWithImageDecoder(
        sourceFile: File,
        probe: ImageSourceProbe,
        targetFormat: EncodedImageFormat,
        maxLongEdgePx: Int?,
    ): Pair<Bitmap, Boolean> {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            throw IllegalStateException("ImageDecoder requires API 28+")
        }
        val source = ImageDecoder.createSource(sourceFile)
        val bitmap = ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            val (targetW, targetH) = computeTargetDimensions(
                srcWidth = info.size.width,
                srcHeight = info.size.height,
                maxLongEdgePx = maxLongEdgePx,
            )
            if (targetW != info.size.width || targetH != info.size.height) {
                decoder.setTargetSize(targetW, targetH)
            }
            // Only keep non-sRGB color space when source is JPEG with APP2 ICC chunks and output is JPEG.
            val keepWideColor = probe.isJpegWithIcc && targetFormat == EncodedImageFormat.JPEG
            if (!keepWideColor && info.colorSpace != null && info.colorSpace != ColorSpace.get(ColorSpace.Named.SRGB)) {
                decoder.setTargetColorSpace(ColorSpace.get(ColorSpace.Named.SRGB))
            }
        }
        return bitmap to true
    }

    private fun decodeWithBitmapFactory(
        sourceFile: File,
        probe: ImageSourceProbe,
        maxLongEdgePx: Int?,
    ): Bitmap? {
        val (targetW, targetH) = computeTargetDimensions(
            srcWidth = probe.width,
            srcHeight = probe.height,
            maxLongEdgePx = maxLongEdgePx,
        )
        val sampleSize = computeInSampleSize(probe.width, probe.height, targetW, targetH)
        val opts = BitmapFactory.Options().apply {
            inSampleSize = sampleSize
            inPreferredConfig = Bitmap.Config.ARGB_8888
            inMutable = false
        }
        val sampled = BitmapFactory.decodeFile(sourceFile.absolutePath, opts) ?: return null
        val sampledLongEdge = max(sampled.width, sampled.height)
        val desiredLongEdge = max(targetW, targetH)
        if (maxLongEdgePx != null && sampledLongEdge > desiredLongEdge) {
            val scaled = Bitmap.createScaledBitmap(sampled, targetW, targetH, true)
            if (scaled !== sampled) {
                sampled.recycle()
            }
            return scaled
        }
        return sampled
    }

    companion object {
        fun computeTargetDimensions(
            srcWidth: Int,
            srcHeight: Int,
            maxLongEdgePx: Int?,
        ): Pair<Int, Int> {
            if (srcWidth <= 0 || srcHeight <= 0) return 0 to 0
            if (maxLongEdgePx == null || maxLongEdgePx <= 0) return srcWidth to srcHeight
            val longEdge = max(srcWidth, srcHeight)
            if (longEdge <= maxLongEdgePx) return srcWidth to srcHeight
            val scale = maxLongEdgePx.toDouble() / longEdge.toDouble()
            val outW = max(1, (srcWidth * scale).roundToInt())
            val outH = max(1, (srcHeight * scale).roundToInt())
            return outW to outH
        }

        fun computeInSampleSize(
            srcWidth: Int,
            srcHeight: Int,
            reqWidth: Int,
            reqHeight: Int,
        ): Int {
            var inSampleSize = 1
            if (srcHeight > reqHeight || srcWidth > reqWidth) {
                val halfHeight = srcHeight / 2
                val halfWidth = srcWidth / 2
                while (halfHeight / inSampleSize >= reqHeight && halfWidth / inSampleSize >= reqWidth) {
                    inSampleSize *= 2
                }
            }
            return inSampleSize
        }
    }
}

/**
 * Commercial perceptual image compressor handling 48MP photos, Motion Photo still extraction,
 * 6-round bounded targetSize search with 3-round downscale floor (320px), Smart Skip (<10%),
 * and guaranteed zero-leak scratch file management.
 */
class PerceptualImageCompressor(
    private val storageGuard: StorageGuard,
    private val encoder: ImageFrameEncoder = AndroidImageFrameEncoder(),
    private val clockMillis: () -> Long = { System.currentTimeMillis() },
) {
    fun compress(
        request: CompressionRequest,
        originalSizeBytes: Long,
        isCancelled: () -> Boolean,
        onProgress: (Double) -> Unit,
        privacyPassthroughOnNoGain: Boolean = false,
    ): CompressionResult {
        val startedAt = clockMillis()
        var winningOutput: File? = null
        val scratchFiles = mutableListOf<File>()

        try {
            if (isCancelled()) {
                return cancelledResult(request.taskId, originalSizeBytes, elapsedSince(startedAt))
            }

            if (request.preset == CompressionPreset.TARGET_SIZE &&
                (request.targetSizeBytes == null || request.targetSizeBytes <= 0L)
            ) {
                return failedResult(
                    taskId = request.taskId,
                    originalSizeBytes = originalSizeBytes,
                    durationMs = elapsedSince(startedAt),
                    errorCode = CompressionErrorCode.CORRUPTED_INPUT,
                    errorMessage = "targetSizeBytes must be > 0 for targetSize preset.",
                )
            }

            if (!isOutputFormatSupportedOnAndroid(request.outputFormat)) {
                return failedResult(
                    taskId = request.taskId,
                    originalSizeBytes = originalSizeBytes,
                    durationMs = elapsedSince(startedAt),
                    errorCode = CompressionErrorCode.UNSUPPORTED_CODEC,
                    errorMessage = "OutputFormat ${request.outputFormat.name} is not supported for Android images.",
                )
            }

            val inputFile = File(request.inputPath)
            onProgress(0.1)

            val motionInspection = MotionPhotoExtractor.inspect(inputFile)
            var workingSourceFile = inputFile
            if (request.preset == CompressionPreset.EXTRACT_STILL_ONLY) {
                if (!motionInspection.isMotionPhoto && !request.stripPrivacyMetadata) {
                    return skippedNoGainResult(request.taskId, originalSizeBytes, elapsedSince(startedAt))
                }
                if (motionInspection.isMotionPhoto) {
                    val extracted = storageGuard.createTempOutputFile(request.taskId, "jpg")
                    scratchFiles.add(extracted)
                    if (!MotionPhotoExtractor.extractPrimaryStill(inputFile, extracted, motionInspection)) {
                        return failedResult(
                            taskId = request.taskId,
                            originalSizeBytes = originalSizeBytes,
                            durationMs = elapsedSince(startedAt),
                            errorCode = CompressionErrorCode.CORRUPTED_INPUT,
                            errorMessage = "Unable to extract primary still from Motion Photo.",
                        )
                    }
                    if (request.stripPrivacyMetadata) {
                        val icc = MetadataHandler.extractJpegIccProfileChunks(inputFile)
                        MetadataHandler.applyMetadata(
                            sourceFile = inputFile,
                            destFile = extracted,
                            stripPrivacyMetadata = true,
                            pixelsAlreadyOriented = false,
                            cachedJpegIccChunks = icc,
                        )
                    }
                    if (!encoder.validateOutputImage(extracted)) {
                        return failedResult(
                            taskId = request.taskId,
                            originalSizeBytes = originalSizeBytes,
                            durationMs = elapsedSince(startedAt),
                            errorCode = CompressionErrorCode.OUTPUT_VALIDATION_FAILED,
                            errorMessage = "Extracted Motion Photo still failed header validation.",
                        )
                    }
                    val outSize = extracted.length()
                    if (shouldSmartSkip(originalSizeBytes, outSize)) {
                        tryPrivacyPassthroughOnNoGain(
                            request = request,
                            originalSizeBytes = originalSizeBytes,
                            encodedFile = extracted,
                            workingSourceFile = inputFile,
                            startedAt = startedAt,
                            outputExtension = EncodedImageFormat.JPEG.extension,
                            mimeType = EncodedImageFormat.JPEG.mimeType,
                            scratchFiles = scratchFiles,
                            privacyPassthroughOnNoGain = privacyPassthroughOnNoGain,
                        )?.let { passthrough ->
                            winningOutput = passthrough.winningFile
                            return passthrough.result
                        }
                        return skippedNoGainResult(request.taskId, originalSizeBytes, elapsedSince(startedAt))
                    }
                    if (isCancelled()) {
                        return cancelledResult(request.taskId, originalSizeBytes, elapsedSince(startedAt))
                    }
                    winningOutput = extracted
                    onProgress(1.0)
                    return successResult(
                        taskId = request.taskId,
                        originalSizeBytes = originalSizeBytes,
                        compressedSizeBytes = outSize,
                        durationMs = elapsedSince(startedAt),
                        outputFile = extracted,
                        mimeType = EncodedImageFormat.JPEG.mimeType,
                    )
                }
            } else if (request.mediaType == MediaType.MOTION_PHOTO && motionInspection.isMotionPhoto) {
                val extracted = storageGuard.createTempOutputFile(request.taskId, "jpg")
                scratchFiles.add(extracted)
                if (MotionPhotoExtractor.extractPrimaryStill(inputFile, extracted, motionInspection)) {
                    workingSourceFile = extracted
                }
            }

            if (isCancelled()) {
                return cancelledResult(request.taskId, originalSizeBytes, elapsedSince(startedAt))
            }

            val probe = encoder.probeSource(workingSourceFile)
                ?: return failedResult(
                    taskId = request.taskId,
                    originalSizeBytes = originalSizeBytes,
                    durationMs = elapsedSince(startedAt),
                    errorCode = CompressionErrorCode.CORRUPTED_INPUT,
                    errorMessage = "Unable to decode input image header.",
                )

            val targetFormat = resolveOutputFormat(request.outputFormat, probe.hasAlpha)
                ?: return failedResult(
                    taskId = request.taskId,
                    originalSizeBytes = originalSizeBytes,
                    durationMs = elapsedSince(startedAt),
                    errorCode = CompressionErrorCode.UNSUPPORTED_CODEC,
                    errorMessage = "OutputFormat ${request.outputFormat.name} is not supported for Android images.",
                )

            onProgress(0.25)

            if (request.preset == CompressionPreset.TARGET_SIZE) {
                val targetBytes = request.targetSizeBytes!!
                if (originalSizeBytes <= targetBytes && !request.stripPrivacyMetadata) {
                    return skippedNoGainResult(request.taskId, originalSizeBytes, elapsedSince(startedAt))
                }
                val targetResult = runTargetSizeSearch(
                    request = request,
                    workingSourceFile = workingSourceFile,
                    probe = probe,
                    targetFormat = targetFormat,
                    targetBytes = targetBytes,
                    originalSizeBytes = originalSizeBytes,
                    startedAt = startedAt,
                    scratchFiles = scratchFiles,
                    isCancelled = isCancelled,
                    onProgress = onProgress,
                )
                winningOutput = targetResult.winningFile
                return targetResult.result
            }

            val (quality, presetMaxEdge) = presetProfile(request.preset, request.maxDimensionPx)
            val destFile = storageGuard.createTempOutputFile(request.taskId, targetFormat.extension)
            scratchFiles.add(destFile)

            if (isCancelled()) {
                return cancelledResult(request.taskId, originalSizeBytes, elapsedSince(startedAt))
            }

            val attempt = encoder.encodeToFile(
                sourceFile = workingSourceFile,
                destFile = destFile,
                probe = probe,
                targetFormat = targetFormat,
                maxLongEdgePx = presetMaxEdge,
                quality = quality,
                stripPrivacyMetadata = request.stripPrivacyMetadata,
            )
            onProgress(0.85)

            if (attempt == null || !encoder.validateOutputImage(destFile)) {
                return failedResult(
                    taskId = request.taskId,
                    originalSizeBytes = originalSizeBytes,
                    durationMs = elapsedSince(startedAt),
                    errorCode = CompressionErrorCode.OUTPUT_VALIDATION_FAILED,
                    errorMessage = "Compressed image output failed integrity validation.",
                )
            }

            val outputSize = destFile.length()
            if (shouldSmartSkip(originalSizeBytes, outputSize)) {
                tryPrivacyPassthroughOnNoGain(
                    request = request,
                    originalSizeBytes = originalSizeBytes,
                    encodedFile = destFile,
                    workingSourceFile = workingSourceFile,
                    startedAt = startedAt,
                    outputExtension = targetFormat.extension,
                    mimeType = targetFormat.mimeType,
                    scratchFiles = scratchFiles,
                    privacyPassthroughOnNoGain = privacyPassthroughOnNoGain,
                )?.let { passthrough ->
                    winningOutput = passthrough.winningFile
                    return passthrough.result
                }
                return skippedNoGainResult(request.taskId, originalSizeBytes, elapsedSince(startedAt))
            }

            if (isCancelled()) {
                return cancelledResult(request.taskId, originalSizeBytes, elapsedSince(startedAt))
            }

            winningOutput = destFile
            onProgress(1.0)
            return successResult(
                taskId = request.taskId,
                originalSizeBytes = originalSizeBytes,
                compressedSizeBytes = outputSize,
                durationMs = elapsedSince(startedAt),
                outputFile = destFile,
                mimeType = targetFormat.mimeType,
            )
        } finally {
            // Delete every intermediate scratch file EXCEPT the single winning output file.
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

    private data class TargetSearchOutcome(
        val result: CompressionResult,
        val winningFile: File?,
    )

    private fun runTargetSizeSearch(
        request: CompressionRequest,
        workingSourceFile: File,
        probe: ImageSourceProbe,
        targetFormat: EncodedImageFormat,
        targetBytes: Long,
        originalSizeBytes: Long,
        startedAt: Long,
        scratchFiles: MutableList<File>,
        isCancelled: () -> Boolean,
        onProgress: (Double) -> Unit,
    ): TargetSearchOutcome {
        val originalLongEdge = max(probe.width, probe.height)
        val currentLongEdge: Int? = request.maxDimensionPx
            ?.takeIf { it > 0L }
            ?.coerceAtMost(originalLongEdge.toLong())
            ?.toInt()
        val floorTargetBytes = (targetBytes * TARGET_LOWER_BOUND_NUM) / TARGET_LOWER_BOUND_DEN

        var bestUnderCapFile: File? = null
        var bestUnderCapSize = -1L
        var lastMeasuredSize = originalSizeBytes

        // Phase A: Bounded binary search on quality [35..92], max 6 iterations
        var lowQ = QUALITY_FLOOR
        var highQ = QUALITY_CEILING
        for (iter in 0 until MAX_QUALITY_SEARCH_ITERS) {
            if (isCancelled()) {
                return TargetSearchOutcome(
                    cancelledResult(request.taskId, originalSizeBytes, elapsedSince(startedAt)),
                    null,
                )
            }
            val midQ = (lowQ + highQ) / 2
            val candidateFile = storageGuard.createTempOutputFile(request.taskId, targetFormat.extension)
            scratchFiles.add(candidateFile)

            val attempt = encoder.encodeToFile(
                sourceFile = workingSourceFile,
                destFile = candidateFile,
                probe = probe,
                targetFormat = targetFormat,
                maxLongEdgePx = currentLongEdge,
                quality = midQ,
                stripPrivacyMetadata = request.stripPrivacyMetadata,
            )
            onProgress(0.30 + (iter + 1) * 0.08)

            if (attempt == null || !encoder.validateOutputImage(candidateFile)) {
                candidateFile.delete()
                break
            }

            val size = candidateFile.length()
            lastMeasuredSize = size

            if (size <= targetBytes) {
                if (size > bestUnderCapSize) {
                    bestUnderCapFile?.delete()
                    bestUnderCapFile = candidateFile
                    bestUnderCapSize = size
                } else {
                    candidateFile.delete()
                }
                if (size >= floorTargetBytes) {
                    if (isCancelled()) {
                        return TargetSearchOutcome(
                            cancelledResult(request.taskId, originalSizeBytes, elapsedSince(startedAt)),
                            null,
                        )
                    }
                    onProgress(1.0)
                    // Landed strictly inside [-15%, 0%] window!
                    return TargetSearchOutcome(
                        successResult(
                            taskId = request.taskId,
                            originalSizeBytes = originalSizeBytes,
                            compressedSizeBytes = size,
                            durationMs = elapsedSince(startedAt),
                            outputFile = candidateFile,
                            mimeType = targetFormat.mimeType,
                        ),
                        candidateFile,
                    )
                }
                lowQ = midQ + 1
            } else {
                candidateFile.delete()
                highQ = midQ - 1
            }
            if (lowQ > highQ) break
        }

        // Phase B: Up to 3 downscale rounds (min long edge 320px) if quality=35 still exceeded cap
        if (bestUnderCapFile == null) {
            val minEdge = min(MIN_TARGET_DOWNSCALE_EDGE_PX, originalLongEdge)
            var edge = currentLongEdge ?: originalLongEdge
            var exhaustedAtFloor = false
            for (round in 0 until MAX_DOWNSCALE_ROUNDS) {
                if (isCancelled()) {
                    return TargetSearchOutcome(
                        cancelledResult(request.taskId, originalSizeBytes, elapsedSince(startedAt)),
                        null,
                    )
                }
                if (exhaustedAtFloor) break

                if (edge > minEdge) {
                    val ratio = sqrt(targetBytes.toDouble() / max(1L, lastMeasuredSize).toDouble()) * 0.90
                    val clampedRatio = ratio.coerceIn(0.35, 0.85)
                    val nextEdge = max(minEdge, (edge * clampedRatio).roundToInt())
                    edge = if (nextEdge >= edge) max(minEdge, (edge * 0.75).roundToInt()) else nextEdge
                }

                val roundQuality = when (round) {
                    0 -> 72
                    1 -> 55
                    else -> QUALITY_FLOOR
                }
                if (edge <= minEdge && roundQuality <= QUALITY_FLOOR) {
                    exhaustedAtFloor = true
                }
                val candidateFile = storageGuard.createTempOutputFile(request.taskId, targetFormat.extension)
                scratchFiles.add(candidateFile)
                val attempt = encoder.encodeToFile(
                    sourceFile = workingSourceFile,
                    destFile = candidateFile,
                    probe = probe,
                    targetFormat = targetFormat,
                    maxLongEdgePx = edge,
                    quality = roundQuality,
                    stripPrivacyMetadata = request.stripPrivacyMetadata,
                )
                onProgress(0.78 + (round + 1) * 0.06)

                if (attempt == null || !encoder.validateOutputImage(candidateFile)) {
                    candidateFile.delete()
                    continue
                }
                val size = candidateFile.length()
                lastMeasuredSize = size
                if (size <= targetBytes) {
                    bestUnderCapFile = candidateFile
                    bestUnderCapSize = size
                    if (size < floorTargetBytes && !isCancelled()) {
                        // Bounded upward quality binary search at the chosen scaled edge to hit [-15%, 0%]
                        var pLow = roundQuality + 1
                        var pHigh = QUALITY_CEILING
                        var polishIter = 0
                        while (pLow <= pHigh && polishIter < MAX_DOWNSCALE_POLISH_ITERS && !isCancelled()) {
                            polishIter += 1
                            val pMid = (pLow + pHigh) / 2
                            val polishFile = storageGuard.createTempOutputFile(request.taskId, targetFormat.extension)
                            scratchFiles.add(polishFile)
                            val polishAttempt = encoder.encodeToFile(
                                sourceFile = workingSourceFile,
                                destFile = polishFile,
                                probe = probe,
                                targetFormat = targetFormat,
                                maxLongEdgePx = edge,
                                quality = pMid,
                                stripPrivacyMetadata = request.stripPrivacyMetadata,
                            )
                            if (polishAttempt == null || !encoder.validateOutputImage(polishFile)) {
                                polishFile.delete()
                                break
                            }
                            val polishSize = polishFile.length()
                            if (polishSize <= targetBytes) {
                                if (polishSize > bestUnderCapSize) {
                                    bestUnderCapFile?.delete()
                                    bestUnderCapFile = polishFile
                                    bestUnderCapSize = polishSize
                                } else {
                                    polishFile.delete()
                                }
                                if (bestUnderCapSize >= floorTargetBytes) {
                                    break
                                }
                                pLow = pMid + 1
                            } else {
                                polishFile.delete()
                                pHigh = pMid - 1
                            }
                        }
                    }
                    break
                } else {
                    candidateFile.delete()
                }
            }
        }

        val winner = bestUnderCapFile
        if (winner == null || !encoder.validateOutputImage(winner)) {
            return TargetSearchOutcome(
                failedResult(
                    taskId = request.taskId,
                    originalSizeBytes = originalSizeBytes,
                    durationMs = elapsedSince(startedAt),
                    errorCode = CompressionErrorCode.OUTPUT_VALIDATION_FAILED,
                    errorMessage = "Unable to fit image under targetSizeBytes=$targetBytes within quality/scale floor.",
                ),
                null,
            )
        }

        if (isCancelled()) {
            return TargetSearchOutcome(
                cancelledResult(request.taskId, originalSizeBytes, elapsedSince(startedAt)),
                null,
            )
        }

        onProgress(1.0)
        return TargetSearchOutcome(
            successResult(
                taskId = request.taskId,
                originalSizeBytes = originalSizeBytes,
                compressedSizeBytes = bestUnderCapSize,
                durationMs = elapsedSince(startedAt),
                outputFile = winner,
                mimeType = targetFormat.mimeType,
            ),
            winner,
        )
    }

    private fun isOutputFormatSupportedOnAndroid(outputFormat: OutputFormat): Boolean {
        return when (outputFormat) {
            OutputFormat.AUTO_OPTIMAL, OutputFormat.JPEG, OutputFormat.WEBP -> true
            OutputFormat.HEIC, OutputFormat.HEVC, OutputFormat.H264 -> false
        }
    }

    private fun resolveOutputFormat(outputFormat: OutputFormat, hasAlpha: Boolean): EncodedImageFormat? {
        return when (outputFormat) {
            OutputFormat.AUTO_OPTIMAL -> if (hasAlpha) EncodedImageFormat.WEBP else EncodedImageFormat.JPEG
            OutputFormat.JPEG -> EncodedImageFormat.JPEG
            OutputFormat.WEBP -> EncodedImageFormat.WEBP
            OutputFormat.HEIC, OutputFormat.HEVC, OutputFormat.H264 -> null
        }
    }

    private fun presetProfile(preset: CompressionPreset, requestMaxDim: Long?): Pair<Int, Int?> {
        val customMax = requestMaxDim
            ?.takeIf { it > 0L }
            ?.coerceAtMost(Int.MAX_VALUE.toLong())
            ?.toInt()
        return when (preset) {
            CompressionPreset.MAX_CLARITY -> 86 to customMax
            CompressionPreset.SMART_BALANCE -> 80 to (customMax?.let { min(it, 2560) } ?: 2560)
            CompressionPreset.ULTRA_SAVE -> 70 to (customMax?.let { min(it, 1600) } ?: 1600)
            CompressionPreset.EXTRACT_STILL_ONLY -> 88 to customMax
            CompressionPreset.TARGET_SIZE -> 80 to customMax
        }
    }

    private fun elapsedSince(startedAt: Long): Long = (clockMillis() - startedAt).coerceAtLeast(0L)

    private data class PrivacyPassthroughOutcome(
        val winningFile: File,
        val result: CompressionResult,
    )

    private fun tryPrivacyPassthroughOnNoGain(
        request: CompressionRequest,
        originalSizeBytes: Long,
        encodedFile: File,
        workingSourceFile: File,
        startedAt: Long,
        outputExtension: String,
        mimeType: String,
        scratchFiles: MutableList<File>,
        privacyPassthroughOnNoGain: Boolean,
    ): PrivacyPassthroughOutcome? {
        if (!privacyPassthroughOnNoGain || !request.stripPrivacyMetadata) {
            return null
        }
        val durationMs = elapsedSince(startedAt)
        if (MetadataHandler.isImagePrivacyStripped(encodedFile) && encodedFile.length() <= originalSizeBytes) {
            return PrivacyPassthroughOutcome(
                winningFile = encodedFile,
                result = successResult(
                    taskId = request.taskId,
                    originalSizeBytes = originalSizeBytes,
                    compressedSizeBytes = encodedFile.length(),
                    durationMs = durationMs,
                    outputFile = encodedFile,
                    mimeType = mimeType,
                ),
            )
        }

        val rewritten = storageGuard.createTempOutputFile(request.taskId, outputExtension)
        scratchFiles.add(rewritten)
        if (encodedFile.absolutePath != rewritten.absolutePath) {
            runCatching { encodedFile.delete() }
        }
        if (!MetadataHandler.rewriteFileWithPrivacyApplied(workingSourceFile, rewritten)) {
            runCatching { rewritten.delete() }
            scratchFiles.remove(rewritten)
            return null
        }
        if (!encoder.validateOutputImage(rewritten)) {
            runCatching { rewritten.delete() }
            scratchFiles.remove(rewritten)
            return null
        }
        return PrivacyPassthroughOutcome(
            winningFile = rewritten,
            result = successResult(
                taskId = request.taskId,
                originalSizeBytes = originalSizeBytes,
                compressedSizeBytes = rewritten.length(),
                durationMs = durationMs,
                outputFile = rewritten,
                mimeType = mimeType,
            ),
        )
    }

    private fun successResult(
        taskId: String,
        originalSizeBytes: Long,
        compressedSizeBytes: Long,
        durationMs: Long,
        outputFile: File,
        mimeType: String,
    ): CompressionResult {
        return CompressionResult(
            taskId = taskId,
            status = CompressionStatus.SUCCESS,
            originalSizeBytes = originalSizeBytes,
            compressedSizeBytes = compressedSizeBytes,
            durationMs = durationMs,
            errorCode = CompressionErrorCode.NONE,
            outputTempPath = outputFile.absolutePath,
            outputMimeType = mimeType,
            errorMessage = null,
        )
    }

    private fun skippedNoGainResult(
        taskId: String,
        originalSizeBytes: Long,
        durationMs: Long,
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
            errorMessage = "Savings below 10% threshold; keeping original untouched.",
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
            errorMessage = "Task cancelled.",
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

    companion object {
        const val MAX_QUALITY_SEARCH_ITERS = 6
        const val MAX_DOWNSCALE_ROUNDS = 3
        const val MAX_DOWNSCALE_POLISH_ITERS = 4
        const val QUALITY_FLOOR = 35
        const val QUALITY_CEILING = 92
        const val MIN_TARGET_DOWNSCALE_EDGE_PX = 320
        private const val TARGET_LOWER_BOUND_NUM = 85L
        private const val TARGET_LOWER_BOUND_DEN = 100L

        /**
         * Integer-safe Smart Skip rule: returns true when savings ratio < 10%,
         * i.e. `(originalSize - compressedSize) * 10 < originalSize`.
         */
        fun shouldSmartSkip(originalSizeBytes: Long, compressedSizeBytes: Long): Boolean {
            if (originalSizeBytes <= 0L || compressedSizeBytes <= 0L) return false
            if (compressedSizeBytes >= originalSizeBytes) return true
            val savedBytes = originalSizeBytes - compressedSizeBytes
            if (savedBytes > Long.MAX_VALUE / 10L) {
                return false
            }
            return savedBytes * 10L < originalSizeBytes
        }
    }
}
