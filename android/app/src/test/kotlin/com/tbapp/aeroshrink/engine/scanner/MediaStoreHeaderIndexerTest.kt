package com.tbapp.aeroshrink.engine.scanner

import android.database.MatrixCursor
import android.os.Build
import android.provider.MediaStore
import com.tbapp.aeroshrink.engine.queue.MediaStoreUriNormalizer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class MediaStoreHeaderIndexerTest {

    @Test
    fun imageProjection_excludesDuration_andIncludesApi29PlusAndApi30PlusColumns() {
        val indexer = MediaStoreHeaderIndexer(
            context = RuntimeEnvironment.getApplication(),
            sdkInt = Build.VERSION_CODES.UPSIDE_DOWN_CAKE,
        )
        val imageProjection = indexer.buildProjection(isVideo = false).toList()
        val videoProjection = indexer.buildProjection(isVideo = true).toList()

        assertFalse(imageProjection.contains(MediaStore.Video.Media.DURATION))
        assertTrue(videoProjection.contains(MediaStore.Video.Media.DURATION))
        assertTrue(imageProjection.contains(MediaStore.MediaColumns.RELATIVE_PATH))
        assertTrue(imageProjection.contains(MediaStore.MediaColumns.IS_PENDING))
        assertTrue(imageProjection.contains(MediaStore.MediaColumns.IS_TRASHED))
        assertTrue(imageProjection.contains(MediaStore.MediaColumns.IS_FAVORITE))
        assertTrue(imageProjection.contains(MediaStore.Images.Media.DATE_TAKEN))
        assertTrue(videoProjection.contains(MediaStore.Video.Media.DATE_TAKEN))
    }

    @Test
    fun projection_api28_omitsPendingRelativeTrashedFavorite() {
        val indexer = MediaStoreHeaderIndexer(
            context = RuntimeEnvironment.getApplication(),
            sdkInt = Build.VERSION_CODES.P,
        )
        val projection = indexer.buildProjection(isVideo = false).toList()
        assertFalse(projection.contains(MediaStore.MediaColumns.RELATIVE_PATH))
        assertFalse(projection.contains(MediaStore.MediaColumns.IS_PENDING))
        assertFalse(projection.contains(MediaStore.MediaColumns.IS_TRASHED))
        assertFalse(projection.contains(MediaStore.MediaColumns.IS_FAVORITE))
    }

    @Test
    fun selection_api34_requiresSizePendingAndNotTrashed() {
        val indexer = MediaStoreHeaderIndexer(
            context = RuntimeEnvironment.getApplication(),
            sdkInt = Build.VERSION_CODES.UPSIDE_DOWN_CAKE,
        )
        val selection = indexer.buildSelection()
        assertTrue(selection.contains("${MediaStore.MediaColumns.SIZE} > 0"))
        assertTrue(selection.contains("${MediaStore.MediaColumns.IS_PENDING} = 0"))
        assertTrue(selection.contains("${MediaStore.MediaColumns.IS_TRASHED} = 0"))
    }

    @Test
    fun selection_api28_onlyRequiresSize() {
        val indexer = MediaStoreHeaderIndexer(
            context = RuntimeEnvironment.getApplication(),
            sdkInt = Build.VERSION_CODES.P,
        )
        val selection = indexer.buildSelection()
        assertEquals("${MediaStore.MediaColumns.SIZE} > 0", selection)
    }

    @Test
    fun scanHeaders_excludesSafetyNetCompressedUris_withVolumeAliasNormalization() {
        val compressedExternal =
            "content://media/external/images/media/4242"
        val compressedPrimary =
            "content://media/external_primary/images/media/4242"
        val keepImage =
            "content://media/external_primary/images/media/1001"
        val keepVideo =
            "content://media/external/video/media/2002"

        val imageCollection = MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL)
        val videoCollection = MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL)

        val querier = MediaStoreCollectionQuerier { collection, projection, selection, _ ->
            assertTrue(selection.contains("${MediaStore.MediaColumns.SIZE} > 0"))
            when (collection) {
                imageCollection -> matrixCursor(
                    projection = projection,
                    rows = listOf(
                        row(
                            id = 1001L,
                            name = "keep.jpg",
                            mime = "image/jpeg",
                            size = 5_000_000L,
                            width = 4000,
                            height = 3000,
                            isVideo = false,
                        ),
                        row(
                            id = 4242L,
                            name = "already_shrunk.jpg",
                            mime = "image/jpeg",
                            size = 1_000_000L,
                            width = 2000,
                            height = 1500,
                            isVideo = false,
                        ),
                        row(
                            id = 9L,
                            name = "zero.jpg",
                            mime = "image/jpeg",
                            size = 0L,
                            width = 100,
                            height = 100,
                            isVideo = false,
                        ),
                    ),
                )
                videoCollection -> matrixCursor(
                    projection = projection,
                    rows = listOf(
                        row(
                            id = 2002L,
                            name = "clip.mp4",
                            mime = "video/mp4",
                            size = 120_000_000L,
                            width = 1920,
                            height = 1080,
                            duration = 15_000L,
                            isVideo = true,
                        ),
                    ),
                )
                else -> null
            }
        }

        val indexer = MediaStoreHeaderIndexer(
            context = RuntimeEnvironment.getApplication(),
            sdkInt = Build.VERSION_CODES.UPSIDE_DOWN_CAKE,
            querier = querier,
        )

        // Exclusion set uses external_primary form; indexer must also drop external alias.
        val summary = indexer.scanHeaders(
            excludedUris = setOf(compressedPrimary),
        )
        val chunk = indexer.fetchChunk(0, 50)
        val uris = chunk.map { it.sourceUri }.toSet()

        assertTrue(uris.contains(keepImage) || uris.any { it.endsWith("/1001") })
        assertTrue(uris.any { it.endsWith("/2002") })
        assertFalse(uris.any { it.endsWith("/4242") })
        assertFalse(uris.any { it.endsWith("/9") }) // SIZE > 0 also enforced in-row
        assertEquals(2, summary.totalItems)

        // Canonical key parity for safety_net compressed_uri forms.
        val normalized = MediaStoreUriNormalizer.normalizeExclusionSet(setOf(compressedExternal))
        assertTrue(
            MediaStoreUriNormalizer.matchesNormalizedSet(compressedPrimary, normalized),
        )
    }

    @Test
    fun scanHeaders_queriesImagesAndVideosSeparately_withoutDurationOnImages() {
        var imageProjection: Array<String>? = null
        var videoProjection: Array<String>? = null
        val imageCollection = MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL)
        val videoCollection = MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL)

        val querier = MediaStoreCollectionQuerier { collection, projection, _, _ ->
            when (collection) {
                imageCollection -> {
                    imageProjection = projection
                    matrixCursor(projection, emptyList())
                }
                videoCollection -> {
                    videoProjection = projection
                    matrixCursor(projection, emptyList())
                }
                else -> null
            }
        }

        MediaStoreHeaderIndexer(
            context = RuntimeEnvironment.getApplication(),
            sdkInt = 34,
            querier = querier,
        ).scanHeaders()

        assertTrue(imageProjection != null && videoProjection != null)
        assertFalse(imageProjection!!.contains(MediaStore.Video.Media.DURATION))
        assertTrue(videoProjection!!.contains(MediaStore.Video.Media.DURATION))
    }

    private data class FakeRow(
        val id: Long,
        val name: String,
        val mime: String,
        val size: Long,
        val width: Int,
        val height: Int,
        val duration: Long = 0L,
        val isVideo: Boolean,
    )

    private fun row(
        id: Long,
        name: String,
        mime: String,
        size: Long,
        width: Int,
        height: Int,
        duration: Long = 0L,
        isVideo: Boolean,
    ) = FakeRow(id, name, mime, size, width, height, duration, isVideo)

    private fun matrixCursor(
        projection: Array<String>,
        rows: List<FakeRow>,
    ): MatrixCursor {
        val cursor = MatrixCursor(projection)
        for (row in rows) {
            val values = ArrayList<Any?>(projection.size)
            for (column in projection) {
                values.add(
                    when (column) {
                        MediaStore.MediaColumns._ID -> row.id
                        MediaStore.MediaColumns.DISPLAY_NAME -> row.name
                        MediaStore.MediaColumns.MIME_TYPE -> row.mime
                        MediaStore.MediaColumns.SIZE -> row.size
                        MediaStore.MediaColumns.WIDTH -> row.width
                        MediaStore.MediaColumns.HEIGHT -> row.height
                        MediaStore.MediaColumns.DATE_ADDED -> 1_700_000_000L
                        MediaStore.MediaColumns.DATE_MODIFIED -> 1_700_000_000L
                        MediaStore.MediaColumns.BUCKET_DISPLAY_NAME -> "Camera"
                        MediaStore.Images.Media.DATE_TAKEN,
                        MediaStore.Video.Media.DATE_TAKEN,
                        -> 1_700_000_000_000L
                        MediaStore.Video.Media.DURATION -> row.duration
                        MediaStore.MediaColumns.RELATIVE_PATH ->
                            if (row.isVideo) "DCIM/Camera/" else "DCIM/Camera/"
                        MediaStore.MediaColumns.IS_PENDING -> 0
                        MediaStore.MediaColumns.IS_TRASHED -> 0
                        MediaStore.MediaColumns.IS_FAVORITE -> 0
                        else -> null
                    },
                )
            }
            cursor.addRow(values.toTypedArray())
        }
        return cursor
    }
}
