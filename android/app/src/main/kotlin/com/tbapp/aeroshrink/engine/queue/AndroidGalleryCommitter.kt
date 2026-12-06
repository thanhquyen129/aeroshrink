package com.tbapp.aeroshrink.engine.queue

import android.content.ContentResolver
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.IntentSender
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import androidx.annotation.RequiresApi
import androidx.exifinterface.media.ExifInterface
import com.tbapp.aeroshrink.bridge.BatchMediaType
import com.tbapp.aeroshrink.engine.common.StorageFailureSignals
import com.tbapp.aeroshrink.bridge.IntentSenderConfirmationResult
import com.tbapp.aeroshrink.bridge.SafetyNetItemMapping
import com.tbapp.aeroshrink.bridge.SafetyNetTrashStatus
import com.tbapp.aeroshrink.bridge.TrashConfirmationHostRegistry
import com.tbapp.aeroshrink.bridge.TrashOriginalsResult
import com.tbapp.aeroshrink.bridge.TrashOutcomeStatus
import kotlinx.coroutines.suspendCancellableCoroutine
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.io.OutputStream
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume

data class OriginalMediaMetadata(
    val displayName: String? = null,
    val relativePath: String? = null,
    val legacyDirectoryPath: String? = null,
    val dateTakenMs: Long = 0L,
    val dateModifiedSec: Long = 0L,
    val mimeType: String? = null,
)

data class GalleryCommitRequest(
    val sourceUri: String,
    val fallbackDisplayName: String,
    val fallbackAlbumName: String?,
    val fallbackCreationTimeMs: Long?,
    val mediaType: BatchMediaType,
    val compressedTempFile: File,
    val outputMimeType: String?,
    val stripPrivacyMetadata: Boolean = false,
)

data class GalleryCommitOutcome(
    val success: Boolean,
    val committedUri: String? = null,
    val displayName: String? = null,
    val resolvedMimeType: String? = null,
    val effectiveDateTakenMs: Long = 0L,
    val errorMessage: String? = null,
    val insufficientStorage: Boolean = false,
)

data class TrashExecutionOutcome(
    val result: TrashOriginalsResult,
    val trashedMappingIds: List<String>,
    val safetyNetTrashStatus: SafetyNetTrashStatus,
    val trashedAtEpochMs: Long,
)

/**
 * Platform port isolating Android `ContentResolver` / `MediaStore` calls so
 * [AndroidGalleryCommitter] remains 100% unit-testable across API 26–35 without importing
 * `Activity` or `Fragment` (Iron Rule 2).
 */
interface GalleryMediaStorePort {
    val sdkInt: Int

    fun queryOriginalMetadata(sourceUri: String, mediaType: BatchMediaType): OriginalMediaMetadata?

    fun insertPendingRow(
        mediaType: BatchMediaType,
        displayName: String,
        mimeType: String,
        relativePath: String,
        dateTakenMs: Long,
        dateModifiedSec: Long,
    ): Uri?

    fun openOutputStream(uri: Uri): OutputStream?

    fun verifyReadableSize(uri: Uri, expectedMinBytes: Long): Boolean

    fun publishPendingRow(
        uri: Uri,
        dateTakenMs: Long,
        dateModifiedSec: Long,
    ): Boolean

    fun deletePendingRow(uri: Uri): Boolean

    fun commitLegacyFile(
        compressedTempFile: File,
        targetDirectory: File,
        displayName: String,
        mimeType: String,
        mediaType: BatchMediaType,
        dateTakenMs: Long,
        dateModifiedSec: Long,
    ): Uri?

    fun existsInGallery(uriString: String): Boolean

    /**
     * Bytes of a gallery item that is still visible (not trashed, size > 0).
     * Returns 0 when the item is missing, trashed, empty, or not a readable file.
     */
    fun visibleByteCount(uriString: String): Long

    fun normalizeToMediaStoreUri(uriString: String, mediaTypeHint: BatchMediaType? = null): Uri?

    fun createTrashIntentSender(mediaUris: List<Uri>): IntentSender
}

