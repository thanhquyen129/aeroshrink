package com.tbapp.aeroshrink.engine.queue

import android.content.IntentSender
import android.graphics.Bitmap
import android.net.Uri
import android.os.Build
import androidx.exifinterface.media.ExifInterface
import com.tbapp.aeroshrink.bridge.BatchMediaType
import com.tbapp.aeroshrink.bridge.IntentSenderConfirmationResult
import com.tbapp.aeroshrink.bridge.SafetyNetItemMapping
import com.tbapp.aeroshrink.bridge.SafetyNetTrashStatus
import com.tbapp.aeroshrink.bridge.TrashConfirmationHost
import com.tbapp.aeroshrink.bridge.TrashConfirmationHostRegistry
import com.tbapp.aeroshrink.bridge.TrashOutcomeStatus
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.OutputStream
import java.util.concurrent.atomic.AtomicInteger

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class AndroidGalleryCommitterTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    @Test
    fun commitApi29Plus_derivesMimeAndExtensionFromCompressedOutputAndPreservesTimestampsMsVsSec() {
        val port = FakeGalleryPort(sdkInt = Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
        port.originalMetadata = OriginalMediaMetadata(
            displayName = "Vacation_Photo.png",
            relativePath = "DCIM/Vacation/",
            dateTakenMs = 0L, // missing DATE_TAKEN -> must fall back to DATE_MODIFIED * 1000L
            dateModifiedSec = 1_700_000_123L,
            mimeType = "image/png",
        )
        val committer = AndroidGalleryCommitter(
            mediaStorePort = port,
            trashHostRegistry = TrashConfirmationHostRegistry(),
            clockMillis = { 1_800_000_000_000L },
        )

        val compressedFile = File(tempFolder.root, "out_123.webp").apply {
            writeBytes(ByteArray(2048) { 0x11 })
        }

        val outcome = committer.commitCompressedMedia(
            GalleryCommitRequest(
                sourceUri = "content://media/external/images/media/42",
                fallbackDisplayName = "Vacation_Photo.png",
                fallbackAlbumName = "Vacation",
                fallbackCreationTimeMs = null,
                mediaType = BatchMediaType.IMAGE,
                compressedTempFile = compressedFile,
                outputMimeType = "image/webp",
            ),
        )

        assertTrue(outcome.success)
        assertEquals("image/webp", outcome.resolvedMimeType)
        assertEquals("Vacation_Photo_shrunk.webp", outcome.displayName)
        assertEquals("image/webp", port.lastInsertedMime)
        assertEquals("Vacation_Photo_shrunk.webp", port.lastInsertedDisplayName)
        assertEquals("DCIM/Vacation/", port.lastInsertedRelativePath)
        // Strict ms (DATE_TAKEN) vs seconds (DATE_MODIFIED)
        assertEquals(1_700_000_123_000L, port.lastInsertedDateTakenMs)
        assertEquals(1_700_000_123L, port.lastInsertedDateModifiedSec)
        assertTrue(port.publishedUris.contains(Uri.parse(outcome.committedUri)))
        assertTrue(port.deletedPendingUris.isEmpty())
    }

    @Test
    fun commitApi29Plus_rollsBackPendingRowOnStreamFailure() {
        val port = FakeGalleryPort(sdkInt = Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
        port.failOnWrite = true
        val committer = AndroidGalleryCommitter(
            mediaStorePort = port,
            trashHostRegistry = TrashConfirmationHostRegistry(),
        )
        val compressedFile = File(tempFolder.root, "out_fail.jpg").apply {
            writeBytes(ByteArray(1024) { 0x22 })
        }

        val outcome = committer.commitCompressedMedia(
            GalleryCommitRequest(
                sourceUri = "content://media/external/images/media/77",
                fallbackDisplayName = "IMG_77.jpg",
                fallbackAlbumName = "Camera",
                fallbackCreationTimeMs = 1_705_000_000_000L,
                mediaType = BatchMediaType.IMAGE,
                compressedTempFile = compressedFile,
                outputMimeType = "image/jpeg",
            ),
        )

        assertFalse(outcome.success)
        assertEquals(1, port.deletedPendingUris.size)
        assertTrue(port.publishedUris.isEmpty())
    }

    @Test
    fun trashOriginals_api26To29_neverSilentlyDeletesAndReturnsRequiresManualConfirmation() = runBlocking {
        val port = FakeGalleryPort(sdkInt = Build.VERSION_CODES.Q) // API 29 (< 30)
        val mapping = sampleMapping(
            id = "m1",
            originalUri = "content://media/external/images/media/10",
            compressedUri = "content://media/external/images/media/1010",
        )
        port.existingGalleryUris.add(mapping.compressedUri)

        val committer = AndroidGalleryCommitter(
            mediaStorePort = port,
            trashHostRegistry = TrashConfirmationHostRegistry(),
        )
        val exec = committer.trashOriginals("job_api29", listOf(mapping))

        assertEquals(TrashOutcomeStatus.REQUIRES_MANUAL_CONFIRMATION, exec.result.status)
        assertEquals(0L, exec.result.trashedCount)
        assertEquals(1L, exec.result.requestedCount)
        assertEquals(0, port.trashRequestChunks.size)
        assertEquals(SafetyNetTrashStatus.MANUAL_REQUIRED, exec.safetyNetTrashStatus)
    }

    @Test
    fun trashOriginals_api30Plus_verifiesCompressedSeparatesNonMediaStoreChunks100AndSets30DayExpiry() = runBlocking {
        val port = FakeGalleryPort(sdkInt = Build.VERSION_CODES.R)
        val registry = TrashConfirmationHostRegistry()
        val fakeIntentSender = createDummyIntentSender()
        port.dummyIntentSender = fakeIntentSender

        val hostInvocations = AtomicInteger(0)
        registry.attach(
            object : TrashConfirmationHost {
                override fun launchTrashConfirmation(
                    intentSender: IntentSender,
                    onResult: (IntentSenderConfirmationResult) -> Unit,
                ) {
                    hostInvocations.incrementAndGet()
                    onResult(IntentSenderConfirmationResult.ALLOWED)
                }
            },
        )

        // 250 valid MediaStore mappings + 2 non-gallery SAF/file mappings + 1 mapping with missing compressed file
        val validMappings = (1..250).map { i ->
            val comp = "content://media/external/images/media/${2000 + i}"
            port.existingGalleryUris.add(comp)
            sampleMapping(
                id = "m_$i",
                originalUri = "content://media/external/images/media/$i",
                compressedUri = comp,
            )
        }
        val nonGalleryMappings = listOf(
            sampleMapping("ng_1", "content://com.android.externalstorage.documents/document/primary:foo.jpg", "content://media/external/images/media/9001").also {
                port.existingGalleryUris.add(it.compressedUri)
            },
            sampleMapping("ng_2", "/data/user/0/app/files/private.jpg", "content://media/external/images/media/9002").also {
                port.existingGalleryUris.add(it.compressedUri)
            },
        )
        val missingCompressedMapping = sampleMapping(
            id = "missing_comp",
            originalUri = "content://media/external/images/media/9999",
            compressedUri = "content://media/external/images/media/99999", // NOT added to existingGalleryUris!
        )

        val nowMs = 1_750_000_000_000L
        val committer = AndroidGalleryCommitter(
            mediaStorePort = port,
            trashHostRegistry = registry,
            clockMillis = { nowMs },
            trashChunkSize = 100,
        )

        val exec = committer.trashOriginals(
            "job_chunked",
            validMappings + nonGalleryMappings + missingCompressedMapping,
        )

        assertEquals(TrashOutcomeStatus.TRASHED, exec.result.status)
        assertEquals(250L, exec.result.requestedCount)
        assertEquals(250L, exec.result.trashedCount)
        assertEquals(2L, exec.result.skippedNonGalleryCount)
        assertEquals(listOf(100, 100, 50), port.trashRequestChunks.map { it.size })
        assertEquals(3, hostInvocations.get())
        assertEquals(nowMs + BatchQueueDatabase.SAFETY_NET_RETENTION_MS, exec.result.trashExpiresAtEpochMs)
        assertFalse(exec.trashedMappingIds.contains("missing_comp"))
        assertFalse(exec.trashedMappingIds.contains("ng_1"))
    }

    @Test
    fun trashOriginals_detachedActivityFailsFastWithoutHanging() = runBlocking {
        val port = FakeGalleryPort(sdkInt = Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
        val mapping = sampleMapping("m_det", "content://media/external/images/media/1", "content://media/external/images/media/101")
        port.existingGalleryUris.add(mapping.compressedUri)

        // Empty TrashConfirmationHostRegistry (detached MainActivity)
        val committer = AndroidGalleryCommitter(
            mediaStorePort = port,
            trashHostRegistry = TrashConfirmationHostRegistry(),
        )
        val exec = committer.trashOriginals("job_detached", listOf(mapping))

        assertEquals(TrashOutcomeStatus.REQUIRES_MANUAL_CONFIRMATION, exec.result.status)
        assertEquals(0L, exec.result.trashedCount)
        assertEquals(0, port.trashRequestChunks.size)
    }

    private fun sampleMapping(id: String, originalUri: String, compressedUri: String): SafetyNetItemMapping {
        return SafetyNetItemMapping(
            mappingId = id,
            jobId = "job_test",
            itemId = "item_$id",
            originalUri = originalUri,
            compressedUri = compressedUri,
            displayName = "IMG_$id.jpg",
            originalSizeBytes = 100_000L,
            compressedSizeBytes = 40_000L,
            committedAtEpochMs = 1_000L,
        )
    }

    private fun createDummyIntentSender(): IntentSender {
        val context = org.robolectric.RuntimeEnvironment.getApplication()
        return android.app.PendingIntent.getBroadcast(
            context,
            0,
            android.content.Intent("com.tbapp.aeroshrink.TEST_TRASH"),
            android.app.PendingIntent.FLAG_IMMUTABLE,
        ).intentSender
    }

    private class FakeGalleryPort(
        override val sdkInt: Int,
    ) : GalleryMediaStorePort {
        var originalMetadata: OriginalMediaMetadata? = null
        var failOnWrite: Boolean = false
        var dummyIntentSender: IntentSender? = null

        var lastInsertedDisplayName: String? = null
        var lastInsertedMime: String? = null
        var lastInsertedRelativePath: String? = null
        var lastInsertedDateTakenMs: Long = 0L
        var lastInsertedDateModifiedSec: Long = 0L

        val publishedUris = mutableListOf<Uri>()
        val deletedPendingUris = mutableListOf<Uri>()
        val existingGalleryUris = mutableSetOf<String>()
        val trashRequestChunks = mutableListOf<List<Uri>>()
        private var nextRowId = 5000L

        override fun queryOriginalMetadata(sourceUri: String, mediaType: BatchMediaType): OriginalMediaMetadata? {
            return originalMetadata
        }

        override fun insertPendingRow(
            mediaType: BatchMediaType,
            displayName: String,
            mimeType: String,
            relativePath: String,
            dateTakenMs: Long,
            dateModifiedSec: Long,
        ): Uri {
            lastInsertedDisplayName = displayName
            lastInsertedMime = mimeType
            lastInsertedRelativePath = relativePath
            lastInsertedDateTakenMs = dateTakenMs
            lastInsertedDateModifiedSec = dateModifiedSec
            val id = nextRowId++
            return Uri.parse("content://media/external/images/media/$id")
        }

        override fun openOutputStream(uri: Uri): OutputStream {
            return if (failOnWrite) {
                object : OutputStream() {
                    override fun write(b: Int) {
                        throw IOException("Simulated disk write failure.")
                    }
                }
            } else {
                ByteArrayOutputStream()
            }
        }

        override fun verifyReadableSize(uri: Uri, expectedMinBytes: Long): Boolean = !failOnWrite

        override fun publishPendingRow(uri: Uri, dateTakenMs: Long, dateModifiedSec: Long): Boolean {
            publishedUris.add(uri)
            existingGalleryUris.add(uri.toString())
            return true
        }

        override fun deletePendingRow(uri: Uri): Boolean {
            deletedPendingUris.add(uri)
            return true
        }

        override fun commitLegacyFile(
            compressedTempFile: File,
            targetDirectory: File,
            displayName: String,
            mimeType: String,
            mediaType: BatchMediaType,
            dateTakenMs: Long,
            dateModifiedSec: Long,
        ): Uri {
            val id = nextRowId++
            val uri = Uri.parse("content://media/external/images/media/$id")
            existingGalleryUris.add(uri.toString())
            return uri
        }

        override fun existsInGallery(uriString: String): Boolean {
            return uriString in existingGalleryUris
        }

        override fun visibleByteCount(uriString: String): Long {
            return if (uriString in existingGalleryUris) 1L else 0L
        }

        override fun normalizeToMediaStoreUri(uriString: String, mediaTypeHint: BatchMediaType?): Uri? {
            val parsed = Uri.parse(uriString)
            return if (AndroidGalleryCommitter.isMediaStoreUri(parsed)) parsed else null
        }

        override fun createTrashIntentSender(mediaUris: List<Uri>): IntentSender {
            trashRequestChunks.add(mediaUris)
            return dummyIntentSender ?: error("dummyIntentSender not configured")
        }
    }

    @Test
    fun ensureJpegDateTimeOriginal_injectsWhenMissingInLibraryMode() {
        val jpeg = File(tempFolder.root, "missing_exif.jpg")
        writeSolidJpeg(jpeg)
        val before = ExifInterface(jpeg.absolutePath)
            .getAttribute(ExifInterface.TAG_DATETIME_ORIGINAL)
        assertTrue(before.isNullOrBlank())

        val committer = AndroidGalleryCommitter(
            mediaStorePort = FakeGalleryPort(sdkInt = Build.VERSION_CODES.UPSIDE_DOWN_CAKE),
            trashHostRegistry = TrashConfirmationHostRegistry(),
        )
        val epoch = 1_700_000_123_000L
        committer.ensureJpegDateTimeOriginalOnTempFile(
            tempFile = jpeg,
            mediaType = BatchMediaType.IMAGE,
            stripPrivacyMetadata = false,
            outputMimeType = "image/jpeg",
            effectiveDateTakenMs = epoch,
        )
        val after = ExifInterface(jpeg.absolutePath)
        assertNotNull(after.getAttribute(ExifInterface.TAG_DATETIME_ORIGINAL))
        assertNotNull(after.getAttribute(ExifInterface.TAG_DATETIME_DIGITIZED))
        assertNotNull(after.getAttribute(ExifInterface.TAG_DATETIME))
    }

    @Test
    fun ensureJpegDateTimeOriginal_doesNotOverwriteExisting() {
        val jpeg = File(tempFolder.root, "has_exif.jpg")
        writeSolidJpeg(jpeg)
        val existing = "2020:01:02 03:04:05"
        ExifInterface(jpeg.absolutePath).apply {
            setAttribute(ExifInterface.TAG_DATETIME_ORIGINAL, existing)
            saveAttributes()
        }

        val committer = AndroidGalleryCommitter(
            mediaStorePort = FakeGalleryPort(sdkInt = Build.VERSION_CODES.UPSIDE_DOWN_CAKE),
            trashHostRegistry = TrashConfirmationHostRegistry(),
        )
        committer.ensureJpegDateTimeOriginalOnTempFile(
            tempFile = jpeg,
            mediaType = BatchMediaType.IMAGE,
            stripPrivacyMetadata = false,
            outputMimeType = "image/jpeg",
            effectiveDateTakenMs = 1_800_000_000_000L,
        )
        assertEquals(
            existing,
            ExifInterface(jpeg.absolutePath).getAttribute(ExifInterface.TAG_DATETIME_ORIGINAL),
        )
    }

    @Test
    fun ensureJpegDateTimeOriginal_skipsWhenPrivacyStripEnabled() {
        val jpeg = File(tempFolder.root, "privacy.jpg")
        writeSolidJpeg(jpeg)
        val committer = AndroidGalleryCommitter(
            mediaStorePort = FakeGalleryPort(sdkInt = Build.VERSION_CODES.UPSIDE_DOWN_CAKE),
            trashHostRegistry = TrashConfirmationHostRegistry(),
        )
        committer.ensureJpegDateTimeOriginalOnTempFile(
            tempFile = jpeg,
            mediaType = BatchMediaType.IMAGE,
            stripPrivacyMetadata = true,
            outputMimeType = "image/jpeg",
            effectiveDateTakenMs = 1_700_000_000_000L,
        )
        assertNull(
            ExifInterface(jpeg.absolutePath).getAttribute(ExifInterface.TAG_DATETIME_ORIGINAL),
        )
    }

    private fun writeSolidJpeg(target: File) {
        val bitmap = Bitmap.createBitmap(16, 16, Bitmap.Config.ARGB_8888)
        FileOutputStream(target).use { out ->
            assertTrue(bitmap.compress(Bitmap.CompressFormat.JPEG, 90, out))
        }
        bitmap.recycle()
    }
}
