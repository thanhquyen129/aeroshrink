package com.tbapp.aeroshrink.engine.queue

import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import com.tbapp.aeroshrink.bridge.BatchErrorCode
import com.tbapp.aeroshrink.bridge.BatchItemSnapshot
import com.tbapp.aeroshrink.bridge.BatchItemStatus
import com.tbapp.aeroshrink.bridge.BatchJobSnapshot
import com.tbapp.aeroshrink.bridge.BatchJobStatus
import com.tbapp.aeroshrink.bridge.BatchJobTrigger
import com.tbapp.aeroshrink.bridge.BatchMediaType
import com.tbapp.aeroshrink.bridge.BatchOutputFormat
import com.tbapp.aeroshrink.bridge.BatchPreset
import com.tbapp.aeroshrink.bridge.BatchThermalState
import com.tbapp.aeroshrink.bridge.EnqueueBatchRequest
import com.tbapp.aeroshrink.bridge.OvernightScheduleConfig
import com.tbapp.aeroshrink.bridge.SafetyNetItemMapping
import com.tbapp.aeroshrink.bridge.SafetyNetRecord
import com.tbapp.aeroshrink.bridge.SafetyNetTrashStatus
import java.io.Closeable
import java.util.UUID
import java.util.concurrent.Callable
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

data class BatchJobRecord(
    val jobId: String,
    val trigger: BatchJobTrigger,
    val preset: BatchPreset,
    val outputFormat: BatchOutputFormat,
    val stripPrivacyMetadata: Boolean,
    val autoCommitToGallery: Boolean,
    val status: BatchJobStatus,
    val createdAtMs: Long,
    val updatedAtMs: Long,
    val thermalCooldownUntilMs: Long,
    val trashCompleted: Boolean,
    val lastErrorMessage: String?,
)

data class BatchItemRecord(
    val itemId: String,
    val jobId: String,
    val sortOrder: Int,
    val sourceUri: String,
    val displayName: String,
    val mediaType: BatchMediaType,
    val albumName: String?,
    val creationTimeMs: Long?,
    val originalSizeBytes: Long,
    val compressedSizeBytes: Long,
    val targetSizeBytes: Long?,
    val maxDimensionPx: Long?,
    val muteAudio: Boolean,
    val status: BatchItemStatus,
    val errorCode: BatchErrorCode,
    val errorMessage: String?,
    val tempOutputPath: String?,
    val committedUri: String?,
    val attemptCount: Int,
    val updatedAtMs: Long,
)

data class CrashRecoveryReport(
    val interruptedItemIds: List<String>,
    val interruptedTempPaths: List<String>,
    val quarantinedPoisonPillItemIds: List<String>,
    val resumableJobIds: List<String>,
)

/**
 * Zero-bloat persistent batch queue backed purely by Android's built-in [SQLiteOpenHelper].
 *
 * Durability & Concurrency guarantees:
 * - WAL journal mode, `synchronous = NORMAL`, `foreign_keys = ON`, `busy_timeout = 5000`.
 * - Every read/write serialized onto a dedicated single-thread executor.
 * - Every write wrapped in `BEGIN IMMEDIATE` (`beginTransactionNonExclusive` under WAL).
 * - Poison-pill quarantine (`attempt_count >= 3 -> FAILED(CORRUPTED_INPUT)`) triggers ONLY on
 *   crash recovery (`recoverInterruptedJobsOnStartup`) or unexpected runtime failure, NEVER on
 *   controlled pauses (`pauseJob`, `thermalPaused`, `insufficientStorage`, `onTimeout`, WorkManager `isStopped`).
 */
