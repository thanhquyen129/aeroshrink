package com.tbapp.aeroshrink.share

import android.content.Context
import com.tbapp.aeroshrink.bridge.CompressionErrorCode
import com.tbapp.aeroshrink.bridge.CompressionResult
import com.tbapp.aeroshrink.bridge.CompressionStatus
import com.tbapp.aeroshrink.bridge.MediaType
import com.tbapp.aeroshrink.engine.common.AeroShrinkEngineContainer
import com.tbapp.aeroshrink.engine.common.StorageGuard
import com.tbapp.aeroshrink.engine.metadata.MetadataHandler
import com.tbapp.aeroshrink.engine.video.VideoMetadataHelper
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.util.Locale

data class ShareOutputItem(
    val index: Int,
    val file: File,
    val mimeType: String,
)

sealed class SharePipelineResult {
    data class Success(val outputs: List<ShareOutputItem>) : SharePipelineResult()
    data class Error(val message: String) : SharePipelineResult()
    data object Cancelled : SharePipelineResult()
}

class SharePipeline(
    private val context: Context,
    private val container: AeroShrinkEngineContainer = AeroShrinkEngineContainer.getInstance(context),
) {
    private val storageGuard: StorageGuard = container.storageGuard
    private val cacheDir: File = context.applicationContext.cacheDir

    suspend fun compressStaged(
        sessionId: String,
        stagedItems: List<StagedShareItem>,
        preset: SharePreset,
        stripPrivacyMetadata: Boolean,
        customTargetBytes: Long? = null,
        isCancelled: () -> Boolean = { false },
        onProgress: (Double) -> Unit = {},
    ): SharePipelineResult = withContext(Dispatchers.IO) {
        if (stagedItems.isEmpty()) {
            return@withContext SharePipelineResult.Error("Nothing to compress.")
        }
        val outDir = shareOutDirectory(sessionId)
        if (!outDir.exists() && !outDir.mkdirs()) {
            return@withContext SharePipelineResult.Error("Unable to create share output directory.")
        }

        val outputs = ArrayList<ShareOutputItem>(stagedItems.size)
        try {
            for ((completed, item) in stagedItems.withIndex()) {
                if (isCancelled()) {
                    cleanupSessionDirs(sessionId)
                    return@withContext SharePipelineResult.Cancelled
                }
                val mediaType = if (item.isVideo) MediaType.VIDEO else MediaType.IMAGE
                val taskId = "$sessionId-${item.index}"
                val request = preset.toCompressionRequest(
                    taskId = taskId,
                    inputPath = item.stagedFile.absolutePath,
                    mediaType = mediaType,
                    stripPrivacyMetadata = stripPrivacyMetadata,
                    customTargetBytes = customTargetBytes,
                )
                val result = if (item.isVideo) {
                    container.videoCompressor.compress(
                        request = request,
                        originalSizeBytes = item.sizeBytes,
                        isCancelled = isCancelled,
                        onProgress = { fraction ->
                            val base = completed.toDouble() / stagedItems.size.toDouble()
                            onProgress(base + fraction / stagedItems.size.toDouble())
                        },
                        privacyPassthroughOnNoGain = true,
                    )
                } else {
                    container.imageCompressor.compress(
                        request = request,
                        originalSizeBytes = item.sizeBytes,
                        isCancelled = isCancelled,
                        onProgress = { fraction ->
                            val base = completed.toDouble() / stagedItems.size.toDouble()
                            onProgress(base + fraction / stagedItems.size.toDouble())
                        },
                        privacyPassthroughOnNoGain = true,
                    )
                }

                val resolved = resolveOutputFile(
                    sessionId = sessionId,
                    item = item,
                    compressionResult = result,
                    stripPrivacyMetadata = stripPrivacyMetadata,
                ) ?: return@withContext SharePipelineResult.Error(
                    result.errorMessage ?: "Compression failed for ${item.displayName}.",
                )

                outputs.add(
                    ShareOutputItem(
                        index = item.index,
                        file = resolved.file,
                        mimeType = resolved.mimeType,
                    ),
                )
                onProgress((completed + 1).toDouble() / stagedItems.size.toDouble())
            }

            deleteStagingImmediately(sessionId)
            SharePipelineResult.Success(outputs)
        } catch (t: Throwable) {
            cleanupSessionDirs(sessionId)
            SharePipelineResult.Error(t.message ?: "Share compression failed.")
        }
    }

    fun cleanupSessionDirs(sessionId: String) {
        ShareTempSweeper.deleteSessionImmediately(cacheDir, sessionId)
    }

    fun deleteStagingImmediately(sessionId: String) {
        val staging = File(
            cacheDir,
            "${StorageGuard.WORK_DIR_NAME}/${ShareTempSweeper.SHARE_STAGING_DIR}/$sessionId",
        )
        staging.deleteRecursively()
    }

    private fun shareOutDirectory(sessionId: String): File {
        return File(
            cacheDir,
            "${StorageGuard.WORK_DIR_NAME}/${ShareTempSweeper.SHARE_OUT_DIR}/$sessionId",
        )
    }

    private data class ResolvedOutput(val file: File, val mimeType: String)

    private fun resolveOutputFile(
        sessionId: String,
        item: StagedShareItem,
        compressionResult: CompressionResult,
        stripPrivacyMetadata: Boolean,
    ): ResolvedOutput? {
        when (compressionResult.status) {
            CompressionStatus.SUCCESS -> {
                val path = compressionResult.outputTempPath ?: return null
                val source = File(path)
                if (!source.exists() || source.length() <= 0L) {
                    return null
                }
                val outFile = File(shareOutDirectory(sessionId), "out_${item.index}.${outputExtension(item, source)}")
                if (source.absolutePath != outFile.absolutePath) {
                    source.copyTo(outFile, overwrite = true)
                    runCatching { source.delete() }
                    runCatching { storageGuard.cleanupTaskFiles(compressionResult.taskId) }
                }
                if (stripPrivacyMetadata && !item.isVideo && !MetadataHandler.isImagePrivacyStripped(outFile)) {
                    return null
                }
                return ResolvedOutput(
                    file = outFile,
                    mimeType = compressionResult.outputMimeType ?: item.mimeType,
                )
            }
            CompressionStatus.SKIPPED_NO_GAIN -> {
                val outFile = File(shareOutDirectory(sessionId), "out_${item.index}.${outputExtension(item, item.stagedFile)}")
                if (!stripPrivacyMetadata) {
                    // User explicitly left privacy intact — share staged original (never Gallery write).
                    item.stagedFile.copyTo(outFile, overwrite = true)
                    return ResolvedOutput(file = outFile, mimeType = item.mimeType)
                }
                if (item.isVideo) {
                    // Refuse leaking GPS: only share if staged/output is already location-stripped.
                    if (!VideoMetadataHelper.isOutputPrivacyStripped(item.stagedFile)) {
                        return null
                    }
                    item.stagedFile.copyTo(outFile, overwrite = true)
                } else {
                    if (!MetadataHandler.rewriteFileWithPrivacyApplied(item.stagedFile, outFile)) {
                        return null
                    }
                    if (!MetadataHandler.isImagePrivacyStripped(outFile)) {
                        return null
                    }
                }
                return ResolvedOutput(file = outFile, mimeType = item.mimeType)
            }
            CompressionStatus.CANCELLED -> return null
            CompressionStatus.THERMAL_PAUSED ->
                return null
            CompressionStatus.FAILED ->
                return if (compressionResult.errorCode == CompressionErrorCode.INSUFFICIENT_STORAGE) {
                    null
                } else {
                    null
                }
        }
    }

    private fun outputExtension(item: StagedShareItem, source: File): String {
        val ext = source.extension.lowercase(Locale.US)
        if (ext.isNotBlank()) return ext
        return when {
            item.isVideo -> "mp4"
            item.mimeType.contains("webp") -> "webp"
            item.mimeType.contains("png") -> "png"
            item.mimeType.contains("heic") -> "heic"
            else -> "jpg"
        }
    }
}