class AndroidGalleryMediaStorePort(
    private val context: Context,
) : GalleryMediaStorePort {

    private val resolver: ContentResolver = context.applicationContext.contentResolver

    override val sdkInt: Int
        get() = Build.VERSION.SDK_INT

    override fun queryOriginalMetadata(
        sourceUri: String,
        mediaType: BatchMediaType,
    ): OriginalMediaMetadata? {
        val parsedUri = runCatching { Uri.parse(sourceUri) }.getOrNull() ?: return null
        val queryUri: Uri = if (parsedUri.scheme == ContentResolver.SCHEME_CONTENT) {
            parsedUri
        } else {
            val resolvedMediaUri = normalizeToMediaStoreUri(sourceUri, mediaType)
            if (resolvedMediaUri != null) {
                resolvedMediaUri
            } else {
                val file = File(sourceUri)
                if (!file.exists()) return null
                val lastModMs = file.lastModified().coerceAtLeast(0L)
                return OriginalMediaMetadata(
                    displayName = file.name,
                    relativePath = null,
                    legacyDirectoryPath = file.parentFile?.absolutePath,
                    dateTakenMs = 0L,
                    dateModifiedSec = lastModMs / 1000L,
                    mimeType = null,
                )
            }
        }

        val projection = mutableListOf(
            MediaStore.MediaColumns.DISPLAY_NAME,
            MediaStore.MediaColumns.DATE_MODIFIED,
            MediaStore.MediaColumns.MIME_TYPE,
        )
        if (sdkInt >= Build.VERSION_CODES.Q) {
            projection.add(MediaStore.MediaColumns.RELATIVE_PATH)
            projection.add(MediaStore.MediaColumns.DATE_TAKEN)
        } else {
            @Suppress("DEPRECATION")
            projection.add(MediaStore.MediaColumns.DATA)
            if (mediaType == BatchMediaType.VIDEO) {
                projection.add(MediaStore.Video.Media.DATE_TAKEN)
            } else {
                projection.add(MediaStore.Images.Media.DATE_TAKEN)
            }
        }

        return runCatching {
            resolver.query(queryUri, projection.toTypedArray(), null, null, null)?.use { cursor ->
                if (!cursor.moveToFirst()) return@use null
                val displayName = cursor.stringOrNull(MediaStore.MediaColumns.DISPLAY_NAME)
                val dateModifiedSec = cursor.longOrZero(MediaStore.MediaColumns.DATE_MODIFIED)
                val mimeType = cursor.stringOrNull(MediaStore.MediaColumns.MIME_TYPE)
                val relativePath = if (sdkInt >= Build.VERSION_CODES.Q) {
                    cursor.stringOrNull(MediaStore.MediaColumns.RELATIVE_PATH)
                } else {
                    null
                }
                val dateTakenColumn = if (sdkInt >= Build.VERSION_CODES.Q) {
                    MediaStore.MediaColumns.DATE_TAKEN
                } else if (mediaType == BatchMediaType.VIDEO) {
                    MediaStore.Video.Media.DATE_TAKEN
                } else {
                    MediaStore.Images.Media.DATE_TAKEN
                }
                val dateTakenMs = cursor.longOrZero(dateTakenColumn)
                val legacyDir = if (sdkInt < Build.VERSION_CODES.Q) {
                    @Suppress("DEPRECATION")
                    val path = cursor.stringOrNull(MediaStore.MediaColumns.DATA)
                    path?.let { File(it).parentFile?.absolutePath }
                } else {
                    null
                }
                OriginalMediaMetadata(
                    displayName = displayName,
                    relativePath = relativePath,
                    legacyDirectoryPath = legacyDir,
                    dateTakenMs = dateTakenMs,
                    dateModifiedSec = dateModifiedSec,
                    mimeType = mimeType,
                )
            }
        }.getOrNull()
    }

    override fun insertPendingRow(
        mediaType: BatchMediaType,
        displayName: String,
        mimeType: String,
        relativePath: String,
        dateTakenMs: Long,
        dateModifiedSec: Long,
    ): Uri? {
        if (sdkInt < Build.VERSION_CODES.Q) return null
        val collection = collectionUri(mediaType)
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, displayName)
            put(MediaStore.MediaColumns.MIME_TYPE, mimeType)
            put(MediaStore.MediaColumns.RELATIVE_PATH, relativePath)
            put(MediaStore.MediaColumns.DATE_TAKEN, dateTakenMs)
            put(MediaStore.MediaColumns.DATE_MODIFIED, dateModifiedSec)
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        return resolver.insert(collection, values)
    }

    override fun openOutputStream(uri: Uri): OutputStream? {
        return resolver.openOutputStream(uri, "w")
    }

    override fun verifyReadableSize(uri: Uri, expectedMinBytes: Long): Boolean {
        return runCatching {
            resolver.openAssetFileDescriptor(uri, "r")?.use { afd ->
                val length = afd.length
                if (length >= expectedMinBytes && length > 0L) {
                    return@use true
                }
                // Some providers return UNKNOWN_LENGTH (-1); verify at least 1 byte is readable.
                afd.createInputStream().use { input ->
                    input.read() != -1
                }
            } ?: false
        }.getOrDefault(false)
    }

    override fun publishPendingRow(
        uri: Uri,
        dateTakenMs: Long,
        dateModifiedSec: Long,
    ): Boolean {
        if (sdkInt < Build.VERSION_CODES.Q) return false
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.IS_PENDING, 0)
            put(MediaStore.MediaColumns.DATE_TAKEN, dateTakenMs)
            put(MediaStore.MediaColumns.DATE_MODIFIED, dateModifiedSec)
        }
        return resolver.update(uri, values, null, null) > 0
    }

    override fun deletePendingRow(uri: Uri): Boolean {
        return runCatching { resolver.delete(uri, null, null) > 0 }.getOrDefault(false)
    }

    override fun commitLegacyFile(
        compressedTempFile: File,
        targetDirectory: File,
        displayName: String,
        mimeType: String,
        mediaType: BatchMediaType,
        dateTakenMs: Long,
        dateModifiedSec: Long,
    ): Uri? {
        if (!targetDirectory.exists() && !targetDirectory.mkdirs()) {
            if (!targetDirectory.exists()) return null
        }
        val targetFile = resolveNonCollidingFile(targetDirectory, displayName)
        var success = false
        try {
            FileInputStream(compressedTempFile).use { input ->
                FileOutputStream(targetFile).use { output ->
                    AndroidGalleryCommitter.copyStream64K(input, output)
                }
            }
            if (!targetFile.exists() || targetFile.length() != compressedTempFile.length() || targetFile.length() <= 0L) {
                throw IOException("Legacy gallery write size mismatch.")
            }
            targetFile.setLastModified(dateTakenMs)

            val collection = if (mediaType == BatchMediaType.VIDEO) {
                MediaStore.Video.Media.EXTERNAL_CONTENT_URI
            } else {
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI
            }
            val values = ContentValues().apply {
                @Suppress("DEPRECATION")
                put(MediaStore.MediaColumns.DATA, targetFile.absolutePath)
                put(MediaStore.MediaColumns.DISPLAY_NAME, targetFile.name)
                put(MediaStore.MediaColumns.MIME_TYPE, mimeType)
                put(MediaStore.MediaColumns.DATE_MODIFIED, dateModifiedSec)
                if (mediaType == BatchMediaType.VIDEO) {
                    put(MediaStore.Video.Media.DATE_TAKEN, dateTakenMs)
                } else {
                    put(MediaStore.Images.Media.DATE_TAKEN, dateTakenMs)
                }
            }
            val insertedUri = resolver.insert(collection, values)
            MediaScannerConnection.scanFile(
                context.applicationContext,
                arrayOf(targetFile.absolutePath),
                arrayOf(mimeType),
                null,
            )
            success = insertedUri != null
            return insertedUri
        } finally {
            if (!success) {
                runCatching { targetFile.delete() }
            }
        }
    }

    override fun existsInGallery(uriString: String): Boolean = visibleByteCount(uriString) > 0L

    override fun visibleByteCount(uriString: String): Long {
        val trimmed = uriString.trim()
        if (trimmed.isEmpty()) return 0L
        val parsed = runCatching { Uri.parse(trimmed) }.getOrNull() ?: return 0L
        if (parsed.scheme == null || parsed.scheme == ContentResolver.SCHEME_FILE) {
            val path = if (parsed.scheme == ContentResolver.SCHEME_FILE) parsed.path ?: trimmed else trimmed
            val file = File(path)
            val length = if (file.isFile) file.length() else 0L
            return if (length > 0L) length else 0L
        }
        if (parsed.scheme != ContentResolver.SCHEME_CONTENT) return 0L
        val candidates = LinkedHashSet<String>()
        candidates.add(trimmed)
        for (key in MediaStoreUriNormalizer.expandEquivalentKeys(trimmed)) {
            if (key.startsWith("content://")) candidates.add(key)
        }
        var best = 0L
        for (candidate in candidates) {
            val size = queryVisibleSize(Uri.parse(candidate))
            if (size > best) best = size
        }
        return best
    }

    private fun queryVisibleSize(uri: Uri): Long {
        val projection = if (sdkInt >= Build.VERSION_CODES.R) {
            arrayOf(MediaStore.MediaColumns.SIZE, MediaStore.MediaColumns.IS_TRASHED)
        } else {
            arrayOf(MediaStore.MediaColumns.SIZE)
        }
        return runCatching {
            resolver.query(uri, projection, null, null, null)?.use { cursor ->
                if (!cursor.moveToFirst()) return 0L
                if (sdkInt >= Build.VERSION_CODES.R) {
                    val trashedIdx = cursor.getColumnIndex(MediaStore.MediaColumns.IS_TRASHED)
                    if (trashedIdx >= 0 && !cursor.isNull(trashedIdx) && cursor.getInt(trashedIdx) != 0) {
                        return 0L
                    }
                }
                val sizeIdx = cursor.getColumnIndex(MediaStore.MediaColumns.SIZE)
                if (sizeIdx < 0 || cursor.isNull(sizeIdx)) return 0L
                val size = cursor.getLong(sizeIdx)
                if (size > 0L) size else 0L
            } ?: 0L
        }.getOrElse { openDescriptorSize(uri) }
    }

    private fun openDescriptorSize(uri: Uri): Long {
        return runCatching {
            resolver.openAssetFileDescriptor(uri, "r")?.use { afd ->
                val length = afd.length
                if (length > 0L) length else 0L
            } ?: 0L
        }.getOrDefault(0L)
    }

    override fun normalizeToMediaStoreUri(uriString: String, mediaTypeHint: BatchMediaType?): Uri? {
        if (uriString.isBlank()) return null
        val parsed = runCatching { Uri.parse(uriString) }.getOrNull() ?: return null
        if (AndroidGalleryCommitter.isMediaStoreUri(parsed)) {
            return parsed
        }
        if (parsed.scheme == ContentResolver.SCHEME_CONTENT && sdkInt >= Build.VERSION_CODES.Q) {
            val resolved = runCatching { MediaStore.getMediaUri(context.applicationContext, parsed) }.getOrNull()
            if (resolved != null && AndroidGalleryCommitter.isMediaStoreUri(resolved)) {
                return resolved
            }
        }
        if (parsed.scheme == null || parsed.scheme == ContentResolver.SCHEME_FILE) {
            val filePath = if (parsed.scheme == ContentResolver.SCHEME_FILE) parsed.path else uriString
            if (!filePath.isNullOrBlank()) {
                return lookupMediaUriByFilePath(filePath, mediaTypeHint)
            }
        }
        return null
    }

    @RequiresApi(Build.VERSION_CODES.R)
    override fun createTrashIntentSender(mediaUris: List<Uri>): IntentSender {
        return MediaStore.createTrashRequest(resolver, mediaUris, true).intentSender
    }

    private fun lookupMediaUriByFilePath(filePath: String, mediaTypeHint: BatchMediaType?): Uri? {
        val candidatePaths = linkedSetOf(filePath)
        runCatching { File(filePath).canonicalPath }.getOrNull()?.let { canonical ->
            if (canonical.isNotBlank()) {
                candidatePaths.add(canonical)
            }
        }
        if (filePath.startsWith("/sdcard/")) {
            candidatePaths.add("/storage/emulated/0/" + filePath.removePrefix("/sdcard/"))
        } else if (filePath.startsWith("/storage/emulated/0/")) {
            candidatePaths.add("/sdcard/" + filePath.removePrefix("/storage/emulated/0/"))
        }

        val collections = when (mediaTypeHint) {
            BatchMediaType.VIDEO -> listOf(MediaStore.Video.Media.EXTERNAL_CONTENT_URI)
            BatchMediaType.IMAGE, BatchMediaType.MOTION_PHOTO -> listOf(MediaStore.Images.Media.EXTERNAL_CONTENT_URI)
            null -> listOf(
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                MediaStore.Video.Media.EXTERNAL_CONTENT_URI,
            )
        }
        for (candidate in candidatePaths) {
            for (collection in collections) {
                val found = runCatching {
                    @Suppress("DEPRECATION")
                    resolver.query(
                        collection,
                        arrayOf(MediaStore.MediaColumns._ID),
                        "${MediaStore.MediaColumns.DATA} = ?",
                        arrayOf(candidate),
                        null,
                    )?.use { cursor ->
                        if (cursor.moveToFirst()) {
                            val id = cursor.getLong(0)
                            ContentUris.withAppendedId(collection, id)
                        } else {
                            null
                        }
                    }
                }.getOrNull()
                if (found != null) return found
            }
        }
        return null
    }

    private fun collectionUri(mediaType: BatchMediaType): Uri {
        return if (sdkInt >= Build.VERSION_CODES.Q) {
            if (mediaType == BatchMediaType.VIDEO) {
                MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            } else {
                MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            }
        } else {
            if (mediaType == BatchMediaType.VIDEO) {
                MediaStore.Video.Media.EXTERNAL_CONTENT_URI
            } else {
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI
            }
        }
    }

    private fun resolveNonCollidingFile(dir: File, displayName: String): File {
        val direct = File(dir, displayName)
        if (!direct.exists()) return direct
        val dotIdx = displayName.lastIndexOf('.')
        val stem = if (dotIdx > 0) displayName.substring(0, dotIdx) else displayName
        val ext = if (dotIdx > 0) displayName.substring(dotIdx) else ""
        var counter = 1
        while (counter < 10_000) {
            val candidate = File(dir, "${stem}_$counter$ext")
            if (!candidate.exists()) return candidate
            counter += 1
        }
        return File(dir, "${stem}_${System.currentTimeMillis()}$ext")
    }

    private fun android.database.Cursor.stringOrNull(columnName: String): String? {
        val index = getColumnIndex(columnName)
        return if (index >= 0 && !isNull(index)) getString(index) else null
    }

    private fun android.database.Cursor.longOrZero(columnName: String): Long {
        val index = getColumnIndex(columnName)
        return if (index >= 0 && !isNull(index)) getLong(index) else 0L
    }
}

