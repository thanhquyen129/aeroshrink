package com.tbapp.aeroshrink.share

import android.content.ContentResolver
import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import com.tbapp.aeroshrink.R
import com.tbapp.aeroshrink.engine.common.StorageGuard
import com.tbapp.aeroshrink.engine.queue.AndroidGalleryCommitter
import com.tbapp.aeroshrink.locale.AppLocaleContextWrapper
import java.io.File
import java.io.FileOutputStream
import java.util.Locale

data class StagedShareItem(
    val index: Int,
    val stagedFile: File,
    val displayName: String,
    val mimeType: String,
    val sizeBytes: Long,
    val isVideo: Boolean,
)

sealed class ShareStageResult {
    data class Success(val items: List<StagedShareItem>, val totalBytes: Long) : ShareStageResult()
    data class Error(val message: String) : ShareStageResult()
}

/**
 * Streams incoming share URIs into isolated scratch space with preflight storage checks.
 */
class ShareUriStager(
    private val context: Context,
    private val storageGuard: StorageGuard,
    private val cacheDir: File,
) {
    private fun text(resId: Int): String {
        return AppLocaleContextWrapper.wrap(context).getString(resId)
    }

    fun stageUris(sessionId: String, uris: List<Uri>): ShareStageResult {
        if (uris.isEmpty()) {
            return ShareStageResult.Error(text(R.string.share_error_no_content))
        }
        val stagingDir = sessionDirectory(sessionId)
        try {
            val inferred = uris.map { uri -> inferMimeAndSize(uri) }
            val videoCount = inferred.count { it.isVideo }
            val imageCount = inferred.count { !it.isVideo }
            validateBatchCounts(context, imageCount, videoCount)?.let { message ->
                return ShareStageResult.Error(message)
            }

            val totalDeclared = inferred.mapNotNull { it.sizeBytes }.sum()
            if (totalDeclared > 0L) {
                val check = storageGuard.checkPreflight(totalDeclared)
                if (!check.hasEnoughSpace) {
                    return ShareStageResult.Error(text(R.string.share_error_insufficient_storage))
                }
            }

            if (!stagingDir.exists() && !stagingDir.mkdirs()) {
                return ShareStageResult.Error(text(R.string.share_error_generic))
            }

            val staged = ArrayList<StagedShareItem>(uris.size)
            var totalCopied = 0L
            uris.forEachIndexed { index, uri ->
                val meta = inferred[index]
                val ext = extensionFor(meta.mimeType, meta.displayName)
                val dest = File(stagingDir, "${index}_$sessionId.$ext")
                val copied = copyUriToFile(uri, dest)
                if (copied <= 0L) {
                    return ShareStageResult.Error(text(R.string.share_error_copy_failed))
                }
                totalCopied += copied
                staged.add(
                    StagedShareItem(
                        index = index,
                        stagedFile = dest,
                        displayName = meta.displayName,
                        mimeType = meta.mimeType,
                        sizeBytes = copied,
                        isVideo = meta.isVideo,
                    ),
                )
            }
            val postCopyCheck = storageGuard.checkPreflight(totalCopied)
            if (!postCopyCheck.hasEnoughSpace) {
                stagingDir.deleteRecursively()
                return ShareStageResult.Error(text(R.string.share_error_insufficient_storage))
            }
            return ShareStageResult.Success(staged, totalCopied)
        } catch (_: SecurityException) {
            stagingDir.deleteRecursively()
            return ShareStageResult.Error(text(R.string.share_error_generic))
        } catch (_: java.io.IOException) {
            stagingDir.deleteRecursively()
            return ShareStageResult.Error(text(R.string.share_error_generic))
        } catch (iae: IllegalArgumentException) {
            stagingDir.deleteRecursively()
            val unsupported = iae.message?.contains("Unsupported MIME") == true
            return ShareStageResult.Error(
                text(
                    if (unsupported) {
                        R.string.share_error_unsupported_type
                    } else {
                        R.string.share_error_generic
                    },
                ),
            )
        }
    }

    private fun sessionDirectory(sessionId: String): File {
        val work = File(cacheDir, StorageGuard.WORK_DIR_NAME)
        return File(work, "${ShareTempSweeper.SHARE_STAGING_DIR}/$sessionId")
    }

    private data class InferredUri(
        val mimeType: String,
        val displayName: String,
        val sizeBytes: Long?,
        val isVideo: Boolean,
    )

    private fun inferMimeAndSize(uri: Uri): InferredUri {
        val resolver = context.contentResolver
        var mime = resolver.getType(uri)?.lowercase(Locale.US)
        var displayName = "shared"
        var sizeBytes: Long? = null
        resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) {
                val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (nameIndex >= 0) {
                    val raw = cursor.getString(nameIndex)
                    if (!raw.isNullOrBlank()) {
                        displayName = sanitizeDisplayName(raw)
                    }
                }
                val sizeIndex = cursor.getColumnIndex(OpenableColumns.SIZE)
                if (sizeIndex >= 0 && !cursor.isNull(sizeIndex)) {
                    sizeBytes = cursor.getLong(sizeIndex).takeIf { it > 0L }
                }
            }
        }
        if (mime.isNullOrBlank() || mime == "application/octet-stream") {
            val sniffed = sniffMimeFromUri(resolver, uri) ?: sniffMimeFromName(displayName)
            if (!sniffed.isNullOrBlank()) {
                mime = sniffed
            }
        }
        if (mime.isNullOrBlank()) {
            mime = "application/octet-stream"
        }
        val isVideo = mime.startsWith("video/")
        if (!mime.startsWith("image/") && !mime.startsWith("video/")) {
            throw IllegalArgumentException("Unsupported MIME type for share: $mime")
        }
        return InferredUri(mime, displayName, sizeBytes, isVideo)
    }

    private fun sanitizeDisplayName(raw: String): String {
        val trimmed = raw.trim().replace('\\', '_').replace('/', '_')
        val safe = trimmed.filter { ch ->
            ch.isLetterOrDigit() || ch == '.' || ch == '_' || ch == '-' || ch == ' '
        }
        val collapsed = safe.trim().ifBlank { "shared" }
        return if (collapsed.length > 96) collapsed.take(96) else collapsed
    }

    private fun copyUriToFile(uri: Uri, dest: File): Long {
        val resolver = context.contentResolver
        // Nullable-safe: never call Closeable.use on a null InputStream (FD/NPE risk).
        resolver.openInputStream(uri)?.use { input ->
            FileOutputStream(dest).use { output ->
                return AndroidGalleryCommitter.copyStream64K(input, output)
            }
        }
        return 0L
    }

    private fun sniffMimeFromUri(resolver: ContentResolver, uri: Uri): String? {
        resolver.openInputStream(uri)?.use { input ->
            val header = ByteArray(12)
            val read = input.read(header)
            if (read < 4) return null
            return sniffMimeFromHeader(header, read)
        }
        return null
    }

    companion object {
        const val MAX_SHARE_IMAGES = 10
        const val MAX_SHARE_VIDEOS = 1

        /**
         * Decision E: <= 10 images OR 1 video; never mix.
         * @return error message, or null when the batch is allowed.
         */
        fun validateBatchCounts(context: Context, imageCount: Int, videoCount: Int): String? {
            val localized = AppLocaleContextWrapper.wrap(context)
            if (videoCount > 0 && imageCount > 0) {
                return localized.getString(R.string.share_error_mix_media)
            }
            if (videoCount > MAX_SHARE_VIDEOS) {
                return localized.getString(R.string.share_error_one_video)
            }
            if (imageCount > MAX_SHARE_IMAGES) {
                return localized.getString(
                    R.string.share_error_too_many_images,
                    MAX_SHARE_IMAGES,
                )
            }
            return null
        }

        fun sniffMimeFromHeader(header: ByteArray, read: Int): String? {
        if (read >= 3 && header[0] == 0xFF.toByte() && header[1] == 0xD8.toByte()) {
            return "image/jpeg"
        }
        if (read >= 8 &&
            header[0] == 0x89.toByte() &&
            header[1] == 0x50.toByte() &&
            header[2] == 0x4E.toByte() &&
            header[3] == 0x47.toByte()
        ) {
            return "image/png"
        }
        if (read >= 12 &&
            header[0] == 'R'.code.toByte() &&
            header[1] == 'I'.code.toByte() &&
            header[2] == 'F'.code.toByte() &&
            header[3] == 'F'.code.toByte() &&
            header[8] == 'W'.code.toByte() &&
            header[9] == 'E'.code.toByte() &&
            header[10] == 'B'.code.toByte() &&
            header[11] == 'P'.code.toByte()
        ) {
            return "image/webp"
        }
        if (read >= 12) {
            val brand = try {
                String(header, 4, 8, Charsets.US_ASCII).lowercase(Locale.US)
            } catch (_: Throwable) {
                ""
            }
            if (brand.contains("ftyp")) {
                if (brand.contains("heic") || brand.contains("heix") || brand.contains("mif1")) {
                    return "image/heic"
                }
                if (brand.contains("qt")) {
                    return "video/quicktime"
                }
                return "video/mp4"
            }
        }
        return null
        }
    }

    private fun sniffMimeFromName(displayName: String): String? {
        val ext = displayName.substringAfterLast('.', "").lowercase(Locale.US)
        if (ext.isBlank()) return null
        return MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)?.lowercase(Locale.US)
    }

    private fun extensionFor(mimeType: String, displayName: String): String {
        val fromMime = MimeTypeMap.getSingleton().getExtensionFromMimeType(mimeType)
        if (!fromMime.isNullOrBlank()) return fromMime.lowercase(Locale.US)
        val fromName = displayName.substringAfterLast('.', "").lowercase(Locale.US)
        if (fromName.isNotBlank()) return fromName
        return when {
            mimeType.startsWith("video/") -> "mp4"
            mimeType.contains("webp") -> "webp"
            mimeType.contains("png") -> "png"
            mimeType.contains("heic") -> "heic"
            else -> "jpg"
        }
    }

}