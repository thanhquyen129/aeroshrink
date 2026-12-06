package com.tbapp.aeroshrink.engine.queue

import com.tbapp.aeroshrink.bridge.BatchErrorCode
import com.tbapp.aeroshrink.bridge.BatchItemInput
import com.tbapp.aeroshrink.bridge.BatchItemStatus
import com.tbapp.aeroshrink.bridge.BatchJobStatus
import com.tbapp.aeroshrink.bridge.BatchJobTrigger
import com.tbapp.aeroshrink.bridge.BatchMediaType
import com.tbapp.aeroshrink.bridge.BatchOutputFormat
import com.tbapp.aeroshrink.bridge.BatchPreset
import com.tbapp.aeroshrink.bridge.OvernightScheduleConfig
import com.tbapp.aeroshrink.bridge.EnqueueBatchRequest
import com.tbapp.aeroshrink.bridge.SafetyNetTrashStatus
import com.tbapp.aeroshrink.engine.common.StorageGuard
import android.database.sqlite.SQLiteConstraintException
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import java.io.File
import java.util.UUID
import java.util.concurrent.ExecutionException

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class BatchQueueDatabaseAndRecoveryTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    private lateinit var dbName: String
    private lateinit var database: BatchQueueDatabase

    @Before
    fun setUp() {
        dbName = File(tempFolder.root, "batch.db").absolutePath
        database = BatchQueueDatabase(
            context = RuntimeEnvironment.getApplication(),
            databaseName = dbName,
        )
    }

    @After
    fun tearDown() {
        database.close()
    }

    @Test
    fun crashRecovery_restoresRunningItemsReclaimsTempFilesAndQuarantinesPoisonPillAt3() {
        val storageGuard = StorageGuard(tempFolder.root)
        val items = (1..50).map { idx ->
            BatchItemInput(
                itemId = "item_$idx",
                sourceUri = "content://media/external/images/media/$idx",
                displayName = "IMG_$idx.jpg",
                mediaType = if (idx % 10 == 0) BatchMediaType.VIDEO else BatchMediaType.IMAGE,
                originalSizeBytes = 2_000_000L,
                albumName = "Camera",
                creationTimeEpochMs = 1_700_000_000_000L + idx,
                targetSizeBytes = null,
                maxDimensionPx = null,
                muteAudio = false,
            )
        }
        database.insertBatchJob(
            EnqueueBatchRequest(
                jobId = "job_crash_50",
                trigger = BatchJobTrigger.MANUAL,
                preset = BatchPreset.SMART_BALANCE,
                outputFormat = BatchOutputFormat.AUTO_OPTIMAL,
                stripPrivacyMetadata = false,
                autoCommitToGallery = true,
                items = items,
            ),
            nowMs = 1_000L,
        )
        database.updateJobStatus("job_crash_50", BatchJobStatus.RUNNING, nowMs = 1_100L)

        // Commit item_1 so we verify already-committed items are untouched & not duplicated.
        assertTrue(database.claimItemForRunning("item_1", nowMs = 1_200L))
        assertTrue(
            database.commitItemAtomically(
                jobId = "job_crash_50",
                itemId = "item_1",
                originalUri = "content://media/external/images/media/1",
                committedUri = "content://media/external/images/media/1001",
                displayName = "IMG_1_shrunk.jpg",
                originalSizeBytes = 2_000_000L,
                compressedSizeBytes = 900_000L,
                nowMs = 1_300L,
            ),
        )
        // Duplicate commit attempt MUST be rejected idempotently.
        assertFalse(
            database.commitItemAtomically(
                jobId = "job_crash_50",
                itemId = "item_1",
                originalUri = "content://media/external/images/media/1",
                committedUri = "content://media/external/images/media/1002",
                displayName = "IMG_1_shrunk.jpg",
                originalSizeBytes = 2_000_000L,
                compressedSizeBytes = 900_000L,
                nowMs = 1_350L,
            ),
        )

        // Force 3 items into RUNNING with real scratch files on disk (simulating abrupt OS kill).
        val stuckIds = listOf("item_2", "item_3", "item_4")
        val tempFiles = stuckIds.map { id ->
            assertTrue(database.claimItemForRunning(id, nowMs = 1_400L))
            val tmp = storageGuard.createTempOutputFile(id, "jpg").apply {
                writeBytes(ByteArray(4096) { 0x42 })
            }
            database.updateItemTempOutputPath(id, tmp.absolutePath, nowMs = 1_450L)
            tmp
        }
        assertTrue(tempFiles.all { it.exists() })

        // Simulate OS kill by closing DB and reopening fresh instance.
        database.close()
        database = BatchQueueDatabase(
            context = RuntimeEnvironment.getApplication(),
            databaseName = dbName,
        )

        val report = database.recoverInterruptedJobsOnStartup(nowMs = 2_000L)
        assertEquals(stuckIds.toSet(), report.interruptedItemIds.toSet())
        assertEquals(listOf("job_crash_50"), report.resumableJobIds)
        assertTrue(report.quarantinedPoisonPillItemIds.isEmpty())

        // Clean temp folders as coordinator does on startup recovery.
        report.interruptedItemIds.forEach { storageGuard.cleanupTaskFiles(it) }
        assertTrue(tempFiles.none { it.exists() })
        assertEquals(0, storageGuard.workDirectory.listFiles()?.size ?: 0)

        // All 3 items returned to QUEUED with attempt_count == 1 and temp_output_path == null.
        for (id in stuckIds) {
            val rec = database.getItemRecord(id)!!
            assertEquals(BatchItemStatus.QUEUED, rec.status)
            assertEquals(1, rec.attemptCount)
            assertNull(rec.tempOutputPath)
        }
        // Total items preserved (0 lost), 1 committed, 49 queued, 1 unique mapping.
        val snap = database.getJobSnapshot("job_crash_50")!!
        assertEquals(50L, snap.totalCount)
        assertEquals(1L, snap.committedCount)
        assertEquals(49L, snap.queuedCount)
        assertEquals(1, database.listSafetyNetMappings("job_crash_50").size)

        // Simulate 2 more crashes on item_2 -> attempt 2 (QUEUED), attempt 3 (quarantined FAILED/CORRUPTED_INPUT).
        assertTrue(database.claimItemForRunning("item_2", nowMs = 3_000L))
        val report2 = database.recoverInterruptedJobsOnStartup(nowMs = 3_500L)
        assertTrue(report2.quarantinedPoisonPillItemIds.isEmpty())
        assertEquals(2, database.getItemRecord("item_2")!!.attemptCount)
        assertEquals(BatchItemStatus.QUEUED, database.getItemRecord("item_2")!!.status)

        assertTrue(database.claimItemForRunning("item_2", nowMs = 4_000L))
        val report3 = database.recoverInterruptedJobsOnStartup(nowMs = 4_500L)
        assertEquals(listOf("item_2"), report3.quarantinedPoisonPillItemIds)
        val poisoned = database.getItemRecord("item_2")!!
        assertEquals(3, poisoned.attemptCount)
        assertEquals(BatchItemStatus.FAILED, poisoned.status)
        assertEquals(BatchErrorCode.CORRUPTED_INPUT, poisoned.errorCode)
    }

    @Test
    fun controlledPause_requeuesRunningItemsWithoutIncrementingAttemptCount() {
        database.insertBatchJob(
            EnqueueBatchRequest(
                jobId = "job_ctrl_pause",
                trigger = BatchJobTrigger.MANUAL,
                preset = BatchPreset.SMART_BALANCE,
                outputFormat = BatchOutputFormat.AUTO_OPTIMAL,
                stripPrivacyMetadata = false,
                autoCommitToGallery = true,
                items = listOf(
                    BatchItemInput(
                        itemId = "ctrl_1",
                        sourceUri = "content://media/external/video/media/99",
                        displayName = "VID_99.mp4",
                        mediaType = BatchMediaType.VIDEO,
                        originalSizeBytes = 10_000_000L,
                        muteAudio = false,
                    ),
                ),
            ),
        )

        // Repeat controlled pause 5 times (user pause, thermal pause, system timeout, etc.)
        repeat(5) { round ->
            assertTrue(database.claimItemForRunning("ctrl_1"))
            val pausedStatus = if (round % 2 == 0) BatchJobStatus.PAUSED else BatchJobStatus.THERMAL_PAUSED
            val requeued = database.pauseJobControlled("job_ctrl_pause", pausedStatus)
            assertEquals(listOf("ctrl_1"), requeued)

            val rec = database.getItemRecord("ctrl_1")!!
            assertEquals(BatchItemStatus.QUEUED, rec.status)
            assertEquals(0, rec.attemptCount)
        }
    }

    @Test
    fun loadExcludedOvernightUris_includesOriginalCompressedAndNonFailedBatchItems() {
        database.insertBatchJob(
            EnqueueBatchRequest(
                jobId = "job_excl",
                trigger = BatchJobTrigger.MANUAL,
                preset = BatchPreset.SMART_BALANCE,
                outputFormat = BatchOutputFormat.AUTO_OPTIMAL,
                stripPrivacyMetadata = false,
                autoCommitToGallery = true,
                items = listOf(
                    BatchItemInput("e_queued", "content://media/external/images/media/10", "a.jpg", BatchMediaType.IMAGE, 1000L, muteAudio = false),
                    BatchItemInput("e_running", "content://media/external/images/media/11", "b.jpg", BatchMediaType.IMAGE, 1000L, muteAudio = false),
                    BatchItemInput("e_committed", "content://media/external/images/media/12", "c.jpg", BatchMediaType.IMAGE, 1000L, muteAudio = false),
                    BatchItemInput("e_skipped", "content://media/external/images/media/13", "d.jpg", BatchMediaType.IMAGE, 1000L, muteAudio = false),
                    BatchItemInput("e_failed", "content://media/external/images/media/14", "e.jpg", BatchMediaType.IMAGE, 1000L, muteAudio = false),
                    BatchItemInput("e_cancelled", "content://media/external/images/media/15", "f.jpg", BatchMediaType.IMAGE, 1000L, muteAudio = false),
                ),
            ),
        )

        database.claimItemForRunning("e_running")
        database.claimItemForRunning("e_committed")
        database.commitItemAtomically(
            jobId = "job_excl",
            itemId = "e_committed",
            originalUri = "content://media/external/images/media/12",
            committedUri = "content://media/external/images/media/9912",
            displayName = "c_shrunk.jpg",
            originalSizeBytes = 1000L,
            compressedSizeBytes = 400L,
        )
        database.markItemSkippedNoGain("job_excl", "e_skipped")
        database.markItemFailed("job_excl", "e_failed", BatchErrorCode.CORRUPTED_INPUT, "bad", incrementAttempt = false)
        database.markItemCancelled("job_excl", "e_cancelled")

        val excluded = database.loadExcludedOvernightUris()
        // Included: QUEUED, RUNNING, COMMITTED (both original & compressed), SKIPPED_NO_GAIN
        assertTrue(excluded.contains("content://media/external/images/media/10"))
        assertTrue(excluded.contains("content://media/external/images/media/11"))
        assertTrue(excluded.contains("content://media/external/images/media/12"))
        assertTrue(excluded.contains("content://media/external/images/media/9912"))
        assertTrue(excluded.contains("content://media/external/images/media/13"))
        // Not excluded: FAILED and CANCELLED
        assertFalse(excluded.contains("content://media/external/images/media/14"))
        assertFalse(excluded.contains("content://media/external/images/media/15"))
    }

    @Test
    fun loadExcludedOvernightUris_normalizesExternalPrimaryAndExternalBidirectionally() {
        database.insertBatchJob(
            EnqueueBatchRequest(
                jobId = "job_uri_norm",
                trigger = BatchJobTrigger.MANUAL,
                preset = BatchPreset.SMART_BALANCE,
                outputFormat = BatchOutputFormat.AUTO_OPTIMAL,
                stripPrivacyMetadata = false,
                autoCommitToGallery = true,
                items = listOf(
                    BatchItemInput(
                        itemId = "norm_img",
                        sourceUri = "content://media/external/images/media/41",
                        displayName = "IMG_41.jpg",
                        mediaType = BatchMediaType.IMAGE,
                        originalSizeBytes = 2_000_000L,
                        muteAudio = false,
                    ),
                    BatchItemInput(
                        itemId = "norm_vid",
                        sourceUri = "content://media/external_primary/video/media/87",
                        displayName = "VID_87.mp4",
                        mediaType = BatchMediaType.VIDEO,
                        originalSizeBytes = 10_000_000L,
                        muteAudio = false,
                    ),
                ),
            ),
        )

        // Store external_primary compressed_uri for image #42, and external compressed_uri for video #88.
        database.commitItemAtomically(
            jobId = "job_uri_norm",
            itemId = "norm_img",
            originalUri = "content://media/external/images/media/41",
            committedUri = "content://media/external_primary/images/media/42",
            displayName = "IMG_41_shrunk.jpg",
            originalSizeBytes = 2_000_000L,
            compressedSizeBytes = 800_000L,
        )
        database.commitItemAtomically(
            jobId = "job_uri_norm",
            itemId = "norm_vid",
            originalUri = "content://media/external_primary/video/media/87",
            committedUri = "content://media/external/video/media/88",
            displayName = "VID_87_shrunk.mp4",
            originalSizeBytes = 10_000_000L,
            compressedSizeBytes = 4_000_000L,
        )

        val excluded = database.loadExcludedOvernightUris()

        // external_primary stored -> excludes external AND external_primary AND canonical key
        assertTrue(excluded.contains("content://media/external_primary/images/media/42"))
        assertTrue(excluded.contains("content://media/external/images/media/42"))
        assertTrue(excluded.contains("media:images:42"))
        assertTrue(
            MediaStoreUriNormalizer.matchesNormalizedSet(
                "content://media/external/images/media/42",
                excluded,
            ),
        )

        // Vice versa: external stored -> excludes external_primary AND external AND canonical key
        assertTrue(excluded.contains("content://media/external/video/media/88"))
        assertTrue(excluded.contains("content://media/external_primary/video/media/88"))
        assertTrue(excluded.contains("media:video:88"))
        assertTrue(
            MediaStoreUriNormalizer.matchesNormalizedSet(
                "content://media/external_primary/video/media/88",
                excluded,
            ),
        )

        // Original URIs also match bidirectionally
        assertTrue(excluded.contains("content://media/external_primary/images/media/41"))
        assertTrue(excluded.contains("content://media/external/video/media/87"))

        // Unrelated IDs or different media types with same numeric ID must NOT be excluded
        assertFalse(
            MediaStoreUriNormalizer.matchesNormalizedSet(
                "content://media/external/images/media/43",
                excluded,
            ),
        )
        assertFalse(
            MediaStoreUriNormalizer.matchesNormalizedSet(
                "content://media/external/video/media/42",
                excluded,
            ),
        )
    }

    @Test
    fun overnightConfig_andSafetyNetTrashRecording_roundTripCorrectly() {
        val defaultCfg = database.getOvernightConfig()
        assertFalse(defaultCfg.enabled)
        assertEquals(20L, defaultCfg.minBatteryPercent)

        val custom = OvernightScheduleConfig(
            enabled = true,
            windowStartHour = 22L,
            windowStartMinute = 30L,
            windowEndHour = 5L,
            windowEndMinute = 45L,
            minMediaAgeMonths = 6L,
            preset = BatchPreset.ULTRA_SAVE,
            outputFormat = BatchOutputFormat.HEVC,
            maxFilesPerNight = 150L,
            minBatteryPercent = 30L,
        )
        database.saveOvernightConfig(custom)
        assertEquals(custom, database.getOvernightConfig())

        // Verify Safety Net history & 30-day trash expiry persistence.
        database.insertBatchJob(
            EnqueueBatchRequest(
                jobId = "job_snet",
                trigger = BatchJobTrigger.OVERNIGHT,
                preset = BatchPreset.SMART_BALANCE,
                outputFormat = BatchOutputFormat.AUTO_OPTIMAL,
                stripPrivacyMetadata = false,
                autoCommitToGallery = true,
                items = listOf(
                    BatchItemInput("sn_1", "content://media/external/images/media/50", "x.jpg", BatchMediaType.IMAGE, 5_000L, muteAudio = false),
                ),
            ),
            nowMs = 10_000L,
        )
        database.commitItemAtomically(
            jobId = "job_snet",
            itemId = "sn_1",
            originalUri = "content://media/external/images/media/50",
            committedUri = "content://media/external/images/media/5050",
            displayName = "x_shrunk.jpg",
            originalSizeBytes = 5_000L,
            compressedSizeBytes = 2_000L,
            nowMs = 11_000L,
        )
        val mappings = database.listSafetyNetMappings("job_snet")
        assertEquals(1, mappings.size)
        val trashedAt = 20_000L
        val expiresAt = trashedAt + BatchQueueDatabase.SAFETY_NET_RETENTION_MS
        database.recordTrashOutcome(
            jobId = "job_snet",
            trashedMappingIds = listOf(mappings.first().mappingId),
            trashStatus = SafetyNetTrashStatus.TRASHED,
            trashedAtMs = trashedAt,
            trashExpiresAtMs = expiresAt,
            nowMs = trashedAt,
        )
        val history = database.listSafetyNetHistory(10)
        assertEquals(1, history.size)
        assertEquals(SafetyNetTrashStatus.TRASHED, history.first().trashStatus)
        assertEquals(expiresAt, history.first().trashExpiresAtEpochMs)
        assertEquals(3_000L, history.first().totalBytesSaved)
        val updatedJob = database.getJobSnapshot("job_snet")!!
        assertEquals(BatchJobStatus.COMPLETED, updatedJob.status)
        assertTrue(updatedJob.trashCompleted)
        assertEquals(0L, updatedJob.pendingTrashCount)
    }

    @Test
    fun sameSourceCanBeQueuedAgainWhenItemIdIsNew() {
        val source = "content://media/external/video/media/1118"
        database.insertBatchJob(enqueue("job_first", "asset_1118_a", source), nowMs = 1L)
        val second = database.insertBatchJob(
            enqueue("job_second", "asset_1118_b", source),
            nowMs = 2L,
        )
        assertEquals(BatchJobStatus.QUEUED, second.status)
        assertEquals(1L, second.totalCount)
        assertEquals(
            "asset_1118_a",
            database.listJobItems("job_first").single().itemId,
        )
        assertEquals(
            "asset_1118_b",
            database.listJobItems("job_second").single().itemId,
        )
    }

    @Test
    fun reusedItemIdIsRejectedByThePrimaryKey() {
        val source = "content://media/external/video/media/1118"
        database.insertBatchJob(enqueue("job_first", "asset_1118", source), nowMs = 1L)
        val thrown = assertThrows(ExecutionException::class.java) {
            database.insertBatchJob(enqueue("job_second", "asset_1118", source), nowMs = 2L)
        }
        var cause: Throwable? = thrown
        var found = false
        while (cause != null) {
            if (cause is SQLiteConstraintException &&
                cause.message?.contains("batch_items.item_id") == true
            ) {
                found = true
                break
            }
            cause = cause.cause
        }
        assertTrue(found)
        assertNotNull(database.getJobSnapshot("job_first"))
        assertNull(database.getJobSnapshot("job_second"))
    }

    @Test
    fun itemFailureIsVisibleOnTheJobSnapshot() {
        val source = "content://media/external/video/media/1118"
        val message =
            "Caller must hold ACCESS_MEDIA_LOCATION permission to access original"
        database.insertBatchJob(enqueue("job_fail", "item_fail", source), nowMs = 1L)
        database.markItemFailed(
            jobId = "job_fail",
            itemId = "item_fail",
            errorCode = BatchErrorCode.UNKNOWN,
            errorMessage = message,
            incrementAttempt = false,
        )
        assertEquals(message, database.getJobSnapshot("job_fail")!!.lastErrorMessage)
    }

    @Test
    fun missingMediaLocationIsDeniedOriginalAccess() {
        assertTrue(
            isOriginalMediaAccessDenied(
                UnsupportedOperationException(
                    "Caller must hold ACCESS_MEDIA_LOCATION permission to access original",
                ),
            ),
        )
        assertTrue(isOriginalMediaAccessDenied(SecurityException("Permission denied")))
        assertFalse(isOriginalMediaAccessDenied(IllegalStateException("encoder failed")))
    }

    private fun enqueue(jobId: String, itemId: String, sourceUri: String) = EnqueueBatchRequest(
        jobId = jobId,
        trigger = BatchJobTrigger.MANUAL,
        preset = BatchPreset.SMART_BALANCE,
        outputFormat = BatchOutputFormat.AUTO_OPTIMAL,
        stripPrivacyMetadata = false,
        autoCommitToGallery = true,
        items = listOf(
            BatchItemInput(
                itemId = itemId,
                sourceUri = sourceUri,
                displayName = "clip.mp4",
                mediaType = BatchMediaType.VIDEO,
                originalSizeBytes = 111_800_000L,
                albumName = "Camera",
                creationTimeEpochMs = 1_700_000_000_000L,
                targetSizeBytes = null,
                maxDimensionPx = null,
                muteAudio = false,
            ),
        ),
    )
}