class BatchQueueDatabase(
    context: Context,
    databaseName: String = DATABASE_NAME,
    private val clockMillis: () -> Long = { System.currentTimeMillis() },
) : Closeable {

    private val helper = SchemaOpenHelper(context.applicationContext, databaseName)
    private val dbExecutor: ExecutorService = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "aeroshrink-batch-db").apply { isDaemon = true }
    }

    private fun <T> runSerialized(block: () -> T): T {
        return dbExecutor.submit(Callable { block() }).get()
    }

    private fun <T> inImmediateTransaction(block: (SQLiteDatabase) -> T): T {
        return runSerialized {
            val db = helper.writableDatabase
            if (db.isWriteAheadLoggingEnabled) {
                db.beginTransactionNonExclusive()
            } else {
                db.beginTransaction()
            }
            try {
                val result = block(db)
                db.setTransactionSuccessful()
                result
            } finally {
                db.endTransaction()
            }
        }
    }

    fun insertBatchJob(
        request: EnqueueBatchRequest,
        nowMs: Long = clockMillis(),
    ): BatchJobSnapshot = inImmediateTransaction { db ->
        val initialStatus = if (request.items.isEmpty()) {
            BatchJobStatus.COMPLETED
        } else {
            BatchJobStatus.QUEUED
        }

        val jobValues = ContentValues().apply {
            put("job_id", request.jobId)
            put("trigger", request.trigger.name)
            put("preset", request.preset.name)
            put("output_format", request.outputFormat.name)
            put("strip_privacy_metadata", if (request.stripPrivacyMetadata) 1 else 0)
            put("auto_commit_to_gallery", if (request.autoCommitToGallery) 1 else 0)
            put("status", initialStatus.name)
            put("created_at_ms", nowMs)
            put("updated_at_ms", nowMs)
            put("thermal_cooldown_until_ms", 0L)
            put("trash_completed", 0)
            putNull("last_error_message")
        }
        db.insertOrThrow("batch_jobs", null, jobValues)

        request.items.forEachIndexed { index, item ->
            val itemValues = ContentValues().apply {
                put("item_id", item.itemId)
                put("job_id", request.jobId)
                put("sort_order", index)
                put("source_uri", item.sourceUri)
                put("display_name", item.displayName)
                put("media_type", item.mediaType.name)
                if (item.albumName != null) put("album_name", item.albumName) else putNull("album_name")
                if (item.creationTimeEpochMs != null) put("creation_time_ms", item.creationTimeEpochMs) else putNull("creation_time_ms")
                put("original_size_bytes", item.originalSizeBytes.coerceAtLeast(0L))
                put("compressed_size_bytes", 0L)
                if (item.targetSizeBytes != null) put("target_size_bytes", item.targetSizeBytes) else putNull("target_size_bytes")
                if (item.maxDimensionPx != null) put("max_dimension_px", item.maxDimensionPx) else putNull("max_dimension_px")
                put("mute_audio", if (item.muteAudio) 1 else 0)
                put("status", BatchItemStatus.QUEUED.name)
                put("error_code", BatchErrorCode.NONE.name)
                putNull("error_message")
                putNull("temp_output_path")
                putNull("committed_uri")
                put("attempt_count", 0)
                put("updated_at_ms", nowMs)
            }
            db.insertOrThrow("batch_items", null, itemValues)
        }

        buildJobSnapshotLocked(
            db = db,
            jobId = request.jobId,
            thermalState = BatchThermalState.NOMINAL,
            cooldownRemainingSec = 0L,
        )!!
    }

    fun getJobRecord(jobId: String): BatchJobRecord? = runSerialized {
        queryJobRecordLocked(helper.readableDatabase, jobId)
    }

    fun getJobSnapshot(
        jobId: String,
        thermalState: BatchThermalState = BatchThermalState.NOMINAL,
        cooldownRemainingSec: Long = 0L,
    ): BatchJobSnapshot? = runSerialized {
        buildJobSnapshotLocked(helper.readableDatabase, jobId, thermalState, cooldownRemainingSec)
    }

    fun listActiveAndRecentJobs(
        limit: Int,
        thermalState: BatchThermalState = BatchThermalState.NOMINAL,
        cooldownRemainingSec: Long = 0L,
    ): List<BatchJobSnapshot> = runSerialized {
        val db = helper.readableDatabase
        val safeLimit = limit.coerceIn(1, 500)
        val jobIds = mutableListOf<String>()
        db.rawQuery(
            """
            SELECT job_id FROM batch_jobs
            ORDER BY
              CASE status
                WHEN 'RUNNING' THEN 0
                WHEN 'QUEUED' THEN 1
                WHEN 'THERMAL_PAUSED' THEN 2
                WHEN 'PAUSED' THEN 3
                WHEN 'AWAITING_TRASH' THEN 4
                ELSE 5
              END ASC,
              updated_at_ms DESC
            LIMIT ?
            """.trimIndent(),
            arrayOf(safeLimit.toString()),
        ).use { cursor ->
            while (cursor.moveToNext()) {
                jobIds.add(cursor.getString(0))
            }
        }
        jobIds.mapNotNull { id ->
            buildJobSnapshotLocked(db, id, thermalState, cooldownRemainingSec)
        }
    }

    fun listJobItems(
        jobId: String,
        activeProgressByItemId: Map<String, Double> = emptyMap(),
    ): List<BatchItemSnapshot> = runSerialized {
        val db = helper.readableDatabase
        val items = mutableListOf<BatchItemSnapshot>()
        db.rawQuery(
            """
            SELECT item_id, job_id, source_uri, display_name, media_type, status, error_code,
                   original_size_bytes, compressed_size_bytes, committed_uri, error_message
            FROM batch_items
            WHERE job_id = ?
            ORDER BY sort_order ASC
            """.trimIndent(),
            arrayOf(jobId),
        ).use { cursor ->
            while (cursor.moveToNext()) {
                val itemId = cursor.getString(0)
                val status = parseItemStatus(cursor.getString(5))
                val progress = when (status) {
                    BatchItemStatus.COMMITTED,
                    BatchItemStatus.SKIPPED_NO_GAIN -> 1.0
                    BatchItemStatus.RUNNING -> (activeProgressByItemId[itemId] ?: 0.0).coerceIn(0.0, 1.0)
                    BatchItemStatus.QUEUED,
                    BatchItemStatus.FAILED,
                    BatchItemStatus.CANCELLED -> 0.0
                }
                items.add(
                    BatchItemSnapshot(
                        itemId = itemId,
                        jobId = cursor.getString(1),
                        sourceUri = cursor.getString(2),
                        displayName = cursor.getString(3),
                        mediaType = parseMediaType(cursor.getString(4)),
                        status = status,
                        errorCode = parseErrorCode(cursor.getString(6)),
                        originalSizeBytes = cursor.getLong(7),
                        compressedSizeBytes = cursor.getLong(8),
                        progress = progress,
                        committedUri = cursor.getNullableString(9),
                        errorMessage = cursor.getNullableString(10),
                    ),
                )
            }
        }
        items
    }

    fun getItemRecord(itemId: String): BatchItemRecord? = runSerialized {
        helper.readableDatabase.rawQuery(
            "SELECT * FROM batch_items WHERE item_id = ?",
            arrayOf(itemId),
        ).use { cursor ->
            if (cursor.moveToFirst()) readItemRecord(cursor) else null
        }
    }

    fun listQueuedItems(jobId: String, limit: Int = 50): List<BatchItemRecord> = runSerialized {
        val result = mutableListOf<BatchItemRecord>()
        helper.readableDatabase.rawQuery(
            """
            SELECT * FROM batch_items
            WHERE job_id = ? AND status = 'QUEUED'
            ORDER BY sort_order ASC
            LIMIT ?
            """.trimIndent(),
            arrayOf(jobId, limit.coerceAtLeast(1).toString()),
        ).use { cursor ->
            while (cursor.moveToNext()) {
                result.add(readItemRecord(cursor))
            }
        }
        result
    }

    /**
     * Atomically marks an item `QUEUED -> RUNNING` without incrementing `attempt_count`.
     * Returns `true` if the transition succeeded.
     */
    fun claimItemForRunning(
        itemId: String,
        nowMs: Long = clockMillis(),
    ): Boolean = inImmediateTransaction { db ->
        val values = ContentValues().apply {
            put("status", BatchItemStatus.RUNNING.name)
            put("updated_at_ms", nowMs)
        }
        val rows = db.update(
            "batch_items",
            values,
            "item_id = ? AND status = ?",
            arrayOf(itemId, BatchItemStatus.QUEUED.name),
        )
        rows > 0
    }

    fun updateItemTempOutputPath(
        itemId: String,
        tempOutputPath: String?,
        nowMs: Long = clockMillis(),
    ) = inImmediateTransaction { db ->
        val values = ContentValues().apply {
            if (tempOutputPath != null) put("temp_output_path", tempOutputPath) else putNull("temp_output_path")
            put("updated_at_ms", nowMs)
        }
        db.update("batch_items", values, "item_id = ?", arrayOf(itemId))
    }

    /**
     * Controlled pause transition: `RUNNING -> QUEUED` WITHOUT incrementing `attempt_count`
     * (Poison-Pill Lock).
     */
    fun requeueItemWithoutAttemptIncrement(
        itemId: String,
        nowMs: Long = clockMillis(),
    ): Boolean = inImmediateTransaction { db ->
        val values = ContentValues().apply {
            put("status", BatchItemStatus.QUEUED.name)
            putNull("temp_output_path")
            put("updated_at_ms", nowMs)
        }
        db.update(
            "batch_items",
            values,
            "item_id = ? AND status = ?",
            arrayOf(itemId, BatchItemStatus.RUNNING.name),
        ) > 0
    }

    /**
     * Transitions all `RUNNING` items in [jobId] back to `QUEUED` WITHOUT incrementing
     * `attempt_count`, updates the job to [pausedStatus], and returns the affected item IDs
     * so their temporary scratch directories can be cleaned immediately.
     */
    fun pauseJobControlled(
        jobId: String,
        pausedStatus: BatchJobStatus,
        lastErrorMessage: String? = null,
        thermalCooldownUntilMs: Long = 0L,
        nowMs: Long = clockMillis(),
    ): List<String> = inImmediateTransaction { db ->
        val runningItemIds = mutableListOf<String>()
        db.rawQuery(
            "SELECT item_id FROM batch_items WHERE job_id = ? AND status = 'RUNNING'",
            arrayOf(jobId),
        ).use { cursor ->
            while (cursor.moveToNext()) {
                runningItemIds.add(cursor.getString(0))
            }
        }

        if (runningItemIds.isNotEmpty()) {
            val itemValues = ContentValues().apply {
                put("status", BatchItemStatus.QUEUED.name)
                putNull("temp_output_path")
                put("updated_at_ms", nowMs)
            }
            db.update(
                "batch_items",
                itemValues,
                "job_id = ? AND status = ?",
                arrayOf(jobId, BatchItemStatus.RUNNING.name),
            )
        }

        val jobValues = ContentValues().apply {
            put("status", pausedStatus.name)
            put("updated_at_ms", nowMs)
            put("thermal_cooldown_until_ms", thermalCooldownUntilMs)
            if (lastErrorMessage != null) put("last_error_message", lastErrorMessage) else putNull("last_error_message")
        }
        db.update("batch_jobs", jobValues, "job_id = ?", arrayOf(jobId))
        runningItemIds
    }

    /**
     * Atomically commits a compressed item in a single `BEGIN IMMEDIATE` transaction:
     * 1. Guards against duplicate commits (returns `false` if already `COMMITTED`).
     * 2. Marks `batch_items.status = 'COMMITTED'`, records `committed_uri` & `compressed_size_bytes`, clears `temp_output_path`.
     * 3. Inserts row into `safety_net_mappings` (`UNIQUE(item_id)`).
     * 4. Upserts `safety_net_history` summary for the job.
     */
    fun commitItemAtomically(
        jobId: String,
        itemId: String,
        originalUri: String,
        committedUri: String,
        displayName: String,
        originalSizeBytes: Long,
        compressedSizeBytes: Long,
        nowMs: Long = clockMillis(),
    ): Boolean = inImmediateTransaction { db ->
        val existingStatus = db.rawQuery(
            "SELECT status FROM batch_items WHERE item_id = ?",
            arrayOf(itemId),
        ).use { cursor ->
            if (cursor.moveToFirst()) cursor.getString(0) else null
        }

        if (existingStatus == null || existingStatus == BatchItemStatus.COMMITTED.name) {
            return@inImmediateTransaction false
        }

        val itemValues = ContentValues().apply {
            put("status", BatchItemStatus.COMMITTED.name)
            put("original_size_bytes", originalSizeBytes.coerceAtLeast(0L))
            put("compressed_size_bytes", compressedSizeBytes.coerceAtLeast(0L))
            put("committed_uri", committedUri)
            putNull("temp_output_path")
            put("error_code", BatchErrorCode.NONE.name)
            putNull("error_message")
            put("updated_at_ms", nowMs)
        }
        db.update("batch_items", itemValues, "item_id = ?", arrayOf(itemId))

        val mappingValues = ContentValues().apply {
            put("mapping_id", "map_${UUID.randomUUID()}")
            put("job_id", jobId)
            put("item_id", itemId)
            put("original_uri", originalUri)
            put("compressed_uri", committedUri)
            put("display_name", displayName)
            put("original_size_bytes", originalSizeBytes.coerceAtLeast(0L))
            put("compressed_size_bytes", compressedSizeBytes.coerceAtLeast(0L))
            put("committed_at_ms", nowMs)
            putNull("trashed_at_ms")
            putNull("trash_expires_at_ms")
        }
        db.insertWithOnConflict(
            "safety_net_mappings",
            null,
            mappingValues,
            SQLiteDatabase.CONFLICT_IGNORE,
        )

        upsertSafetyNetHistoryLocked(db, jobId, nowMs)
        touchJobUpdatedAtLocked(db, jobId, nowMs)
        true
    }

    fun markItemSkippedNoGain(
        jobId: String,
        itemId: String,
        reason: String? = null,
        nowMs: Long = clockMillis(),
    ) = inImmediateTransaction { db ->
        val values = ContentValues().apply {
            put("status", BatchItemStatus.SKIPPED_NO_GAIN.name)
            put("compressed_size_bytes", 0L)
            putNull("temp_output_path")
            put("error_code", BatchErrorCode.NONE.name)
            if (reason != null) put("error_message", reason) else putNull("error_message")
            put("updated_at_ms", nowMs)
        }
        db.update("batch_items", values, "item_id = ?", arrayOf(itemId))
        upsertSafetyNetHistoryLocked(db, jobId, nowMs)
        touchJobUpdatedAtLocked(db, jobId, nowMs)
    }

    fun markItemFailed(
        jobId: String,
        itemId: String,
        errorCode: BatchErrorCode,
        errorMessage: String?,
        incrementAttempt: Boolean,
        nowMs: Long = clockMillis(),
    ) = inImmediateTransaction { db ->
        val currentAttempts = db.rawQuery(
            "SELECT attempt_count FROM batch_items WHERE item_id = ?",
            arrayOf(itemId),
        ).use { cursor ->
            if (cursor.moveToFirst()) cursor.getInt(0) else 0
        }

        val nextAttempts = if (incrementAttempt) currentAttempts + 1 else currentAttempts
        val effectiveCode = if (incrementAttempt && nextAttempts >= POISON_PILL_MAX_ATTEMPTS) {
            BatchErrorCode.CORRUPTED_INPUT
        } else {
            errorCode
        }
        val effectiveMessage = if (incrementAttempt && nextAttempts >= POISON_PILL_MAX_ATTEMPTS) {
            errorMessage ?: "Item failed repeatedly ($nextAttempts attempts) and was quarantined."
        } else {
            errorMessage
        }

        val values = ContentValues().apply {
            put("status", BatchItemStatus.FAILED.name)
            put("error_code", effectiveCode.name)
            if (effectiveMessage != null) put("error_message", effectiveMessage) else putNull("error_message")
            putNull("temp_output_path")
            put("attempt_count", nextAttempts)
            put("updated_at_ms", nowMs)
        }
        db.update("batch_items", values, "item_id = ?", arrayOf(itemId))
        if (!effectiveMessage.isNullOrBlank()) {
            val jobValues = ContentValues().apply {
                put("last_error_message", effectiveMessage)
                put("updated_at_ms", nowMs)
            }
            db.update("batch_jobs", jobValues, "job_id = ?", arrayOf(jobId))
        }
        upsertSafetyNetHistoryLocked(db, jobId, nowMs)
        touchJobUpdatedAtLocked(db, jobId, nowMs)
    }

    fun markItemCancelled(
        jobId: String,
        itemId: String,
        nowMs: Long = clockMillis(),
    ) = inImmediateTransaction { db ->
        val values = ContentValues().apply {
            put("status", BatchItemStatus.CANCELLED.name)
            putNull("temp_output_path")
            put("updated_at_ms", nowMs)
        }
        db.update(
            "batch_items",
            values,
            "item_id = ? AND status IN ('QUEUED', 'RUNNING')",
            arrayOf(itemId),
        )
        touchJobUpdatedAtLocked(db, jobId, nowMs)
    }

    fun updateJobStatus(
        jobId: String,
        status: BatchJobStatus,
        lastErrorMessage: String? = null,
        thermalCooldownUntilMs: Long = 0L,
        nowMs: Long = clockMillis(),
    ) = inImmediateTransaction { db ->
        val values = ContentValues().apply {
            put("status", status.name)
            put("updated_at_ms", nowMs)
            put("thermal_cooldown_until_ms", thermalCooldownUntilMs)
            if (lastErrorMessage != null) put("last_error_message", lastErrorMessage) else putNull("last_error_message")
        }
        db.update("batch_jobs", values, "job_id = ?", arrayOf(jobId))
    }

    fun cancelJob(
        jobId: String,
        nowMs: Long = clockMillis(),
    ): List<String> = inImmediateTransaction { db ->
        val affectedItemIds = mutableListOf<String>()
        db.rawQuery(
            "SELECT item_id FROM batch_items WHERE job_id = ? AND status IN ('QUEUED', 'RUNNING')",
            arrayOf(jobId),
        ).use { cursor ->
            while (cursor.moveToNext()) {
                affectedItemIds.add(cursor.getString(0))
            }
        }

        val itemValues = ContentValues().apply {
            put("status", BatchItemStatus.CANCELLED.name)
            putNull("temp_output_path")
            put("updated_at_ms", nowMs)
        }
        db.update(
            "batch_items",
            itemValues,
            "job_id = ? AND status IN ('QUEUED', 'RUNNING')",
            arrayOf(jobId),
        )

        val jobValues = ContentValues().apply {
            put("status", BatchJobStatus.CANCELLED.name)
            put("updated_at_ms", nowMs)
            put("thermal_cooldown_until_ms", 0L)
        }
        db.update("batch_jobs", jobValues, "job_id = ?", arrayOf(jobId))
        upsertSafetyNetHistoryLocked(db, jobId, nowMs)
        affectedItemIds
    }

    fun finalizeJobIfDrained(
        jobId: String,
        nowMs: Long = clockMillis(),
    ): BatchJobStatus = inImmediateTransaction { db ->
        val job = queryJobRecordLocked(db, jobId) ?: return@inImmediateTransaction BatchJobStatus.FAILED
        val counts = queryItemCountsLocked(db, jobId)
        if (counts.queued > 0L || counts.running > 0L) {
            return@inImmediateTransaction job.status
        }

        val finalStatus = when {
            job.status == BatchJobStatus.CANCELLED -> BatchJobStatus.CANCELLED
            counts.committed > 0L -> {
                if (job.trashCompleted) BatchJobStatus.COMPLETED else BatchJobStatus.AWAITING_TRASH
            }
            counts.skippedNoGain > 0L -> BatchJobStatus.COMPLETED
            counts.cancelled > 0L && counts.failed == 0L -> BatchJobStatus.CANCELLED
            counts.failed > 0L -> BatchJobStatus.FAILED
            else -> BatchJobStatus.COMPLETED
        }

        val values = ContentValues().apply {
            put("status", finalStatus.name)
            put("updated_at_ms", nowMs)
            put("thermal_cooldown_until_ms", 0L)
        }
        db.update("batch_jobs", values, "job_id = ?", arrayOf(jobId))
        upsertSafetyNetHistoryLocked(db, jobId, nowMs)
        finalStatus
    }

    /**
     * Startup crash-recovery transaction (Poison-Pill Lock):
     * - Finds all items stuck in `RUNNING` from a prior killed process.
     * - Increments `attempt_count`:
     *   - If `attempt_count >= 3`: quarantines to `FAILED(CORRUPTED_INPUT)`.
     *   - Else: transitions `RUNNING -> QUEUED` with `temp_output_path = NULL`.
     * - Collects all jobs that were `RUNNING` (or still have `QUEUED` items after recovery) so
     *   the coordinator can clean temp files and resume cleanly with 0 duplicate commits.
     */
    fun recoverInterruptedJobsOnStartup(
        nowMs: Long = clockMillis(),
    ): CrashRecoveryReport = inImmediateTransaction { db ->
        val interruptedItemIds = mutableListOf<String>()
        val interruptedTempPaths = mutableListOf<String>()
        val quarantinedPoisonPills = mutableListOf<String>()
        val affectedJobIds = linkedSetOf<String>()

        db.rawQuery(
            "SELECT item_id, job_id, attempt_count, temp_output_path FROM batch_items WHERE status = 'RUNNING'",
            null,
        ).use { cursor ->
            while (cursor.moveToNext()) {
                val itemId = cursor.getString(0)
                val jobId = cursor.getString(1)
                val attempts = cursor.getInt(2)
                val tempPath = cursor.getNullableString(3)

                interruptedItemIds.add(itemId)
                if (!tempPath.isNullOrBlank()) {
                    interruptedTempPaths.add(tempPath)
                }
                affectedJobIds.add(jobId)

                val nextAttempt = attempts + 1
                val values = ContentValues().apply {
                    put("attempt_count", nextAttempt)
                    putNull("temp_output_path")
                    put("updated_at_ms", nowMs)
                    if (nextAttempt >= POISON_PILL_MAX_ATTEMPTS) {
                        put("status", BatchItemStatus.FAILED.name)
                        put("error_code", BatchErrorCode.CORRUPTED_INPUT.name)
                        put(
                            "error_message",
                            "Quarantined after $nextAttempt interrupted attempts (poison-pill protection).",
                        )
                        quarantinedPoisonPills.add(itemId)
                    } else {
                        put("status", BatchItemStatus.QUEUED.name)
                    }
                }
                db.update("batch_items", values, "item_id = ?", arrayOf(itemId))
            }
        }

        // Also include jobs left in RUNNING or QUEUED state across the crash.
        db.rawQuery(
            "SELECT job_id FROM batch_jobs WHERE status IN ('RUNNING', 'QUEUED') ORDER BY created_at_ms ASC",
            null,
        ).use { cursor ->
            while (cursor.moveToNext()) {
                affectedJobIds.add(cursor.getString(0))
            }
        }

        val resumableJobIds = mutableListOf<String>()
        for (jobId in affectedJobIds) {
            val counts = queryItemCountsLocked(db, jobId)
            val job = queryJobRecordLocked(db, jobId) ?: continue
            if (counts.queued > 0L) {
                val jobValues = ContentValues().apply {
                    put("status", BatchJobStatus.QUEUED.name)
                    put("updated_at_ms", nowMs)
                    put("thermal_cooldown_until_ms", 0L)
                }
                db.update("batch_jobs", jobValues, "job_id = ?", arrayOf(jobId))
                resumableJobIds.add(jobId)
            } else {
                val finalStatus = when {
                    counts.committed > 0L -> if (job.trashCompleted) BatchJobStatus.COMPLETED else BatchJobStatus.AWAITING_TRASH
                    counts.skippedNoGain > 0L -> BatchJobStatus.COMPLETED
                    counts.failed > 0L -> BatchJobStatus.FAILED
                    else -> BatchJobStatus.COMPLETED
                }
                val jobValues = ContentValues().apply {
                    put("status", finalStatus.name)
                    put("updated_at_ms", nowMs)
                    put("thermal_cooldown_until_ms", 0L)
                }
                db.update("batch_jobs", jobValues, "job_id = ?", arrayOf(jobId))
                upsertSafetyNetHistoryLocked(db, jobId, nowMs)
            }
        }

        CrashRecoveryReport(
            interruptedItemIds = interruptedItemIds,
            interruptedTempPaths = interruptedTempPaths,
            quarantinedPoisonPillItemIds = quarantinedPoisonPills,
            resumableJobIds = resumableJobIds,
        )
    }

    /**
     * Mandatory Overnight Scanner Exclusion Lock:
     * Returns the union of:
     * (a) BOTH `original_uri` AND `compressed_uri` from `safety_net_mappings`, AND
     * (b) all `source_uri` from `batch_items` where `status IN ('QUEUED', 'RUNNING', 'COMMITTED', 'SKIPPED_NO_GAIN')`.
     *
     * Every URI is expanded via [MediaStoreUriNormalizer.expandEquivalentKeys] so both raw URIs
     * and API 29+ `external_primary` <-> `external` / canonical `media:<type>:<id>` forms match.
     */
    fun loadExcludedOvernightUris(): Set<String> = runSerialized {
        val db = helper.readableDatabase
        val excluded = HashSet<String>()

        db.rawQuery(
            "SELECT original_uri, compressed_uri FROM safety_net_mappings",
            null,
        ).use { cursor ->
            while (cursor.moveToNext()) {
                val orig = cursor.getNullableString(0)
                val comp = cursor.getNullableString(1)
                if (!orig.isNullOrBlank()) {
                    excluded.addAll(MediaStoreUriNormalizer.expandEquivalentKeys(orig))
                }
                if (!comp.isNullOrBlank()) {
                    excluded.addAll(MediaStoreUriNormalizer.expandEquivalentKeys(comp))
                }
            }
        }

        db.rawQuery(
            """
            SELECT source_uri FROM batch_items
            WHERE status IN ('QUEUED', 'RUNNING', 'COMMITTED', 'SKIPPED_NO_GAIN')
            """.trimIndent(),
            null,
        ).use { cursor ->
            while (cursor.moveToNext()) {
                val uri = cursor.getNullableString(0)
                if (!uri.isNullOrBlank()) {
                    excluded.addAll(MediaStoreUriNormalizer.expandEquivalentKeys(uri))
                }
            }
        }

        excluded
    }

    /** Source URIs of items that are still queued or running. */
    fun loadLiveBatchSourceUris(): Set<String> = runSerialized {
        val db = helper.readableDatabase
        val live = HashSet<String>()
        db.rawQuery(
            """
            SELECT source_uri FROM batch_items
            WHERE status IN ('QUEUED', 'RUNNING')
            """.trimIndent(),
            null,
        ).use { cursor ->
            while (cursor.moveToNext()) {
                val uri = cursor.getNullableString(0)
                if (!uri.isNullOrBlank()) live.add(uri)
            }
        }
        live
    }

    fun listSafetyNetHistory(limit: Int): List<SafetyNetRecord> = runSerialized {
        val db = helper.readableDatabase
        val safeLimit = limit.coerceIn(1, 500)
        val records = mutableListOf<SafetyNetRecord>()
        db.rawQuery(
            """
            SELECT record_id, job_id, trigger, created_at_ms, trash_expires_at_ms,
                   files_committed, files_trashed, files_skipped_no_gain, files_failed,
                   total_original_bytes, total_compressed_bytes, total_bytes_saved, trash_status
            FROM safety_net_history
            ORDER BY created_at_ms DESC
            LIMIT ?
            """.trimIndent(),
            arrayOf(safeLimit.toString()),
        ).use { cursor ->
            while (cursor.moveToNext()) {
                records.add(
                    SafetyNetRecord(
                        recordId = cursor.getString(0),
                        jobId = cursor.getString(1),
                        trigger = parseTrigger(cursor.getString(2)),
                        createdAtEpochMs = cursor.getLong(3),
                        trashExpiresAtEpochMs = cursor.getLong(4),
                        filesCommitted = cursor.getLong(5),
                        filesTrashed = cursor.getLong(6),
                        filesSkippedNoGain = cursor.getLong(7),
                        filesFailed = cursor.getLong(8),
                        totalOriginalBytes = cursor.getLong(9),
                        totalCompressedBytes = cursor.getLong(10),
                        totalBytesSaved = cursor.getLong(11),
                        trashStatus = parseSafetyNetTrashStatus(cursor.getString(12)),
                    ),
                )
            }
        }
        records
    }

    fun listSafetyNetMappings(jobId: String): List<SafetyNetItemMapping> = runSerialized {
        queryMappingsLocked(helper.readableDatabase, jobId, onlyUntrashed = false)
    }

    fun listUntrashedSafetyNetMappings(jobId: String): List<SafetyNetItemMapping> = runSerialized {
        queryMappingsLocked(helper.readableDatabase, jobId, onlyUntrashed = true)
    }

    fun recordTrashOutcome(
        jobId: String,
        trashedMappingIds: List<String>,
        trashStatus: SafetyNetTrashStatus,
        trashedAtMs: Long,
        trashExpiresAtMs: Long,
        nowMs: Long = clockMillis(),
    ) = inImmediateTransaction { db ->
        for (mappingId in trashedMappingIds) {
            val values = ContentValues().apply {
                put("trashed_at_ms", trashedAtMs)
                put("trash_expires_at_ms", trashExpiresAtMs)
            }
            db.update("safety_net_mappings", values, "mapping_id = ?", arrayOf(mappingId))
        }

        upsertSafetyNetHistoryLocked(
            db = db,
            jobId = jobId,
            nowMs = nowMs,
            explicitTrashStatus = trashStatus,
            explicitTrashExpiresAtMs = if (trashedMappingIds.isNotEmpty()) trashExpiresAtMs else null,
        )

        val remainingUntrashed = countUntrashedMappingsLocked(db, jobId)
        val trashCompleted = remainingUntrashed == 0L && trashStatus == SafetyNetTrashStatus.TRASHED
        val jobValues = ContentValues().apply {
            put("trash_completed", if (trashCompleted) 1 else 0)
            if (trashCompleted) {
                put("status", BatchJobStatus.COMPLETED.name)
            }
            put("updated_at_ms", nowMs)
        }
        db.update("batch_jobs", jobValues, "job_id = ?", arrayOf(jobId))
    }

    fun saveOvernightConfig(
        config: OvernightScheduleConfig,
        nowMs: Long = clockMillis(),
    ) = inImmediateTransaction { db ->
        val values = ContentValues().apply {
            put("id", 1)
            put("enabled", if (config.enabled) 1 else 0)
            put("window_start_hour", config.windowStartHour.coerceIn(0L, 23L))
            put("window_start_minute", config.windowStartMinute.coerceIn(0L, 59L))
            put("window_end_hour", config.windowEndHour.coerceIn(0L, 23L))
            put("window_end_minute", config.windowEndMinute.coerceIn(0L, 59L))
            put("min_media_age_months", config.minMediaAgeMonths.coerceAtLeast(0L))
            put("preset", config.preset.name)
            put("output_format", config.outputFormat.name)
            put("max_files_per_night", config.maxFilesPerNight.coerceIn(1L, 2000L))
            put("min_battery_percent", config.minBatteryPercent.coerceIn(15L, 95L))
            put("updated_at_ms", nowMs)
        }
        db.insertWithOnConflict("overnight_config", null, values, SQLiteDatabase.CONFLICT_REPLACE)
    }

    fun getOvernightConfig(): OvernightScheduleConfig = runSerialized {
        helper.readableDatabase.rawQuery(
            """
            SELECT enabled, window_start_hour, window_start_minute, window_end_hour, window_end_minute,
                   min_media_age_months, preset, output_format, max_files_per_night, min_battery_percent
            FROM overnight_config
            WHERE id = 1
            """.trimIndent(),
            null,
        ).use { cursor ->
            if (cursor.moveToFirst()) {
                OvernightScheduleConfig(
                    enabled = cursor.getInt(0) != 0,
                    windowStartHour = cursor.getLong(1),
                    windowStartMinute = cursor.getLong(2),
                    windowEndHour = cursor.getLong(3),
                    windowEndMinute = cursor.getLong(4),
                    minMediaAgeMonths = cursor.getLong(5),
                    preset = parsePreset(cursor.getString(6)),
                    outputFormat = parseOutputFormat(cursor.getString(7)),
                    maxFilesPerNight = cursor.getLong(8),
                    minBatteryPercent = cursor.getLong(9),
                )
            } else {
                defaultOvernightConfig()
            }
        }
    }

    override fun close() {
        runCatching {
            runSerialized { helper.close() }
        }
        dbExecutor.shutdown()
        runCatching { dbExecutor.awaitTermination(2, TimeUnit.SECONDS) }
    }

    private fun queryJobRecordLocked(db: SQLiteDatabase, jobId: String): BatchJobRecord? {
        return db.rawQuery(
            """
            SELECT job_id, trigger, preset, output_format, strip_privacy_metadata,
                   auto_commit_to_gallery, status, created_at_ms, updated_at_ms,
                   thermal_cooldown_until_ms, trash_completed, last_error_message
            FROM batch_jobs
            WHERE job_id = ?
            """.trimIndent(),
            arrayOf(jobId),
        ).use { cursor ->
            if (!cursor.moveToFirst()) return null
            BatchJobRecord(
                jobId = cursor.getString(0),
                trigger = parseTrigger(cursor.getString(1)),
                preset = parsePreset(cursor.getString(2)),
                outputFormat = parseOutputFormat(cursor.getString(3)),
                stripPrivacyMetadata = cursor.getInt(4) != 0,
                autoCommitToGallery = cursor.getInt(5) != 0,
                status = parseJobStatus(cursor.getString(6)),
                createdAtMs = cursor.getLong(7),
                updatedAtMs = cursor.getLong(8),
                thermalCooldownUntilMs = cursor.getLong(9),
                trashCompleted = cursor.getInt(10) != 0,
                lastErrorMessage = cursor.getNullableString(11),
            )
        }
    }

    private data class ItemAggregates(
        val total: Long,
        val queued: Long,
        val running: Long,
        val committed: Long,
        val skippedNoGain: Long,
        val failed: Long,
        val cancelled: Long,
        val totalOriginalBytes: Long,
        val totalCompressedBytes: Long,
        val committedOriginalBytes: Long,
        val committedCompressedBytes: Long,
    )

    private fun queryItemCountsLocked(db: SQLiteDatabase, jobId: String): ItemAggregates {
        return db.rawQuery(
            """
            SELECT
              COUNT(*) AS total,
              SUM(CASE WHEN status = 'QUEUED' THEN 1 ELSE 0 END),
              SUM(CASE WHEN status = 'RUNNING' THEN 1 ELSE 0 END),
              SUM(CASE WHEN status = 'COMMITTED' THEN 1 ELSE 0 END),
              SUM(CASE WHEN status = 'SKIPPED_NO_GAIN' THEN 1 ELSE 0 END),
              SUM(CASE WHEN status = 'FAILED' THEN 1 ELSE 0 END),
              SUM(CASE WHEN status = 'CANCELLED' THEN 1 ELSE 0 END),
              COALESCE(SUM(original_size_bytes), 0),
              COALESCE(SUM(CASE WHEN status = 'COMMITTED' THEN compressed_size_bytes ELSE 0 END), 0),
              COALESCE(SUM(CASE WHEN status = 'COMMITTED' THEN original_size_bytes ELSE 0 END), 0),
              COALESCE(SUM(CASE WHEN status = 'COMMITTED' THEN compressed_size_bytes ELSE 0 END), 0)
            FROM batch_items
            WHERE job_id = ?
            """.trimIndent(),
            arrayOf(jobId),
        ).use { cursor ->
            if (!cursor.moveToFirst()) {
                ItemAggregates(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
            } else {
                ItemAggregates(
                    total = cursor.getLong(0),
                    queued = cursor.getLong(1),
                    running = cursor.getLong(2),
                    committed = cursor.getLong(3),
                    skippedNoGain = cursor.getLong(4),
                    failed = cursor.getLong(5),
                    cancelled = cursor.getLong(6),
                    totalOriginalBytes = cursor.getLong(7),
                    totalCompressedBytes = cursor.getLong(8),
                    committedOriginalBytes = cursor.getLong(9),
                    committedCompressedBytes = cursor.getLong(10),
                )
            }
        }
    }

    private fun countUntrashedMappingsLocked(db: SQLiteDatabase, jobId: String): Long {
        return db.rawQuery(
            "SELECT COUNT(*) FROM safety_net_mappings WHERE job_id = ? AND trashed_at_ms IS NULL",
            arrayOf(jobId),
        ).use { cursor ->
            if (cursor.moveToFirst()) cursor.getLong(0) else 0L
        }
    }

    private fun countTrashedMappingsLocked(db: SQLiteDatabase, jobId: String): Long {
        return db.rawQuery(
            "SELECT COUNT(*) FROM safety_net_mappings WHERE job_id = ? AND trashed_at_ms IS NOT NULL",
            arrayOf(jobId),
        ).use { cursor ->
            if (cursor.moveToFirst()) cursor.getLong(0) else 0L
        }
    }

    private fun buildJobSnapshotLocked(
        db: SQLiteDatabase,
        jobId: String,
        thermalState: BatchThermalState,
        cooldownRemainingSec: Long,
    ): BatchJobSnapshot? {
        val job = queryJobRecordLocked(db, jobId) ?: return null
        val agg = queryItemCountsLocked(db, jobId)
        val pendingTrashCount = countUntrashedMappingsLocked(db, jobId)
        val bytesSaved = (agg.committedOriginalBytes - agg.committedCompressedBytes).coerceAtLeast(0L)
        val finishedCount = agg.committed + agg.skippedNoGain + agg.failed + agg.cancelled
        val overallProgress = if (agg.total <= 0L) {
            1.0
        } else {
            (finishedCount.toDouble() / agg.total.toDouble()).coerceIn(0.0, 1.0)
        }

        return BatchJobSnapshot(
            jobId = job.jobId,
            trigger = job.trigger,
            status = job.status,
            createdAtEpochMs = job.createdAtMs,
            updatedAtEpochMs = job.updatedAtMs,
            totalCount = agg.total,
            queuedCount = agg.queued,
            runningCount = agg.running,
            committedCount = agg.committed,
            skippedNoGainCount = agg.skippedNoGain,
            failedCount = agg.failed,
            cancelledCount = agg.cancelled,
            totalOriginalBytes = agg.totalOriginalBytes,
            totalCompressedBytes = agg.totalCompressedBytes,
            totalBytesSaved = bytesSaved,
            overallProgress = overallProgress,
            currentThermalState = thermalState,
            thermalCooldownSecondsRemaining = cooldownRemainingSec.coerceAtLeast(0L),
            pendingTrashCount = pendingTrashCount,
            trashCompleted = job.trashCompleted,
            lastErrorMessage = job.lastErrorMessage,
        )
    }

    private fun upsertSafetyNetHistoryLocked(
        db: SQLiteDatabase,
        jobId: String,
        nowMs: Long,
        explicitTrashStatus: SafetyNetTrashStatus? = null,
        explicitTrashExpiresAtMs: Long? = null,
    ) {
        val job = queryJobRecordLocked(db, jobId) ?: return
        val agg = queryItemCountsLocked(db, jobId)
        val trashedCount = countTrashedMappingsLocked(db, jobId)
        val bytesSaved = (agg.committedOriginalBytes - agg.committedCompressedBytes).coerceAtLeast(0L)

        var existingRecordId: String? = null
        var existingTrashStatus: SafetyNetTrashStatus = SafetyNetTrashStatus.PENDING
        var existingExpiresAtMs: Long = 0L

        db.rawQuery(
            "SELECT record_id, trash_status, trash_expires_at_ms FROM safety_net_history WHERE job_id = ?",
            arrayOf(jobId),
        ).use { cursor ->
            if (cursor.moveToFirst()) {
                existingRecordId = cursor.getString(0)
                existingTrashStatus = parseSafetyNetTrashStatus(cursor.getString(1))
                existingExpiresAtMs = cursor.getLong(2)
            }
        }

        val effectiveTrashStatus = explicitTrashStatus ?: existingTrashStatus
        val effectiveExpiresAtMs = explicitTrashExpiresAtMs ?: existingExpiresAtMs

        val values = ContentValues().apply {
            put("record_id", existingRecordId ?: "snet_${UUID.randomUUID()}")
            put("job_id", jobId)
            put("trigger", job.trigger.name)
            put("created_at_ms", job.createdAtMs)
            put("trash_expires_at_ms", effectiveExpiresAtMs)
            put("files_committed", agg.committed)
            put("files_trashed", trashedCount)
            put("files_skipped_no_gain", agg.skippedNoGain)
            put("files_failed", agg.failed)
            put("total_original_bytes", agg.committedOriginalBytes)
            put("total_compressed_bytes", agg.committedCompressedBytes)
            put("total_bytes_saved", bytesSaved)
            put("trash_status", effectiveTrashStatus.name)
        }

        if (existingRecordId == null) {
            db.insertWithOnConflict(
                "safety_net_history",
                null,
                values,
                SQLiteDatabase.CONFLICT_REPLACE,
            )
        } else {
            db.update("safety_net_history", values, "job_id = ?", arrayOf(jobId))
        }
    }

    private fun touchJobUpdatedAtLocked(db: SQLiteDatabase, jobId: String, nowMs: Long) {
        val values = ContentValues().apply { put("updated_at_ms", nowMs) }
        db.update("batch_jobs", values, "job_id = ?", arrayOf(jobId))
    }

    private fun queryMappingsLocked(
        db: SQLiteDatabase,
        jobId: String,
        onlyUntrashed: Boolean,
    ): List<SafetyNetItemMapping> {
        val whereClause = if (onlyUntrashed) {
            "job_id = ? AND trashed_at_ms IS NULL"
        } else {
            "job_id = ?"
        }
        val list = mutableListOf<SafetyNetItemMapping>()
        db.rawQuery(
            """
            SELECT mapping_id, job_id, item_id, original_uri, compressed_uri, display_name,
                   original_size_bytes, compressed_size_bytes, committed_at_ms,
                   trashed_at_ms, trash_expires_at_ms
            FROM safety_net_mappings
            WHERE $whereClause
            ORDER BY committed_at_ms ASC
            """.trimIndent(),
            arrayOf(jobId),
        ).use { cursor ->
            while (cursor.moveToNext()) {
                list.add(
                    SafetyNetItemMapping(
                        mappingId = cursor.getString(0),
                        jobId = cursor.getString(1),
                        itemId = cursor.getString(2),
                        originalUri = cursor.getString(3),
                        compressedUri = cursor.getString(4),
                        displayName = cursor.getString(5),
                        originalSizeBytes = cursor.getLong(6),
                        compressedSizeBytes = cursor.getLong(7),
                        committedAtEpochMs = cursor.getLong(8),
                        trashedAtEpochMs = cursor.getNullableLong(9),
                        trashExpiresAtEpochMs = cursor.getNullableLong(10),
                    ),
                )
            }
        }
        return list
    }

    private fun readItemRecord(cursor: Cursor): BatchItemRecord {
        return BatchItemRecord(
            itemId = cursor.getString(cursor.getColumnIndexOrThrow("item_id")),
            jobId = cursor.getString(cursor.getColumnIndexOrThrow("job_id")),
            sortOrder = cursor.getInt(cursor.getColumnIndexOrThrow("sort_order")),
            sourceUri = cursor.getString(cursor.getColumnIndexOrThrow("source_uri")),
            displayName = cursor.getString(cursor.getColumnIndexOrThrow("display_name")),
            mediaType = parseMediaType(cursor.getString(cursor.getColumnIndexOrThrow("media_type"))),
            albumName = cursor.getNullableString(cursor.getColumnIndexOrThrow("album_name")),
            creationTimeMs = cursor.getNullableLong(cursor.getColumnIndexOrThrow("creation_time_ms")),
            originalSizeBytes = cursor.getLong(cursor.getColumnIndexOrThrow("original_size_bytes")),
            compressedSizeBytes = cursor.getLong(cursor.getColumnIndexOrThrow("compressed_size_bytes")),
            targetSizeBytes = cursor.getNullableLong(cursor.getColumnIndexOrThrow("target_size_bytes")),
            maxDimensionPx = cursor.getNullableLong(cursor.getColumnIndexOrThrow("max_dimension_px")),
            muteAudio = cursor.getInt(cursor.getColumnIndexOrThrow("mute_audio")) != 0,
            status = parseItemStatus(cursor.getString(cursor.getColumnIndexOrThrow("status"))),
            errorCode = parseErrorCode(cursor.getString(cursor.getColumnIndexOrThrow("error_code"))),
            errorMessage = cursor.getNullableString(cursor.getColumnIndexOrThrow("error_message")),
            tempOutputPath = cursor.getNullableString(cursor.getColumnIndexOrThrow("temp_output_path")),
            committedUri = cursor.getNullableString(cursor.getColumnIndexOrThrow("committed_uri")),
            attemptCount = cursor.getInt(cursor.getColumnIndexOrThrow("attempt_count")),
            updatedAtMs = cursor.getLong(cursor.getColumnIndexOrThrow("updated_at_ms")),
        )
    }

    private fun Cursor.getNullableString(index: Int): String? {
        return if (isNull(index)) null else getString(index)
    }

    private fun Cursor.getNullableLong(index: Int): Long? {
        return if (isNull(index)) null else getLong(index)
    }

    private class SchemaOpenHelper(
        context: Context,
        databaseName: String,
    ) : SQLiteOpenHelper(context, databaseName, null, DATABASE_VERSION) {

        override fun onConfigure(db: SQLiteDatabase) {
            super.onConfigure(db)
            db.enableWriteAheadLogging()
            db.setForeignKeyConstraintsEnabled(true)
            applyPragma(db, "PRAGMA synchronous=NORMAL")
            applyPragma(db, "PRAGMA busy_timeout=5000")
        }

        override fun onCreate(db: SQLiteDatabase) {
            db.execSQL(
                """
                CREATE TABLE batch_jobs (
                  job_id TEXT PRIMARY KEY,
                  trigger TEXT NOT NULL,
                  preset TEXT NOT NULL,
                  output_format TEXT NOT NULL,
                  strip_privacy_metadata INTEGER NOT NULL DEFAULT 0,
                  auto_commit_to_gallery INTEGER NOT NULL DEFAULT 1,
                  status TEXT NOT NULL,
                  created_at_ms INTEGER NOT NULL,
                  updated_at_ms INTEGER NOT NULL,
                  thermal_cooldown_until_ms INTEGER NOT NULL DEFAULT 0,
                  trash_completed INTEGER NOT NULL DEFAULT 0,
                  last_error_message TEXT
                )
                """.trimIndent(),
            )

            db.execSQL(
                """
                CREATE TABLE batch_items (
                  item_id TEXT PRIMARY KEY,
                  job_id TEXT NOT NULL REFERENCES batch_jobs(job_id) ON DELETE CASCADE,
                  sort_order INTEGER NOT NULL,
                  source_uri TEXT NOT NULL,
                  display_name TEXT NOT NULL,
                  media_type TEXT NOT NULL,
                  album_name TEXT,
                  creation_time_ms INTEGER,
                  original_size_bytes INTEGER NOT NULL,
                  compressed_size_bytes INTEGER NOT NULL DEFAULT 0,
                  target_size_bytes INTEGER,
                  max_dimension_px INTEGER,
                  mute_audio INTEGER NOT NULL DEFAULT 0,
                  status TEXT NOT NULL,
                  error_code TEXT NOT NULL DEFAULT 'NONE',
                  error_message TEXT,
                  temp_output_path TEXT,
                  committed_uri TEXT,
                  attempt_count INTEGER NOT NULL DEFAULT 0,
                  updated_at_ms INTEGER NOT NULL
                )
                """.trimIndent(),
            )
            db.execSQL(
                "CREATE INDEX idx_batch_items_job_status ON batch_items(job_id, status, sort_order)",
            )

            db.execSQL(
                """
                CREATE TABLE safety_net_history (
                  record_id TEXT PRIMARY KEY,
                  job_id TEXT NOT NULL UNIQUE REFERENCES batch_jobs(job_id) ON DELETE CASCADE,
                  trigger TEXT NOT NULL,
                  created_at_ms INTEGER NOT NULL,
                  trash_expires_at_ms INTEGER NOT NULL DEFAULT 0,
                  files_committed INTEGER NOT NULL DEFAULT 0,
                  files_trashed INTEGER NOT NULL DEFAULT 0,
                  files_skipped_no_gain INTEGER NOT NULL DEFAULT 0,
                  files_failed INTEGER NOT NULL DEFAULT 0,
                  total_original_bytes INTEGER NOT NULL DEFAULT 0,
                  total_compressed_bytes INTEGER NOT NULL DEFAULT 0,
                  total_bytes_saved INTEGER NOT NULL DEFAULT 0,
                  trash_status TEXT NOT NULL DEFAULT 'PENDING'
                )
                """.trimIndent(),
            )

            db.execSQL(
                """
                CREATE TABLE safety_net_mappings (
                  mapping_id TEXT PRIMARY KEY,
                  job_id TEXT NOT NULL REFERENCES batch_jobs(job_id) ON DELETE CASCADE,
                  item_id TEXT NOT NULL UNIQUE,
                  original_uri TEXT NOT NULL,
                  compressed_uri TEXT NOT NULL,
                  display_name TEXT NOT NULL,
                  original_size_bytes INTEGER NOT NULL,
                  compressed_size_bytes INTEGER NOT NULL,
                  committed_at_ms INTEGER NOT NULL,
                  trashed_at_ms INTEGER,
                  trash_expires_at_ms INTEGER
                )
                """.trimIndent(),
            )
            db.execSQL(
                "CREATE INDEX idx_safety_mappings_job ON safety_net_mappings(job_id)",
            )

            db.execSQL(
                """
                CREATE TABLE overnight_config (
                  id INTEGER PRIMARY KEY CHECK (id = 1),
                  enabled INTEGER NOT NULL DEFAULT 0,
                  window_start_hour INTEGER NOT NULL DEFAULT 23,
                  window_start_minute INTEGER NOT NULL DEFAULT 0,
                  window_end_hour INTEGER NOT NULL DEFAULT 6,
                  window_end_minute INTEGER NOT NULL DEFAULT 0,
                  min_media_age_months INTEGER NOT NULL DEFAULT 3,
                  preset TEXT NOT NULL DEFAULT 'SMART_BALANCE',
                  output_format TEXT NOT NULL DEFAULT 'AUTO_OPTIMAL',
                  max_files_per_night INTEGER NOT NULL DEFAULT 200,
                  min_battery_percent INTEGER NOT NULL DEFAULT 20,
                  updated_at_ms INTEGER NOT NULL
                )
                """.trimIndent(),
            )
        }

        override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
            // Schema version 1 — future migrations will execute explicit ALTER TABLE statements.
        }

        private fun applyPragma(db: SQLiteDatabase, pragmaSql: String) {
            runCatching {
                db.rawQuery(pragmaSql, null).use { cursor ->
                    cursor.moveToFirst()
                }
            }
        }
    }

    companion object {
        const val DATABASE_NAME = "aeroshrink_batch_v1.db"
        const val DATABASE_VERSION = 1
        const val POISON_PILL_MAX_ATTEMPTS = 3
        const val SAFETY_NET_RETENTION_MS = 30L * 24L * 60L * 60L * 1000L

        fun defaultOvernightConfig(): OvernightScheduleConfig {
            return OvernightScheduleConfig(
                enabled = false,
                windowStartHour = 23L,
                windowStartMinute = 0L,
                windowEndHour = 6L,
                windowEndMinute = 0L,
                minMediaAgeMonths = 3L,
                preset = BatchPreset.SMART_BALANCE,
                outputFormat = BatchOutputFormat.AUTO_OPTIMAL,
                maxFilesPerNight = 200L,
                minBatteryPercent = 20L,
            )
        }

        private fun parseTrigger(raw: String): BatchJobTrigger =
            runCatching { BatchJobTrigger.valueOf(raw) }.getOrDefault(BatchJobTrigger.MANUAL)

        private fun parsePreset(raw: String): BatchPreset =
            runCatching { BatchPreset.valueOf(raw) }.getOrDefault(BatchPreset.SMART_BALANCE)

        private fun parseOutputFormat(raw: String): BatchOutputFormat =
            runCatching { BatchOutputFormat.valueOf(raw) }.getOrDefault(BatchOutputFormat.AUTO_OPTIMAL)

        private fun parseJobStatus(raw: String): BatchJobStatus =
            runCatching { BatchJobStatus.valueOf(raw) }.getOrDefault(BatchJobStatus.QUEUED)

        private fun parseItemStatus(raw: String): BatchItemStatus =
            runCatching { BatchItemStatus.valueOf(raw) }.getOrDefault(BatchItemStatus.QUEUED)

        private fun parseErrorCode(raw: String): BatchErrorCode =
            runCatching { BatchErrorCode.valueOf(raw) }.getOrDefault(BatchErrorCode.NONE)

        private fun parseMediaType(raw: String): BatchMediaType =
            runCatching { BatchMediaType.valueOf(raw) }.getOrDefault(BatchMediaType.IMAGE)

        private fun parseSafetyNetTrashStatus(raw: String): SafetyNetTrashStatus =
            runCatching { SafetyNetTrashStatus.valueOf(raw) }.getOrDefault(SafetyNetTrashStatus.PENDING)
    }
}
