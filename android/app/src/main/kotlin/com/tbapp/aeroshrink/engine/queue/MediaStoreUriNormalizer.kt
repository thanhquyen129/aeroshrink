package com.tbapp.aeroshrink.engine.queue

import java.util.Locale

/**
 * Canonicalizes Android MediaStore content URIs so API 29+ volume aliases
 * (`content://media/external_primary/...` vs `content://media/external/...`)
 * always match consistently across `safety_net_mappings`, `batch_items`, and
 * `MediaStoreOvernightScanner`.
 */
object MediaStoreUriNormalizer {
    private const val PREFIX_EXTERNAL = "content://media/external/"
    private const val PREFIX_EXTERNAL_PRIMARY = "content://media/external_primary/"

    /**
     * Extracts a canonical `media:<type>:<id>` key for standard MediaStore item URIs:
     * - `content://media/external_primary/images/media/42` -> `media:images:42`
     * - `content://media/external/images/media/42` -> `media:images:42`
     * - `content://media/external_primary/video/media/99?requireOriginal=1` -> `media:video:99`
     * - `content://media/external/file/7` -> `media:file:7`
     *
     * Returns `null` for non-MediaStore URIs or URIs without a numeric trailing item ID.
     */
    fun canonicalKey(rawUri: String?): String? {
        val cleaned = stripQueryAndFragment(rawUri) ?: return null
        val pathAfterVolume = extractExternalVolumePath(cleaned) ?: return null
        val segments = pathAfterVolume.split('/').filter { it.isNotEmpty() }
        if (segments.size < 2) return null
        val idSegment = segments.last()
        if (idSegment.toLongOrNull() == null) return null
        val type = segments.first().lowercase(Locale.US)
        return "media:$type:$idSegment"
    }

    /**
     * Expands [rawUri] into its raw string plus all equivalent canonical/volume forms:
     * - raw trimmed URI
     * - query/fragment-stripped URI
     * - `content://media/external/<path>` and `content://media/external_primary/<path>`
     * - canonical `media:<type>:<id>` key (when applicable)
     */
    fun expandEquivalentKeys(rawUri: String?): Set<String> {
        val trimmed = rawUri?.trim().orEmpty()
        if (trimmed.isEmpty()) return emptySet()

        val keys = LinkedHashSet<String>(4)
        keys.add(trimmed)

        val cleaned = stripQueryAndFragment(trimmed)
        if (cleaned != null) {
            keys.add(cleaned)
            val pathAfterVolume = extractExternalVolumePath(cleaned)
            if (pathAfterVolume != null) {
                keys.add("$PREFIX_EXTERNAL$pathAfterVolume")
                keys.add("$PREFIX_EXTERNAL_PRIMARY$pathAfterVolume")
            }
            canonicalKey(cleaned)?.let { keys.add(it) }
        }
        return keys
    }

    /**
     * Pre-expands an entire exclusion URI set once so per-row lookup during MediaStore scans
     * executes in O(1) time even if the caller passed raw un-normalized URIs.
     */
    fun normalizeExclusionSet(rawUris: Set<String>): Set<String> {
        if (rawUris.isEmpty()) return emptySet()
        val normalized = HashSet<String>(rawUris.size * 3)
        for (uri in rawUris) {
            normalized.addAll(expandEquivalentKeys(uri))
        }
        return normalized
    }

    /**
     * Returns `true` if [candidateUri] (or any of its canonical/volume equivalents) is present
     * in a pre-normalized exclusion set produced by [normalizeExclusionSet] or
     * [BatchQueueDatabase.loadExcludedOvernightUris].
     */
    fun matchesNormalizedSet(candidateUri: String, normalizedExcludedUris: Set<String>): Boolean {
        if (normalizedExcludedUris.isEmpty()) return false
        if (candidateUri in normalizedExcludedUris) return true
        for (key in expandEquivalentKeys(candidateUri)) {
            if (key in normalizedExcludedUris) return true
        }
        return false
    }

    private fun stripQueryAndFragment(rawUri: String?): String? {
        val trimmed = rawUri?.trim().orEmpty()
        if (trimmed.isEmpty()) return null
        val queryIndex = trimmed.indexOf('?')
        val fragmentIndex = trimmed.indexOf('#')
        val cutIndex = when {
            queryIndex >= 0 && fragmentIndex >= 0 -> minOf(queryIndex, fragmentIndex)
            queryIndex >= 0 -> queryIndex
            fragmentIndex >= 0 -> fragmentIndex
            else -> -1
        }
        return if (cutIndex >= 0) trimmed.substring(0, cutIndex) else trimmed
    }

    private fun extractExternalVolumePath(cleanedUri: String): String? {
        val lower = cleanedUri.lowercase(Locale.US)
        val path = when {
            lower.startsWith(PREFIX_EXTERNAL_PRIMARY) ->
                cleanedUri.substring(PREFIX_EXTERNAL_PRIMARY.length).trimStart('/')
            lower.startsWith(PREFIX_EXTERNAL) ->
                cleanedUri.substring(PREFIX_EXTERNAL.length).trimStart('/')
            else -> null
        }
        return path?.takeIf { it.isNotEmpty() }
    }
}
