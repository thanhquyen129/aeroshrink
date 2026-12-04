package com.tbapp.aeroshrink.engine.scanner

enum class IndexedMediaKind {
    IMAGE,
    VIDEO,
    MOTION_PHOTO,
    LIVE_PHOTO,
    RAW_STILL,
    SCREENSHOT,
    UNKNOWN,
}

data class IndexedMediaHeader(
    val assetId: String,
    val sourceUri: String,
    val displayName: String,
    val kind: IndexedMediaKind,
    val sizeBytes: Long,
    val width: Int,
    val height: Int,
    val durationMs: Long,
    val createdAtEpochMs: Long,
    val isFavorite: Boolean,
    val isCloudOnly: Boolean,
    val sizeResolved: Boolean,
    val albumName: String?,
    val mimeType: String?,
)

data class IndexScanSummary(
    val totalItems: Int,
    val totalBytes: Long,
    val scanDurationMs: Long,
    val scannedAtEpochMs: Long,
)

class NativeMediaIndexCache {
    @Volatile
    private var items: List<IndexedMediaHeader> = emptyList()

    fun replaceAll(next: List<IndexedMediaHeader>) {
        items = next.toList()
    }

    fun snapshot(): List<IndexedMediaHeader> = items

    fun chunk(offset: Int, limit: Int): List<IndexedMediaHeader> {
        if (offset < 0 || limit <= 0 || offset >= items.size) return emptyList()
        val end = (offset + limit).coerceAtMost(items.size)
        return items.subList(offset, end)
    }

    fun updateSizes(updates: Map<String, IndexedMediaHeader>) {
        if (updates.isEmpty()) return
        items = items.map { existing -> updates[existing.assetId] ?: existing }
    }

    fun findById(assetId: String): IndexedMediaHeader? =
        items.firstOrNull { it.assetId == assetId }

    fun totalBytes(): Long = items.sumOf { it.sizeBytes.coerceAtLeast(0L) }
}