/**
 * Implements Step 3 (Atomic Safe Gallery Commit with exact MIME, extension, album `RELATIVE_PATH`,
 * and `DATE_TAKEN`/`DATE_MODIFIED` preservation) and Step 4 (Batch OS Trash API with
 * double-verification, non-MediaStore URI separation, Binder-safe 100-URI chunking,
 * and zero silent deletion on API 26–29).
 */
class AndroidGalleryCommitter(
    private val mediaStorePort: GalleryMediaStorePort,
    private val trashHostRegistry: TrashConfirmationHostRegistry,
    private val clockMillis: () -> Long = { System.currentTimeMillis() },
    private val trashChunkSize: Int = MAX_TRASH_CHUNK_SIZE,
) {
    constructor(
        applicationContext: Context,
        trashHostRegistry: TrashConfirmationHostRegistry,
    ) : this(
        mediaStorePort = AndroidGalleryMediaStorePort(applicationContext.applicationContext),
        trashHostRegistry = trashHostRegistry,
    )

    fun commitCompressedMedia(request: GalleryCommitRequest): GalleryCommitOutcome {
        val tempFile = request.compressedTempFile
        if (!tempFile.exists() || !tempFile.isFile || tempFile.length() <= 0L) {
            return GalleryCommitOutcome(
                success = false,
                errorMessage = "Compressed temp output is missing or empty before gallery commit.",
            )
        }

        val originalMeta = mediaStorePort.queryOriginalMetadata(request.sourceUri, request.mediaType)

        // MIME & Extension Lock: derive strictly from actual compressed output, never blindly from original.
        val (resolvedMimeType, resolvedExtension) = resolveOutputMimeAndExtension(
            outputMimeType = request.outputMimeType,
            tempFile = tempFile,
            mediaType = request.mediaType,
        )

        val baseDisplayName = originalMeta?.displayName?.takeIf { it.isNotBlank() }
            ?: request.fallbackDisplayName.takeIf { it.isNotBlank() }
            ?: tempFile.name
        val cleanDisplayName = buildNonCollidingDisplayName(baseDisplayName, resolvedExtension)

        // Timestamp Lock: strict ms (DATE_TAKEN) vs seconds (DATE_MODIFIED).
        val effectiveDateTakenMs = computeEffectiveDateTakenMs(
            originalDateTakenMs = originalMeta?.dateTakenMs ?: 0L,
            originalDateModifiedSec = originalMeta?.dateModifiedSec ?: 0L,
            fallbackCreationTimeMs = request.fallbackCreationTimeMs,
            nowMs = clockMillis(),
        )
        val effectiveDateModifiedSec = effectiveDateTakenMs / 1000L

        // R03-Q micro-fix: stamp DateTimeOriginal on local temp JPEG BEFORE MediaStore copy
        // so post-IS_PENDING=0 rescans do not wipe DATE_TAKEN when source lacked EXIF.
        ensureJpegDateTimeOriginalOnTempFile(
            tempFile = tempFile,
            mediaType = request.mediaType,
            stripPrivacyMetadata = request.stripPrivacyMetadata,
            outputMimeType = resolvedMimeType,
            effectiveDateTakenMs = effectiveDateTakenMs,
        )
        val bytesAfterExif = tempFile.length()
        if (bytesAfterExif <= 0L) {
            return GalleryCommitOutcome(
                success = false,
                errorMessage = "Compressed temp became empty after EXIF stamp.",
            )
        }

        val relativePath = resolveRelativePath(
            originalRelativePath = originalMeta?.relativePath,
            fallbackAlbumName = request.fallbackAlbumName,
            mediaType = request.mediaType,
        )

        return if (mediaStorePort.sdkInt >= Build.VERSION_CODES.Q) {
            commitScopedStorageApi29Plus(
                tempFile = tempFile,
                expectedSize = bytesAfterExif,
                mediaType = request.mediaType,
                displayName = cleanDisplayName,
                mimeType = resolvedMimeType,
                relativePath = relativePath,
                dateTakenMs = effectiveDateTakenMs,
                dateModifiedSec = effectiveDateModifiedSec,
            )
        } else {
            commitLegacyApi26To28(
                tempFile = tempFile,
                originalMeta = originalMeta,
                fallbackAlbumName = request.fallbackAlbumName,
                mediaType = request.mediaType,
                displayName = cleanDisplayName,
                mimeType = resolvedMimeType,
                dateTakenMs = effectiveDateTakenMs,
                dateModifiedSec = effectiveDateModifiedSec,
            )
        }
    }

    /**
     * Writes missing DateTime* EXIF tags on the local aeroshrink_work temp JPEG only.
     * Never opens ExifInterface on a MediaStore ParcelFileDescriptor (FUSE hazards on API 29–35).
     */
    internal fun ensureJpegDateTimeOriginalOnTempFile(
        tempFile: File,
        mediaType: BatchMediaType,
        stripPrivacyMetadata: Boolean,
        outputMimeType: String,
        effectiveDateTakenMs: Long,
    ) {
        if (mediaType != BatchMediaType.IMAGE) return
        if (stripPrivacyMetadata) return
        if (!outputMimeType.equals("image/jpeg", ignoreCase = true)) return
        if (effectiveDateTakenMs <= 0L) return
        if (!tempFile.isFile || tempFile.length() <= 0L) return
        if (!hasJpegStartOfImage(tempFile)) return

        try {
            val exif = ExifInterface(tempFile.absolutePath)
            val existing = exif.getAttribute(ExifInterface.TAG_DATETIME_ORIGINAL)
            if (!existing.isNullOrBlank()) return

            val formatted = formatExifDateTime(effectiveDateTakenMs)
            exif.setAttribute(ExifInterface.TAG_DATETIME_ORIGINAL, formatted)
            exif.setAttribute(ExifInterface.TAG_DATETIME_DIGITIZED, formatted)
            exif.setAttribute(ExifInterface.TAG_DATETIME, formatted)
            formatExifOffset(effectiveDateTakenMs)?.let { offset ->
                exif.setAttribute(ExifInterface.TAG_OFFSET_TIME_ORIGINAL, offset)
            }
            exif.saveAttributes()
        } catch (_: Throwable) {
            // Best-effort only: never block gallery commit if EXIF rewrite fails.
        }
    }

    private fun hasJpegStartOfImage(file: File): Boolean {
        return try {
            FileInputStream(file).use { input ->
                val b0 = input.read()
                val b1 = input.read()
                b0 == 0xFF && b1 == 0xD8
            }
        } catch (_: Throwable) {
            false
        }
    }

    private fun formatExifDateTime(epochMs: Long): String {
        val formatter = SimpleDateFormat("yyyy:MM:dd HH:mm:ss", Locale.US)
        formatter.timeZone = TimeZone.getDefault()
        return formatter.format(Date(epochMs))
    }

    private fun formatExifOffset(epochMs: Long): String? {
        return try {
            val tz = TimeZone.getDefault()
            val offsetMs = tz.getOffset(epochMs).toLong()
            val totalMinutes = TimeUnit.MILLISECONDS.toMinutes(kotlin.math.abs(offsetMs)).toInt()
            val hours = totalMinutes / 60
            val minutes = totalMinutes % 60
            val sign = if (offsetMs >= 0) "+" else "-"
            String.format(Locale.US, "%s%02d:%02d", sign, hours, minutes)
        } catch (_: Throwable) {
            null
        }
    }

    private fun commitScopedStorageApi29Plus(
        tempFile: File,
        expectedSize: Long,
        mediaType: BatchMediaType,
        displayName: String,
        mimeType: String,
        relativePath: String,
        dateTakenMs: Long,
        dateModifiedSec: Long,
    ): GalleryCommitOutcome {
        val insertedUri = try {
            mediaStorePort.insertPendingRow(
                mediaType = mediaType,
                displayName = displayName,
                mimeType = mimeType,
                relativePath = relativePath,
                dateTakenMs = dateTakenMs,
                dateModifiedSec = dateModifiedSec,
            )
        } catch (t: Throwable) {
            return GalleryCommitOutcome(
                success = false,
                errorMessage = "MediaStore insert failed: ${t.message ?: t.javaClass.simpleName}",
            )
        } ?: return GalleryCommitOutcome(
            success = false,
            errorMessage = "MediaStore insert returned null URI.",
        )

        try {
            val outputStream = mediaStorePort.openOutputStream(insertedUri)
                ?: throw IOException("Unable to open MediaStore OutputStream for $insertedUri")

            val bytesWritten = FileInputStream(tempFile).use { input ->
                outputStream.use { output ->
                    copyStream64K(input, output)
                }
            }

            if (bytesWritten != expectedSize || bytesWritten <= 0L) {
                throw IOException("MediaStore write mismatch: wrote $bytesWritten bytes, expected $expectedSize bytes.")
            }

            if (!mediaStorePort.verifyReadableSize(insertedUri, expectedSize)) {
                throw IOException("Post-write MediaStore readability verification failed for $insertedUri.")
            }

            if (!mediaStorePort.publishPendingRow(insertedUri, dateTakenMs, dateModifiedSec)) {
                throw IOException("Failed to clear IS_PENDING=0 for $insertedUri.")
            }

            return GalleryCommitOutcome(
                success = true,
                committedUri = insertedUri.toString(),
                displayName = displayName,
                resolvedMimeType = mimeType,
                effectiveDateTakenMs = dateTakenMs,
            )
        } catch (t: Throwable) {
            // Mandatory rollback: zero orphan IS_PENDING rows on failure.
            runCatching { mediaStorePort.deletePendingRow(insertedUri) }
            val message = t.message ?: "Atomic gallery commit failed."
            return GalleryCommitOutcome(
                success = false,
                errorMessage = message,
                insufficientStorage = StorageFailureSignals.isOutOfSpace(message),
            )
        }
    }

    private fun commitLegacyApi26To28(
        tempFile: File,
        originalMeta: OriginalMediaMetadata?,
        fallbackAlbumName: String?,
        mediaType: BatchMediaType,
        displayName: String,
        mimeType: String,
        dateTakenMs: Long,
        dateModifiedSec: Long,
    ): GalleryCommitOutcome {
        val targetDir = resolveLegacyDirectory(
            legacyDirectoryPath = originalMeta?.legacyDirectoryPath,
            fallbackAlbumName = fallbackAlbumName,
            mediaType = mediaType,
        )
        return try {
            val committed = mediaStorePort.commitLegacyFile(
                compressedTempFile = tempFile,
                targetDirectory = targetDir,
                displayName = displayName,
                mimeType = mimeType,
                mediaType = mediaType,
                dateTakenMs = dateTakenMs,
                dateModifiedSec = dateModifiedSec,
            )
            if (committed == null) {
                GalleryCommitOutcome(
                    success = false,
                    errorMessage = "Legacy MediaStore registration returned null URI.",
                )
            } else {
                GalleryCommitOutcome(
                    success = true,
                    committedUri = committed.toString(),
                    displayName = displayName,
                    resolvedMimeType = mimeType,
                    effectiveDateTakenMs = dateTakenMs,
                )
            }
        } catch (t: Throwable) {
            val message = t.message ?: "Legacy gallery commit failed."
            GalleryCommitOutcome(
                success = false,
                errorMessage = message,
                insufficientStorage = StorageFailureSignals.isOutOfSpace(message),
            )
        }
    }

    /**
     * Step 4 — Explicit user-confirmed OS Trash API.
     * - Double-verifies every `compressedUri` still exists before trashing `originalUri`.
     * - Normalizes URIs to `content://media/...` and separates non-MediaStore URIs into
     *   `skippedNonGalleryCount` (never throwing `IllegalArgumentException`).
     * - On API 26–29: ALWAYS returns [TrashOutcomeStatus.REQUIRES_MANUAL_CONFIRMATION] — NEVER silently deletes!
     * - On API 30+: chunks URIs (max 100 per chunk) and routes `MediaStore.createTrashRequest`
     *   through [TrashConfirmationHostRegistry] (failing fast if Activity is detached).
     */
    fun visibleByteCount(uriString: String): Long = mediaStorePort.visibleByteCount(uriString)

    suspend fun trashOriginals(
        jobId: String,
        untrashedMappings: List<SafetyNetItemMapping>,
    ): TrashExecutionOutcome {
        if (untrashedMappings.isEmpty()) {
            return TrashExecutionOutcome(
                result = TrashOriginalsResult(
                    jobId = jobId,
                    status = TrashOutcomeStatus.NOTHING_TO_TRASH,
                    requestedCount = 0L,
                    trashedCount = 0L,
                    skippedNonGalleryCount = 0L,
                    bytesMarkedForTrash = 0L,
                    trashExpiresAtEpochMs = 0L,
                    message = "No untrashed original files remain for this batch.",
                ),
                trashedMappingIds = emptyList(),
                safetyNetTrashStatus = SafetyNetTrashStatus.PENDING,
                trashedAtEpochMs = 0L,
            )
        }

        // Double verification: never trash an original unless its compressed replacement still exists.
        val verifiedMappings = untrashedMappings.filter { mapping ->
            mediaStorePort.existsInGallery(mapping.compressedUri)
        }
        if (verifiedMappings.isEmpty()) {
            return TrashExecutionOutcome(
                result = TrashOriginalsResult(
                    jobId = jobId,
                    status = TrashOutcomeStatus.NOTHING_TO_TRASH,
                    requestedCount = 0L,
                    trashedCount = 0L,
                    skippedNonGalleryCount = 0L,
                    bytesMarkedForTrash = 0L,
                    trashExpiresAtEpochMs = 0L,
                    message = "Compressed replacements could not be verified in gallery; originals kept safely.",
                ),
                trashedMappingIds = emptyList(),
                safetyNetTrashStatus = SafetyNetTrashStatus.PENDING,
                trashedAtEpochMs = 0L,
            )
        }

        val galleryCandidates = mutableListOf<Pair<SafetyNetItemMapping, Uri>>()
        var skippedNonGalleryCount = 0L

        for (mapping in verifiedMappings) {
            val normalizedUri = mediaStorePort.normalizeToMediaStoreUri(mapping.originalUri)
            if (normalizedUri != null && isMediaStoreUri(normalizedUri)) {
                galleryCandidates.add(mapping to normalizedUri)
            } else {
                skippedNonGalleryCount += 1L
            }
        }

        val requestedCount = galleryCandidates.size.toLong()
        val totalCandidateBytes = galleryCandidates.sumOf { it.first.originalSizeBytes.coerceAtLeast(0L) }

        if (galleryCandidates.isEmpty()) {
            return TrashExecutionOutcome(
                result = TrashOriginalsResult(
                    jobId = jobId,
                    status = TrashOutcomeStatus.NOTHING_TO_TRASH,
                    requestedCount = 0L,
                    trashedCount = 0L,
                    skippedNonGalleryCount = skippedNonGalleryCount,
                    bytesMarkedForTrash = 0L,
                    trashExpiresAtEpochMs = 0L,
                    message = "All originals are non-gallery files and cannot be moved via Android MediaStore Trash.",
                ),
                trashedMappingIds = emptyList(),
                safetyNetTrashStatus = SafetyNetTrashStatus.MANUAL_REQUIRED,
                trashedAtEpochMs = 0L,
            )
        }

        // API 26-29 Lock: Android < 11 lacks 30-day OS Trash API -> NEVER silently permanently delete!
        if (mediaStorePort.sdkInt < Build.VERSION_CODES.R) {
            return TrashExecutionOutcome(
                result = TrashOriginalsResult(
                    jobId = jobId,
                    status = TrashOutcomeStatus.REQUIRES_MANUAL_CONFIRMATION,
                    requestedCount = requestedCount,
                    trashedCount = 0L,
                    skippedNonGalleryCount = skippedNonGalleryCount,
                    bytesMarkedForTrash = totalCandidateBytes,
                    trashExpiresAtEpochMs = 0L,
                    message = "Android 10 and earlier do not support 30-day system Trash. Originals were preserved safely; please review and delete manually.",
                ),
                trashedMappingIds = emptyList(),
                safetyNetTrashStatus = SafetyNetTrashStatus.MANUAL_REQUIRED,
                trashedAtEpochMs = 0L,
            )
        }

        // Detached Activity guard: fail fast without hanging Pigeon @async!
        if (trashHostRegistry.currentHost() == null) {
            return TrashExecutionOutcome(
                result = TrashOriginalsResult(
                    jobId = jobId,
                    status = TrashOutcomeStatus.REQUIRES_MANUAL_CONFIRMATION,
                    requestedCount = requestedCount,
                    trashedCount = 0L,
                    skippedNonGalleryCount = skippedNonGalleryCount,
                    bytesMarkedForTrash = totalCandidateBytes,
                    trashExpiresAtEpochMs = 0L,
                    message = "Foreground activity is unavailable to present the Android OS Trash confirmation dialog.",
                ),
                trashedMappingIds = emptyList(),
                safetyNetTrashStatus = SafetyNetTrashStatus.MANUAL_REQUIRED,
                trashedAtEpochMs = 0L,
            )
        }

        val effectiveChunkSize = trashChunkSize.coerceIn(1, MAX_TRASH_CHUNK_SIZE)
        val chunks = galleryCandidates.chunked(effectiveChunkSize)
        val trashedMappings = mutableListOf<SafetyNetItemMapping>()

        for (chunk in chunks) {
            val chunkUris = chunk.map { it.second }
            val intentSender = try {
                mediaStorePort.createTrashIntentSender(chunkUris)
            } catch (sec: SecurityException) {
                val nowMs = clockMillis()
                val trashedBytes = trashedMappings.sumOf { it.originalSizeBytes.coerceAtLeast(0L) }
                val expiresAt = if (trashedMappings.isNotEmpty()) nowMs + BatchQueueDatabase.SAFETY_NET_RETENTION_MS else 0L
                return TrashExecutionOutcome(
                    result = TrashOriginalsResult(
                        jobId = jobId,
                        status = TrashOutcomeStatus.PERMISSION_DENIED,
                        requestedCount = requestedCount,
                        trashedCount = trashedMappings.size.toLong(),
                        skippedNonGalleryCount = skippedNonGalleryCount,
                        bytesMarkedForTrash = trashedBytes,
                        trashExpiresAtEpochMs = expiresAt,
                        message = sec.message ?: "Permission denied creating MediaStore trash request.",
                    ),
                    trashedMappingIds = trashedMappings.map { it.mappingId },
                    safetyNetTrashStatus = if (trashedMappings.isNotEmpty()) SafetyNetTrashStatus.PARTIAL else SafetyNetTrashStatus.PENDING,
                    trashedAtEpochMs = if (trashedMappings.isNotEmpty()) nowMs else 0L,
                )
            } catch (t: Throwable) {
                val nowMs = clockMillis()
                val trashedBytes = trashedMappings.sumOf { it.originalSizeBytes.coerceAtLeast(0L) }
                val expiresAt = if (trashedMappings.isNotEmpty()) nowMs + BatchQueueDatabase.SAFETY_NET_RETENTION_MS else 0L
                return TrashExecutionOutcome(
                    result = TrashOriginalsResult(
                        jobId = jobId,
                        status = TrashOutcomeStatus.FAILED,
                        requestedCount = requestedCount,
                        trashedCount = trashedMappings.size.toLong(),
                        skippedNonGalleryCount = skippedNonGalleryCount,
                        bytesMarkedForTrash = trashedBytes,
                        trashExpiresAtEpochMs = expiresAt,
                        message = t.message ?: "Failed to create MediaStore trash request.",
                    ),
                    trashedMappingIds = trashedMappings.map { it.mappingId },
                    safetyNetTrashStatus = if (trashedMappings.isNotEmpty()) SafetyNetTrashStatus.PARTIAL else SafetyNetTrashStatus.PENDING,
                    trashedAtEpochMs = if (trashedMappings.isNotEmpty()) nowMs else 0L,
                )
            }

            val confirmation = awaitConfirmation(intentSender)
            when (confirmation) {
                IntentSenderConfirmationResult.ALLOWED -> {
                    trashedMappings.addAll(chunk.map { it.first })
                }
                IntentSenderConfirmationResult.DENIED -> {
                    val nowMs = clockMillis()
                    val trashedBytes = trashedMappings.sumOf { it.originalSizeBytes.coerceAtLeast(0L) }
                    val expiresAt = if (trashedMappings.isNotEmpty()) nowMs + BatchQueueDatabase.SAFETY_NET_RETENTION_MS else 0L
                    return TrashExecutionOutcome(
                        result = TrashOriginalsResult(
                            jobId = jobId,
                            status = TrashOutcomeStatus.USER_CANCELLED,
                            requestedCount = requestedCount,
                            trashedCount = trashedMappings.size.toLong(),
                            skippedNonGalleryCount = skippedNonGalleryCount,
                            bytesMarkedForTrash = trashedBytes,
                            trashExpiresAtEpochMs = expiresAt,
                            message = "User declined OS Trash confirmation; untouched originals remain intact.",
                        ),
                        trashedMappingIds = trashedMappings.map { it.mappingId },
                        safetyNetTrashStatus = if (trashedMappings.isNotEmpty()) SafetyNetTrashStatus.PARTIAL else SafetyNetTrashStatus.USER_CANCELLED,
                        trashedAtEpochMs = if (trashedMappings.isNotEmpty()) nowMs else 0L,
                    )
                }
                IntentSenderConfirmationResult.UNAVAILABLE_ACTIVITY -> {
                    val nowMs = clockMillis()
                    val trashedBytes = trashedMappings.sumOf { it.originalSizeBytes.coerceAtLeast(0L) }
                    val expiresAt = if (trashedMappings.isNotEmpty()) nowMs + BatchQueueDatabase.SAFETY_NET_RETENTION_MS else 0L
                    return TrashExecutionOutcome(
                        result = TrashOriginalsResult(
                            jobId = jobId,
                            status = TrashOutcomeStatus.REQUIRES_MANUAL_CONFIRMATION,
                            requestedCount = requestedCount,
                            trashedCount = trashedMappings.size.toLong(),
                            skippedNonGalleryCount = skippedNonGalleryCount,
                            bytesMarkedForTrash = trashedBytes,
                            trashExpiresAtEpochMs = expiresAt,
                            message = "Activity detached before Trash confirmation completed.",
                        ),
                        trashedMappingIds = trashedMappings.map { it.mappingId },
                        safetyNetTrashStatus = if (trashedMappings.isNotEmpty()) SafetyNetTrashStatus.PARTIAL else SafetyNetTrashStatus.MANUAL_REQUIRED,
                        trashedAtEpochMs = if (trashedMappings.isNotEmpty()) nowMs else 0L,
                    )
                }
                IntentSenderConfirmationResult.FAILED -> {
                    val nowMs = clockMillis()
                    val trashedBytes = trashedMappings.sumOf { it.originalSizeBytes.coerceAtLeast(0L) }
                    val expiresAt = if (trashedMappings.isNotEmpty()) nowMs + BatchQueueDatabase.SAFETY_NET_RETENTION_MS else 0L
                    return TrashExecutionOutcome(
                        result = TrashOriginalsResult(
                            jobId = jobId,
                            status = TrashOutcomeStatus.FAILED,
                            requestedCount = requestedCount,
                            trashedCount = trashedMappings.size.toLong(),
                            skippedNonGalleryCount = skippedNonGalleryCount,
                            bytesMarkedForTrash = trashedBytes,
                            trashExpiresAtEpochMs = expiresAt,
                            message = "Unable to launch OS Trash confirmation dialog.",
                        ),
                        trashedMappingIds = trashedMappings.map { it.mappingId },
                        safetyNetTrashStatus = if (trashedMappings.isNotEmpty()) SafetyNetTrashStatus.PARTIAL else SafetyNetTrashStatus.PENDING,
                        trashedAtEpochMs = if (trashedMappings.isNotEmpty()) nowMs else 0L,
                    )
                }
            }
        }

        val trashedAtMs = clockMillis()
        val expiresAtMs = trashedAtMs + BatchQueueDatabase.SAFETY_NET_RETENTION_MS
        val trashedBytes = trashedMappings.sumOf { it.originalSizeBytes.coerceAtLeast(0L) }
        val allAccountedFor = trashedMappings.size == untrashedMappings.size && skippedNonGalleryCount == 0L
        val safetyStatus = if (allAccountedFor) SafetyNetTrashStatus.TRASHED else SafetyNetTrashStatus.PARTIAL

        return TrashExecutionOutcome(
            result = TrashOriginalsResult(
                jobId = jobId,
                status = TrashOutcomeStatus.TRASHED,
                requestedCount = requestedCount,
                trashedCount = trashedMappings.size.toLong(),
                skippedNonGalleryCount = skippedNonGalleryCount,
                bytesMarkedForTrash = trashedBytes,
                trashExpiresAtEpochMs = expiresAtMs,
                message = "Moved ${trashedMappings.size} original file(s) to Android Trash (30-day recovery window).",
            ),
            trashedMappingIds = trashedMappings.map { it.mappingId },
            safetyNetTrashStatus = safetyStatus,
            trashedAtEpochMs = trashedAtMs,
        )
    }

    private suspend fun awaitConfirmation(
        intentSender: IntentSender,
    ): IntentSenderConfirmationResult = suspendCancellableCoroutine { cont ->
        trashHostRegistry.launchOrFailFast(intentSender) { outcome ->
            if (cont.isActive) {
                cont.resume(outcome)
            }
        }
    }

    companion object {
        const val COPY_BUFFER_BYTES = 64 * 1024
        const val MAX_TRASH_CHUNK_SIZE = 100

        fun isMediaStoreUri(uri: Uri): Boolean {
            return uri.scheme == ContentResolver.SCHEME_CONTENT &&
                uri.authority == MediaStore.AUTHORITY
        }

        fun resolveOutputMimeAndExtension(
            outputMimeType: String?,
            tempFile: File,
            mediaType: BatchMediaType,
        ): Pair<String, String> {
            val normalizedMime = outputMimeType?.trim()?.lowercase(Locale.US)
            if (!normalizedMime.isNullOrBlank()) {
                val extFromMime = when (normalizedMime) {
                    "image/jpeg", "image/jpg" -> "jpg"
                    "image/webp" -> "webp"
                    "image/heic" -> "heic"
                    "image/heif" -> "heif"
                    "image/png" -> "png"
                    "video/mp4" -> "mp4"
                    "video/quicktime" -> "mov"
                    else -> tempFile.extension.lowercase(Locale.US).takeIf { it.isNotBlank() }
                        ?: defaultExtensionForMediaType(mediaType)
                }
                val canonicalMime = if (normalizedMime == "image/jpg") "image/jpeg" else normalizedMime
                return canonicalMime to extFromMime
            }

            val extFromFile = tempFile.extension.trim().lowercase(Locale.US)
            return when (extFromFile) {
                "jpg", "jpeg" -> "image/jpeg" to "jpg"
                "webp" -> "image/webp" to "webp"
                "heic" -> "image/heic" to "heic"
                "heif" -> "image/heif" to "heif"
                "png" -> "image/png" to "png"
                "mp4" -> "video/mp4" to "mp4"
                "mov" -> "video/quicktime" to "mov"
                else -> if (mediaType == BatchMediaType.VIDEO) {
                    "video/mp4" to "mp4"
                } else {
                    "image/jpeg" to "jpg"
                }
            }
        }

        fun buildNonCollidingDisplayName(
            originalDisplayName: String,
            outputExtension: String,
        ): String {
            val sanitizedName = originalDisplayName
                .substringAfterLast('/')
                .substringAfterLast('\\')
                .trim()
            val dotIdx = sanitizedName.lastIndexOf('.')
            val rawStem = if (dotIdx > 0) sanitizedName.substring(0, dotIdx) else sanitizedName
            val cleanStem = rawStem
                .replace(Regex("[^A-Za-z0-9._ -]"), "_")
                .trim()
                .ifBlank { "media" }
            val cleanExt = outputExtension.trimStart('.').lowercase(Locale.US).ifBlank { "bin" }
            val suffixedStem = if (cleanStem.endsWith("_shrunk", ignoreCase = true)) {
                "${cleanStem}_new"
            } else {
                "${cleanStem}_shrunk"
            }
            return "$suffixedStem.$cleanExt"
        }

        fun computeEffectiveDateTakenMs(
            originalDateTakenMs: Long,
            originalDateModifiedSec: Long,
            fallbackCreationTimeMs: Long?,
            nowMs: Long,
        ): Long {
            return when {
                originalDateTakenMs > 0L -> originalDateTakenMs
                originalDateModifiedSec > 0L -> originalDateModifiedSec * 1000L
                fallbackCreationTimeMs != null && fallbackCreationTimeMs > 0L -> fallbackCreationTimeMs
                else -> nowMs
            }
        }

        fun resolveRelativePath(
            originalRelativePath: String?,
            fallbackAlbumName: String?,
            mediaType: BatchMediaType,
        ): String {
            if (!originalRelativePath.isNullOrBlank()) {
                return if (originalRelativePath.endsWith("/")) originalRelativePath else "$originalRelativePath/"
            }
            val rootDir = if (mediaType == BatchMediaType.VIDEO) {
                Environment.DIRECTORY_MOVIES
            } else {
                Environment.DIRECTORY_PICTURES
            }
            val album = fallbackAlbumName
                ?.trim()
                ?.trim('/')
                ?.replace(Regex("[^A-Za-z0-9._ -]"), "_")
                ?.takeIf { it.isNotBlank() }
                ?: "AeroShrink"
            return "$rootDir/$album/"
        }

        private fun resolveLegacyDirectory(
            legacyDirectoryPath: String?,
            fallbackAlbumName: String?,
            mediaType: BatchMediaType,
        ): File {
            if (!legacyDirectoryPath.isNullOrBlank()) {
                return File(legacyDirectoryPath)
            }
            val publicType = if (mediaType == BatchMediaType.VIDEO) {
                Environment.DIRECTORY_MOVIES
            } else {
                Environment.DIRECTORY_PICTURES
            }
            @Suppress("DEPRECATION")
            val baseDir = Environment.getExternalStoragePublicDirectory(publicType)
            val album = fallbackAlbumName
                ?.trim()
                ?.replace(Regex("[^A-Za-z0-9._ -]"), "_")
                ?.takeIf { it.isNotBlank() }
                ?: "AeroShrink"
            return File(baseDir, album)
        }

        private fun defaultExtensionForMediaType(mediaType: BatchMediaType): String {
            return if (mediaType == BatchMediaType.VIDEO) "mp4" else "jpg"
        }

        fun copyStream64K(input: java.io.InputStream, output: OutputStream): Long {
            val buffer = ByteArray(COPY_BUFFER_BYTES)
            var total = 0L
            while (true) {
                val read = input.read(buffer)
                if (read == -1) break
                output.write(buffer, 0, read)
                total += read
            }
            output.flush()
            return total
        }
    }
}
