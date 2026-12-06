package com.tbapp.aeroshrink.engine.queue

import com.tbapp.aeroshrink.bridge.SafetyNetItemMapping
import org.junit.Assert.assertEquals
import org.junit.Test

class GalleryTrashSelectionTest {

    @Test
    fun keepsOnlySelectedOriginalsWhoseCompressedCopyStillHasBytes() {
        val keepA = mapping("a", "content://media/external/images/media/1", "content://media/external/images/media/11")
        val keepB = mapping("b", "content://media/external/images/media/2", "content://media/external/images/media/12")
        val notSelected = mapping("c", "content://media/external/images/media/3", "content://media/external/images/media/13")
        val compressedGone = mapping("d", "content://media/external/images/media/4", "content://media/external/images/media/14")
        val compressedEmpty = mapping("e", "content://media/external/images/media/5", "content://media/external/images/media/15")
        val originalGone = mapping("f", "content://media/external/images/media/6", "content://media/external/images/media/16")
        val sizes = mapOf(
            keepA.originalUri to 2_000L,
            keepA.compressedUri to 800L,
            keepB.originalUri to 3_000L,
            keepB.compressedUri to 900L,
            notSelected.originalUri to 4_000L,
            notSelected.compressedUri to 1_000L,
            compressedGone.originalUri to 5_000L,
            compressedEmpty.originalUri to 5_000L,
            compressedEmpty.compressedUri to 0L,
            originalGone.compressedUri to 700L,
        )

        val selected = GalleryTrashSelection.select(
            mappings = listOf(keepA, keepB, notSelected, compressedGone, compressedEmpty, originalGone),
            requestedOriginalUris = setOf(
                keepA.originalUri,
                keepB.originalUri,
                compressedGone.originalUri,
                compressedEmpty.originalUri,
                originalGone.originalUri,
            ),
            liveSourceUris = emptySet(),
            visibleBytes = { uri -> sizes[uri] ?: 0L },
        )

        assertEquals(listOf("a", "b"), selected.map { it.mappingId })
    }

    @Test
    fun volumeAliasStillCountsAsTheSelectedOriginal() {
        val row = mapping(
            "alias",
            "content://media/external_primary/images/media/7",
            "content://media/external/images/media/17",
        )
        val selected = GalleryTrashSelection.select(
            mappings = listOf(row),
            requestedOriginalUris = setOf("content://media/external/images/media/7"),
            liveSourceUris = emptySet(),
            visibleBytes = { 100L },
        )
        assertEquals(listOf("alias"), selected.map { it.mappingId })
    }
}

private fun mapping(id: String, originalUri: String, compressedUri: String): SafetyNetItemMapping {
    return SafetyNetItemMapping(
        mappingId = id,
        jobId = "job",
        itemId = id,
        originalUri = originalUri,
        compressedUri = compressedUri,
        displayName = "$id.jpg",
        originalSizeBytes = 2_000L,
        compressedSizeBytes = 800L,
        committedAtEpochMs = 1L,
    )
}
