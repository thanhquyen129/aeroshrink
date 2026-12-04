package com.tbapp.aeroshrink.engine.scanner

import android.content.ContentResolver
import android.content.ContentUris
import android.content.Context
import android.database.Cursor
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import com.tbapp.aeroshrink.engine.queue.MediaStoreUriNormalizer
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean

fun interface MediaStoreCollectionQuerier {
    fun query(
        collection: Uri,
        projection: Array<String>,
        selection: String,
        sortOrder: String,
    ): Cursor?
}

/**
 * Header-only MediaStore indexer. Separate Images / Video queries, API-gated projections,
 * hard filters for pending/trashed/zero-size, and safety-net compressed URI exclusion.
 */
class MediaStoreHeaderIndexer(
    context: Context,
    private val sdkInt: Int = Build.VERSION.SDK_INT,
    private val clockMs: () -> Long = { System.currentTimeMillis() },
    private val querier: MediaStoreCollectionQuerier = MediaStoreCollectionQuerier { collection, projection, selection, sortOrder ->
        context.applicationContext.contentResolver.query(
            collection,
            projection,
            selection,
            null,
            sortOrder,
        )
    },
) {
    private val appContext = context.applicationContext
    private val resolver: ContentResolver = appContext.contentResolver
    val cache = NativeMediaIndexCache()
    private val scanning = AtomicBoolean(false)

    fun scanHeaders(
        excludedUris: Set<String> = emptySet(),
        onProgress: (Double, Int) -> Unit = { _, _ -> },
    ): IndexScanSummary {
        if (!scanning.compareAndSet(false, true)) {
            val snap = cache.snapshot()
            return IndexScanSummary(
                totalItems = snap.size,
                totalBytes = cache.totalBytes(),
                scanDurationMs = 0L,
                scannedAtEpochMs = clockMs(),
            )
        }
        val started = clockMs()
        return try {
            val normalizedExcluded = MediaStoreUriNormalizer.normalizeExclusionSet(excludedUris)
            val collected = ArrayList<IndexedMediaHeader>(512)
            scanCollection(
                collection = imageCollectionUri(),
                isVideo = false,
                excluded = normalizedExcluded,
                out = collected,
            )
            onProgress(0.5, collected.size)
            scanCollection(
                collection = videoCollectionUri(),
                isVideo = true,
                excluded = normalizedExcluded,
                out = collected,
            )
            onProgress(1.0, collected.size)
            cache.replaceAll(collected)
            IndexScanSummary(
                totalItems = collected.size,
                totalBytes = collected.sumOf { it.sizeBytes.coerceAtLeast(0L) },
                scanDurationMs = (clockMs() - started).coerceAtLeast(0L),
                scannedAtEpochMs = clockMs(),
            )
        } finally {
            scanning.set(false)
        }
    }

    fun fetchChunk(offset: Int, limit: Int): List<IndexedMediaHeader> =
        cache.chunk(offset, limit)

    fun enrichSizes(assetIds: List<String>): List<IndexedMediaHeader> {
        if (assetIds.isEmpty()) return emptyList()
        val updates = LinkedHashMap<String, IndexedMediaHeader>()
        for (id in assetIds) {
            val existing = cache.findById(id) ?: continue
            val uri = Uri.parse(existing.sourceUri)
            val size = querySize(uri) ?: existing.sizeBytes
            val updated = existing.copy(
                sizeBytes = size,
                sizeResolved = size > 0L,
                isCloudOnly = size <= 0L,
            )
            updates[id] = updated
        }
        cache.updateSizes(updates)
        return updates.values.toList()
    }

    private fun scanCollection(
        collection: Uri,
        isVideo: Boolean,
        excluded: Set<String>,
        out: MutableList<IndexedMediaHeader>,
    ) {
        val projection = buildProjection(isVideo)
        val selection = buildSelection()
        querier.query(collection, projection, selection, sortOrder())?.use { cursor ->
            val idIdx = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns._ID)
            val nameIdx = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns.DISPLAY_NAME)
            val mimeIdx = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns.MIME_TYPE)
            val sizeIdx = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns.SIZE)
            val widthIdx = cursor.getColumnIndex(MediaStore.MediaColumns.WIDTH)
            val heightIdx = cursor.getColumnIndex(MediaStore.MediaColumns.HEIGHT)
            val dateTakenIdx = cursor.getColumnIndex(dateTakenColumn(isVideo))
            val dateAddedIdx = cursor.getColumnIndex(MediaStore.MediaColumns.DATE_ADDED)
            val dateModifiedIdx = cursor.getColumnIndex(MediaStore.MediaColumns.DATE_MODIFIED)
            val durationIdx = if (isVideo) {
                cursor.getColumnIndex(MediaStore.Video.Media.DURATION)
            } else {
                -1
            }
            val bucketIdx = cursor.getColumnIndex(MediaStore.MediaColumns.BUCKET_DISPLAY_NAME)
            val relativeIdx = if (sdkInt >= Build.VERSION_CODES.Q) {
                cursor.getColumnIndex(MediaStore.MediaColumns.RELATIVE_PATH)
            } else {
                -1
            }
            val favoriteIdx = if (sdkInt >= Build.VERSION_CODES.R) {
                cursor.getColumnIndex(MediaStore.MediaColumns.IS_FAVORITE)
            } else {
                -1
            }

            while (cursor.moveToNext()) {
                val id = cursor.getLong(idIdx)
                val contentUri = ContentUris.withAppendedId(collection, id)
                val uriString = contentUri.toString()
                if (MediaStoreUriNormalizer.matchesNormalizedSet(uriString, excluded)) {
                    continue
                }
                val size = cursor.getLong(sizeIdx)
                if (size <= 0L) continue

                val mime = cursor.getStringOrNull(mimeIdx)
                val displayName = cursor.getStringOrNull(nameIdx) ?: "media_$id"
                val relativePath = if (relativeIdx >= 0) cursor.getStringOrNull(relativeIdx) else null
                val kind = classifyKind(
                    isVideo = isVideo,
                    mime = mime,
                    displayName = displayName,
                    relativePath = relativePath,
                )
                val createdMs = resolveCreatedMs(
                    dateTakenMs = if (dateTakenIdx >= 0) cursor.getLong(dateTakenIdx) else 0L,
                    dateAddedSec = if (dateAddedIdx >= 0) cursor.getLong(dateAddedIdx) else 0L,
                    dateModifiedSec = if (dateModifiedIdx >= 0) cursor.getLong(dateModifiedIdx) else 0L,
                )
                val durationMs = if (durationIdx >= 0) cursor.getLong(durationIdx).coerceAtLeast(0L) else 0L
                out.add(
                    IndexedMediaHeader(
                        assetId = id.toString(),
                        sourceUri = uriString,
                        displayName = displayName,
                        kind = kind,
                        sizeBytes = size,
                        width = if (widthIdx >= 0) cursor.getInt(widthIdx).coerceAtLeast(0) else 0,
                        height = if (heightIdx >= 0) cursor.getInt(heightIdx).coerceAtLeast(0) else 0,
                        durationMs = durationMs,
                        createdAtEpochMs = createdMs,
                        isFavorite = favoriteIdx >= 0 && cursor.getInt(favoriteIdx) == 1,
                        isCloudOnly = false,
                        sizeResolved = true,
                        albumName = if (bucketIdx >= 0) cursor.getStringOrNull(bucketIdx) else null,
                        mimeType = mime,
                    ),
                )
            }
        }
    }

    /** Visible for JVM unit tests — Images must never request DURATION. */
    internal fun buildProjection(isVideo: Boolean): Array<String> {
        val cols = ArrayList<String>(16)
        cols.add(MediaStore.MediaColumns._ID)
        cols.add(MediaStore.MediaColumns.DISPLAY_NAME)
        cols.add(MediaStore.MediaColumns.MIME_TYPE)
        cols.add(MediaStore.MediaColumns.SIZE)
        cols.add(MediaStore.MediaColumns.WIDTH)
        cols.add(MediaStore.MediaColumns.HEIGHT)
        cols.add(MediaStore.MediaColumns.DATE_ADDED)
        cols.add(MediaStore.MediaColumns.DATE_MODIFIED)
        cols.add(MediaStore.MediaColumns.BUCKET_DISPLAY_NAME)
        cols.add(dateTakenColumn(isVideo))
        if (isVideo) {
            cols.add(MediaStore.Video.Media.DURATION)
        }
        if (sdkInt >= Build.VERSION_CODES.Q) {
            cols.add(MediaStore.MediaColumns.RELATIVE_PATH)
            cols.add(MediaStore.MediaColumns.IS_PENDING)
        }
        if (sdkInt >= Build.VERSION_CODES.R) {
            cols.add(MediaStore.MediaColumns.IS_TRASHED)
            cols.add(MediaStore.MediaColumns.IS_FAVORITE)
        }
        return cols.toTypedArray()
    }

    /** Visible for JVM unit tests — hard filters SIZE/IS_PENDING/IS_TRASHED. */
    internal fun buildSelection(): String {
        val parts = ArrayList<String>(3)
        parts.add("${MediaStore.MediaColumns.SIZE} > 0")
        if (sdkInt >= Build.VERSION_CODES.Q) {
            parts.add("${MediaStore.MediaColumns.IS_PENDING} = 0")
        }
        if (sdkInt >= Build.VERSION_CODES.R) {
            parts.add("${MediaStore.MediaColumns.IS_TRASHED} = 0")
        }
        return parts.joinToString(" AND ")
    }

    private fun sortOrder(): String = "${MediaStore.MediaColumns.DATE_ADDED} DESC"

    private fun dateTakenColumn(isVideo: Boolean): String =
        if (isVideo) MediaStore.Video.Media.DATE_TAKEN else MediaStore.Images.Media.DATE_TAKEN

    private fun imageCollectionUri(): Uri =
        if (sdkInt >= Build.VERSION_CODES.Q) {
            MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL)
        } else {
            MediaStore.Images.Media.EXTERNAL_CONTENT_URI
        }

    private fun videoCollectionUri(): Uri =
        if (sdkInt >= Build.VERSION_CODES.Q) {
            MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL)
        } else {
            MediaStore.Video.Media.EXTERNAL_CONTENT_URI
        }

    private fun classifyKind(
        isVideo: Boolean,
        mime: String?,
        displayName: String,
        relativePath: String?,
    ): IndexedMediaKind {
        val mimeLower = mime?.lowercase(Locale.US).orEmpty()
        val nameLower = displayName.lowercase(Locale.US)
        val pathLower = relativePath?.lowercase(Locale.US).orEmpty()
        if (isVideo) return IndexedMediaKind.VIDEO
        if (mimeLower.contains("raw") ||
            nameLower.endsWith(".dng") ||
            nameLower.endsWith(".cr2") ||
            nameLower.endsWith(".nef") ||
            pathLower.contains("/raw/")
        ) {
            return IndexedMediaKind.RAW_STILL
        }
        if (pathLower.contains("screenshot") ||
            nameLower.contains("screenshot") ||
            (mimeLower == "image/png" && pathLower.contains("screenshots"))
        ) {
            return IndexedMediaKind.SCREENSHOT
        }
        if (nameLower.contains("mvimg") ||
            nameLower.contains("motion") ||
            mimeLower.contains("motion")
        ) {
            return IndexedMediaKind.MOTION_PHOTO
        }
        if (mimeLower.startsWith("image/")) return IndexedMediaKind.IMAGE
        return IndexedMediaKind.UNKNOWN
    }

    private fun resolveCreatedMs(
        dateTakenMs: Long,
        dateAddedSec: Long,
        dateModifiedSec: Long,
    ): Long {
        if (dateTakenMs > 0L) return dateTakenMs
        if (dateAddedSec > 0L) return dateAddedSec * 1000L
        if (dateModifiedSec > 0L) return dateModifiedSec * 1000L
        return 0L
    }

    private fun querySize(uri: Uri): Long? {
        resolver.query(
            uri,
            arrayOf(MediaStore.MediaColumns.SIZE),
            null,
            null,
            null,
        )?.use { cursor ->
            if (cursor.moveToFirst()) {
                return cursor.getLong(0)
            }
        }
        return null
    }

    private fun Cursor.getStringOrNull(index: Int): String? {
        if (index < 0 || isNull(index)) return null
        return getString(index)
    }
}
