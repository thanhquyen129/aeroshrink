package com.tbapp.aeroshrink.engine.queue

import com.tbapp.aeroshrink.bridge.SafetyNetItemMapping

/**
 * Picks Safety Net rows that may be offered to the OS Trash dialog.
 * A row is eligible only when the caller asked for its original, the original
 * is not in a live batch, and both the original and the compressed copy are
 * still visible with size greater than zero.
 */
internal object GalleryTrashSelection {
    fun select(
        mappings: List<SafetyNetItemMapping>,
        requestedOriginalUris: Set<String>,
        liveSourceUris: Set<String>,
        visibleBytes: (String) -> Long,
    ): List<SafetyNetItemMapping> {
        if (requestedOriginalUris.isEmpty() || mappings.isEmpty()) return emptyList()
        val requested = MediaStoreUriNormalizer.normalizeExclusionSet(requestedOriginalUris)
        val live = MediaStoreUriNormalizer.normalizeExclusionSet(liveSourceUris)
        return mappings.filter { mapping ->
            MediaStoreUriNormalizer.matchesNormalizedSet(mapping.originalUri, requested) &&
                !MediaStoreUriNormalizer.matchesNormalizedSet(mapping.originalUri, live) &&
                visibleBytes(mapping.originalUri) > 0L &&
                visibleBytes(mapping.compressedUri) > 0L
        }
    }
}
