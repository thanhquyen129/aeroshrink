package com.tbapp.aeroshrink.engine.queue

import android.content.ContentResolver
import android.content.Context
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import com.tbapp.aeroshrink.bridge.BatchErrorCode
import com.tbapp.aeroshrink.bridge.BatchItemSnapshot
import com.tbapp.aeroshrink.bridge.BatchItemStatus
import com.tbapp.aeroshrink.bridge.BatchJobSnapshot
import com.tbapp.aeroshrink.bridge.BatchJobStatus
import com.tbapp.aeroshrink.bridge.BatchMediaType
import com.tbapp.aeroshrink.bridge.BatchThermalState
import com.tbapp.aeroshrink.bridge.CompressionErrorCode
import com.tbapp.aeroshrink.bridge.CompressionRequest
import com.tbapp.aeroshrink.bridge.CompressionResult
import com.tbapp.aeroshrink.bridge.CompressionStatus
import com.tbapp.aeroshrink.bridge.EnqueueBatchRequest
import com.tbapp.aeroshrink.bridge.GalleryUriProbe
import com.tbapp.aeroshrink.bridge.SafetyNetItemMapping
import com.tbapp.aeroshrink.bridge.SafetyNetRecord
import com.tbapp.aeroshrink.bridge.SafetyNetTrashStatus
import com.tbapp.aeroshrink.bridge.TrashOriginalsResult
import com.tbapp.aeroshrink.bridge.TrashOutcomeStatus
import com.tbapp.aeroshrink.engine.common.StorageFailureSignals
import com.tbapp.aeroshrink.engine.common.StorageGuard
import com.tbapp.aeroshrink.engine.image.PerceptualImageCompressor
import com.tbapp.aeroshrink.engine.image.ThermalThrottledException
import com.tbapp.aeroshrink.engine.video.HardwareVideoCompressor
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.cancel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.io.File
import java.io.FileOutputStream
import java.io.InputStream
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArraySet
import java.util.concurrent.atomic.AtomicBoolean

/**
 * True when MediaStore refused the location-original stream. The platform uses
 * [UnsupportedOperationException], not [SecurityException], for a missing
 * `ACCESS_MEDIA_LOCATION` grant.
 */
internal fun isOriginalMediaAccessDenied(error: Throwable): Boolean {
    if (error is SecurityException || error is UnsupportedOperationException) return true
    val message = error.message?.lowercase() ?: return false
    return message.contains("access_media_location") || message.contains("access original")
}

interface BatchQueueObserver {
    fun onJobSnapshotUpdated(snapshot: BatchJobSnapshot) {}
    fun onItemProgressUpdated(jobId: String, itemId: String, progress: Double, status: BatchItemStatus) {}
    fun onTrashConfirmationRequired(jobId: String, pendingCount: Long) {}
    fun onThermalPausedNotification(jobId: String, reason: String) {}
}

/**
 * Decoupled lifecycle hook implemented by the Android service layer so `engine/queue/`
 * never imports Android `Service` / `Activity` classes directly.
 */
interface BatchExecutionServiceHooks {
    fun onBatchStartedOrUpdated(snapshot: BatchJobSnapshot) {}
    fun onBatchStopped(jobId: String, finalStatus: BatchJobStatus) {}
    fun showThermalPausedNotification(jobId: String, reason: String) {}
    fun showMorningSummaryNotification(bytesSaved: Long, filesCommitted: Int) {}
}

data class ResolvedInputSource(
    val inputFile: File,
    val originalSizeBytes: Long,
    val isStagedCopy: Boolean,
)

sealed class InputResolutionOutcome {
    data class Ready(val source: ResolvedInputSource) : InputResolutionOutcome()
    data class Failed(val errorCode: BatchErrorCode, val message: String) : InputResolutionOutcome()
}

interface BatchInputSourceResolver {
    fun resolveAndPreflight(
        item: BatchItemRecord,
        stripPrivacyMetadata: Boolean,
        storageGuard: StorageGuard,
    ): InputResolutionOutcome
}

class AndroidBatchInputSourceResolver(
    context: Context,
) : BatchInputSourceResolver {
    private val appContext = context.applicationContext
    private val resolver: ContentResolver = appContext.contentResolver

    override fun resolveAndPreflight(
        item: BatchItemRecord,
        stripPrivacyMetadata: Boolean,
        storageGuard: StorageGuard,
    ): InputResolutionOutcome {
        val rawUri = item.sourceUri.trim()
        if (rawUri.isBlank()) {
            return InputResolutionOutcome.Failed(
                BatchErrorCode.CORRUPTED_INPUT,
                "Source URI is blank.",
            )
        }

        val parsed = runCatching { Uri.parse(rawUri) }.getOrNull()
        val isContentUri = parsed?.scheme == ContentResolver.SCHEME_CONTENT

        if (!isContentUri) {
            val filePath = if (parsed?.scheme == ContentResolver.SCHEME_FILE) {
                parsed.path ?: rawUri
            } else {
                rawUri
            }
            val directFile = File(filePath)
            if (!directFile.exists() || !directFile.isFile) {
                return InputResolutionOutcome.Failed(
                    BatchErrorCode.CORRUPTED_INPUT,
                    "Input file does not exist: $filePath",
                )
            }
            if (!directFile.canRead()) {
                return InputResolutionOutcome.Failed(
                    BatchErrorCode.PERMISSION_DENIED,
                    "Permission denied reading file: $filePath",
                )
            }
            val size = directFile.length()
            if (size <= 0L) {
                return InputResolutionOutcome.Failed(
                    BatchErrorCode.CORRUPTED_INPUT,
                    "Input file is empty (0 bytes).",
                )
            }
            val preflight = storageGuard.checkPreflight(size)
            if (!preflight.hasEnoughSpace) {
                return InputResolutionOutcome.Failed(
                    BatchErrorCode.INSUFFICIENT_STORAGE,
                    "Insufficient storage: need > ${preflight.requiredBytes} bytes, available ${preflight.availableBytes} bytes.",
                )
            }
            return InputResolutionOutcome.Ready(
                ResolvedInputSource(
                    inputFile = directFile,
                    originalSizeBytes = size,
                    isStagedCopy = false,
                ),
            )
        }

        // Content URI path: resolve size, enforce 2.5x preflight (stage copy + compressed output),
        // and honor ACCESS_MEDIA_LOCATION via MediaStore.setRequireOriginal when preserving GPS.
        val targetUri = parsed!!
        val originalSize = resolveContentUriSize(targetUri, item.originalSizeBytes)
        if (originalSize <= 0L) {
            return InputResolutionOutcome.Failed(
                BatchErrorCode.CORRUPTED_INPUT,
                "Unable to determine non-zero size for content URI: $rawUri",
            )
        }

        // 2.5x preflight check: checkPreflight(x) checks > 1.5x, so check 2.5x safely via StorageGuard.
        if (!hasEnoughSpaceForStagedCopy(storageGuard, originalSize)) {
            return InputResolutionOutcome.Failed(
                BatchErrorCode.INSUFFICIENT_STORAGE,
                "Insufficient storage for staged content copy (need > 2.5x of $originalSize bytes).",
            )
        }

        val extension = inferExtension(item.displayName, item.mediaType)
        val stagedFile = try {
            storageGuard.createTempOutputFile(item.itemId, extension)
        } catch (t: Throwable) {
            return InputResolutionOutcome.Failed(
                BatchErrorCode.UNKNOWN,
                "Unable to create staging file: ${t.message}",
            )
        }

        val uriForRead = if (!stripPrivacyMetadata &&
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
            AndroidGalleryCommitter.isMediaStoreUri(targetUri)
        ) {
            runCatching { MediaStore.setRequireOriginal(targetUri) }.getOrDefault(targetUri)
        } else {
            targetUri
        }

        return try {
            val inputStream = openContentStream(uriForRead, targetUri) ?: run {
                runCatching { stagedFile.delete() }
                return InputResolutionOutcome.Failed(
                    BatchErrorCode.PERMISSION_DENIED,
                    "Unable to open input stream for $rawUri",
                )
            }

            val copiedBytes = inputStream.use { input ->
                FileOutputStream(stagedFile).use { output ->
                    AndroidGalleryCommitter.copyStream64K(input, output)
                }
            }
            if (copiedBytes <= 0L) {
                runCatching { stagedFile.delete() }
                return InputResolutionOutcome.Failed(
                    BatchErrorCode.CORRUPTED_INPUT,
                    "Staged content URI produced 0 bytes: $rawUri",
                )
            }
            InputResolutionOutcome.Ready(
                ResolvedInputSource(
                    inputFile = stagedFile,
                    originalSizeBytes = copiedBytes,
                    isStagedCopy = true,
                ),
            )
        } catch (sec: SecurityException) {
            runCatching { stagedFile.delete() }
            InputResolutionOutcome.Failed(
                BatchErrorCode.PERMISSION_DENIED,
                sec.message ?: "Permission denied reading content URI.",
            )
        } catch (t: Throwable) {
            runCatching { stagedFile.delete() }
            InputResolutionOutcome.Failed(
                BatchErrorCode.UNKNOWN,
                t.message ?: "Failed to stage content URI.",
            )
        }
    }

    /**
     * Opens [preferred], which may be [MediaStore.setRequireOriginal]. Android throws
     * [UnsupportedOperationException] (not [SecurityException]) when
     * `ACCESS_MEDIA_LOCATION` is not granted. Library mode then reads the standard
     * MediaStore stream so the shrink still runs.
     */
    private fun openContentStream(preferred: Uri, plain: Uri): InputStream? {
        if (preferred != plain) {
            try {
                return resolver.openInputStream(preferred)
            } catch (error: Throwable) {
                if (!isOriginalMediaAccessDenied(error)) throw error
            }
        }
        return resolver.openInputStream(plain)
    }

    private fun resolveContentUriSize(uri: Uri, fallbackSize: Long): Long {
        val queried = runCatching {
            resolver.openAssetFileDescriptor(uri, "r")?.use { afd ->
                if (afd.length > 0L) afd.length else null
            }
        }.getOrNull()
        if (queried != null && queried > 0L) return queried
        return fallbackSize.coerceAtLeast(0L)
    }

    private fun hasEnoughSpaceForStagedCopy(storageGuard: StorageGuard, originalSize: Long): Boolean {
        // 1.5x of (originalSize * 5 / 3) approximates 2.5x safely without overflow.
        val scaledInput = if (originalSize > Long.MAX_VALUE / 5L) {
            Long.MAX_VALUE
        } else {
            (originalSize * 5L) / 3L + 1L
        }
        return storageGuard.checkPreflight(scaledInput).hasEnoughSpace
    }

    private fun inferExtension(displayName: String, mediaType: BatchMediaType): String {
        val ext = displayName.substringAfterLast('.', "").lowercase(Locale.US)
        if (ext.isNotBlank() && ext.length <= 8 && ext.all { it.isLetterOrDigit() }) {
            return ext
        }
        return if (mediaType == BatchMediaType.VIDEO) "mp4" else "jpg"
    }
}

/**
 * Abstraction over Phase 1 compressors for clean dependency injection in tests while
 * invoking real [PerceptualImageCompressor] and [HardwareVideoCompressor] in production.
 */
interface BatchMediaCompressor {
    fun compressImage(
        request: CompressionRequest,
        originalSizeBytes: Long,
        isCancelled: () -> Boolean,
        onProgress: (Double) -> Unit,
    ): CompressionResult

    suspend fun compressVideo(
        request: CompressionRequest,
        originalSizeBytes: Long,
        isCancelled: () -> Boolean,
        onProgress: (Double) -> Unit,
    ): CompressionResult

    fun cancelVideo(taskId: String)
}

class Phase1BatchMediaCompressor(
    private val imageCompressor: PerceptualImageCompressor,
    private val videoCompressor: HardwareVideoCompressor,
) : BatchMediaCompressor {
    override fun compressImage(
        request: CompressionRequest,
        originalSizeBytes: Long,
        isCancelled: () -> Boolean,
        onProgress: (Double) -> Unit,
    ): CompressionResult {
        return imageCompressor.compress(
            request = request,
            originalSizeBytes = originalSizeBytes,
            isCancelled = isCancelled,
            onProgress = onProgress,
        )
    }

    override suspend fun compressVideo(
        request: CompressionRequest,
        originalSizeBytes: Long,
        isCancelled: () -> Boolean,
        onProgress: (Double) -> Unit,
    ): CompressionResult {
        return videoCompressor.compress(
            request = request,
            originalSizeBytes = originalSizeBytes,
            isCancelled = isCancelled,
            onProgress = onProgress,
        )
    }

    override fun cancelVideo(taskId: String) {
        videoCompressor.cancel(taskId)
    }
}

/**
 * Process-scoped persistent batch execution engine orchestrating:
 * - SQLite durability & startup crash recovery (`RUNNING -> QUEUED`, poison-pill `>= 3`, orphan temp sweep)
 * - Strict mutual-exclusion concurrency (`1 video` OR `<= effectiveImageLimit` images)
 * - Progressive cancellable thermal throttling (`5s -> 15s -> THERMAL_PAUSED`, `CRITICAL` immediate)
 * - Mid-batch disk-full graceful pause with 0 leaked temp files
 * - Step 3 atomic gallery commit & Step 4 user-confirmed OS Trash API
 */
class BatchQueueCoordinator(
    private val database: BatchQueueDatabase,
    private val storageGuard: StorageGuard,
    private val thermalController: BatchThermalController,
    private val slotController: BatchSlotController,
    private val mediaCompressor: BatchMediaCompressor,
    private val galleryCommitter: AndroidGalleryCommitter,
    private val inputResolver: BatchInputSourceResolver,
    private val serviceHooks: BatchExecutionServiceHooks = object : BatchExecutionServiceHooks {},
    private val backgroundDispatcher: CoroutineDispatcher = Dispatchers.IO,
    private val clockMillis: () -> Long = { System.currentTimeMillis() },
) {
    private enum class StopIntent {
        NONE,
        USER_PAUSE,
        THERMAL_PAUSE,
        STORAGE_PAUSE,
        SYSTEM_PAUSE,
        CANCEL,
    }

    private class ActiveJobHandle(
        val jobId: String,
        @Volatile var stopIntent: StopIntent = StopIntent.NONE,
        @Volatile var stopReason: String? = null,
        @Volatile var externalContinuePredicate: () -> Boolean = { true },
    ) {
        @Volatile
        var runnerJob: Job? = null
        val activeItemIds = ConcurrentHashMap.newKeySet<String>()
    }

    private val scope = CoroutineScope(SupervisorJob() + backgroundDispatcher)
    private val controlMutex = Mutex()
    private val activeHandles = ConcurrentHashMap<String, ActiveJobHandle>()
    private val activeItemProgress = ConcurrentHashMap<String, Double>()
    private val observers = CopyOnWriteArraySet<BatchQueueObserver>()
    private val disposed = AtomicBoolean(false)

    fun addObserver(observer: BatchQueueObserver) {
        observers.add(observer)
    }

    fun removeObserver(observer: BatchQueueObserver) {
        observers.remove(observer)
    }

    fun enqueueBatch(
        request: EnqueueBatchRequest,
        startImmediately: Boolean = true,
        externalContinuePredicate: () -> Boolean = { true },
    ): BatchJobSnapshot {
        val snapshot = database.insertBatchJob(request, clockMillis())
        emitSnapshot(snapshot)
        if (startImmediately && request.items.isNotEmpty()) {
            startOrResumeJobAsync(request.jobId, externalContinuePredicate)
        }
        return snapshot
    }

    fun getJobSnapshot(jobId: String): BatchJobSnapshot? {
        return database.getJobSnapshot(
            jobId = jobId,
            thermalState = thermalController.currentThermalState(),
            cooldownRemainingSec = thermalController.cooldownSecondsRemaining(),
        )
    }

    fun listActiveAndRecentJobs(limit: Int): List<BatchJobSnapshot> {
        return database.listActiveAndRecentJobs(
            limit = limit,
            thermalState = thermalController.currentThermalState(),
            cooldownRemainingSec = thermalController.cooldownSecondsRemaining(),
        )
    }

    fun listJobItems(jobId: String): List<BatchItemSnapshot> {
        return database.listJobItems(jobId, activeItemProgress.toMap())
    }

    fun listSafetyNetHistory(limit: Int): List<SafetyNetRecord> {
        return database.listSafetyNetHistory(limit)
    }

    fun listSafetyNetMappings(jobId: String): List<SafetyNetItemMapping> {
        return database.listSafetyNetMappings(jobId)
    }

    /**
     * Startup crash recovery:
     * 1. Atomically transitions interrupted `RUNNING` items -> `QUEUED` (incrementing `attempt_count`,
     *    quarantining poison-pills at `>= 3` to `FAILED(CORRUPTED_INPUT)`).
     * 2. Deletes scratch directories & temp files for every interrupted item.
     * 3. Sweeps orphaned temp files older than 24h outside active tasks.
     * 4. Optionally resumes recovered resumable jobs.
     */
    suspend fun recoverOnStartup(autoResume: Boolean = true): List<BatchJobSnapshot> {
        val report = database.recoverInterruptedJobsOnStartup(clockMillis())

        for (itemId in report.interruptedItemIds) {
            runCatching { storageGuard.cleanupTaskFiles(itemId) }
        }
        for (tempPath in report.interruptedTempPaths) {
            runCatching {
                val f = File(tempPath)
                if (f.exists()) f.delete()
            }
        }

        val activeTaskIds = activeHandles.values.flatMap { it.activeItemIds }.toSet()
        runCatching {
            storageGuard.sweepOrphanedTempFiles(activeTaskIds = activeTaskIds)
        }

        val snapshots = report.resumableJobIds.mapNotNull { jobId ->
            if (autoResume) {
                startOrResumeJobAsync(jobId)
            }
            getJobSnapshot(jobId)
        }
        snapshots.forEach { emitSnapshot(it) }
        return snapshots
    }

    fun startOrResumeJobAsync(
        jobId: String,
        externalContinuePredicate: () -> Boolean = { true },
    ): Job? {
        if (disposed.get()) return null
        val jobRecord = database.getJobRecord(jobId) ?: return null
        if (jobRecord.status == BatchJobStatus.COMPLETED ||
            jobRecord.status == BatchJobStatus.CANCELLED ||
            jobRecord.status == BatchJobStatus.AWAITING_TRASH
        ) {
            return null
        }

        val existing = activeHandles[jobId]
        if (existing != null && existing.runnerJob?.isActive == true) {
            existing.externalContinuePredicate = externalContinuePredicate
            return existing.runnerJob
        }

        val handle = ActiveJobHandle(
            jobId = jobId,
            externalContinuePredicate = externalContinuePredicate,
        )
        activeHandles[jobId] = handle
        val runner = scope.launch {
            runJobLoop(handle)
        }
        handle.runnerJob = runner
        return runner
    }

    /**
     * Runs [jobId] to completion/pause in the caller's coroutine (ideal for WorkManager
     * `OvernightShrinkWorker` and deterministic unit tests).
     */
    suspend fun runJobUntilIdle(
        jobId: String,
        externalContinuePredicate: () -> Boolean = { true },
    ): BatchJobSnapshot? {
        val runner = startOrResumeJobAsync(jobId, externalContinuePredicate)
        runner?.join()
        return getJobSnapshot(jobId)
    }

    suspend fun pauseJob(jobId: String, reason: String? = null) {
        pauseJobInternal(
            jobId = jobId,
            intent = StopIntent.USER_PAUSE,
            pausedStatus = BatchJobStatus.PAUSED,
            reason = reason,
        )
    }

    suspend fun resumeJob(jobId: String) {
        val record = database.getJobRecord(jobId) ?: return
        if (record.status == BatchJobStatus.PAUSED ||
            record.status == BatchJobStatus.THERMAL_PAUSED ||
            record.status == BatchJobStatus.QUEUED
        ) {
            thermalController.resetEscalation()
            database.updateJobStatus(jobId, BatchJobStatus.QUEUED, nowMs = clockMillis())
            getJobSnapshot(jobId)?.let { emitSnapshot(it) }
            startOrResumeJobAsync(jobId)
        }
    }

    suspend fun cancelJob(jobId: String) {
        val handle = activeHandles[jobId]
        if (handle != null) {
            handle.stopIntent = StopIntent.CANCEL
            handle.stopReason = "Cancelled by user."
            for (activeItemId in handle.activeItemIds) {
                mediaCompressor.cancelVideo(activeItemId)
            }
            handle.runnerJob?.cancel(CancellationException("Batch job cancelled by user."))
            handle.runnerJob?.join()
        }

        val cancelledItemIds = database.cancelJob(jobId, clockMillis())
        for (itemId in cancelledItemIds) {
            activeItemProgress.remove(itemId)
            runCatching { storageGuard.cleanupTaskFiles(itemId) }
        }
        activeHandles.remove(jobId)

        val snapshot = getJobSnapshot(jobId)
        if (snapshot != null) {
            emitSnapshot(snapshot)
            serviceHooks.onBatchStopped(jobId, snapshot.status)
        }
    }

    /**
     * Graceful pause triggered by Android 15 `Service.onTimeout()` or WorkManager `isStopped`.
     * Transitions all `RUNNING` items back to `QUEUED` WITHOUT incrementing `attempt_count`,
     * cleans temp files, and persists `PAUSED` to SQLite.
     */
    suspend fun pauseActiveJobsForSystemLimit(reason: String) {
        val activeJobIds = activeHandles.keys.toList()
        for (jobId in activeJobIds) {
            pauseJobInternal(
                jobId = jobId,
                intent = StopIntent.SYSTEM_PAUSE,
                pausedStatus = BatchJobStatus.PAUSED,
                reason = reason,
            )
        }
    }

    fun probeGalleryUris(uris: List<String>): List<GalleryUriProbe> {
        if (uris.isEmpty()) return emptyList()
        return uris.take(500).map { uri ->
            val size = galleryCommitter.visibleByteCount(uri)
            GalleryUriProbe(
                uri = uri,
                exists = size > 0L,
                sizeBytes = size,
            )
        }
    }

    suspend fun requestTrashOriginals(jobId: String): TrashOriginalsResult {
        val untrashed = database.listUntrashedSafetyNetMappings(jobId)
        return commitTrash(jobId, untrashed, siblingCount = untrashed.size)
    }

    suspend fun requestTrashUris(jobId: String, originalUris: List<String>): TrashOriginalsResult {
        val untrashed = database.listUntrashedSafetyNetMappings(jobId)
        val selected = GalleryTrashSelection.select(
            mappings = untrashed,
            requestedOriginalUris = originalUris.toSet(),
            liveSourceUris = database.loadLiveBatchSourceUris(),
            visibleBytes = galleryCommitter::visibleByteCount,
        )
        if (selected.isEmpty()) {
            return TrashOriginalsResult(
                jobId = jobId,
                status = TrashOutcomeStatus.NOTHING_TO_TRASH,
                requestedCount = 0L,
                trashedCount = 0L,
                skippedNonGalleryCount = 0L,
                bytesMarkedForTrash = 0L,
                trashExpiresAtEpochMs = 0L,
                message = "No selected originals are still safe to move to Trash.",
            )
        }
        return commitTrash(jobId, selected, siblingCount = untrashed.size)
    }

    private suspend fun commitTrash(
        jobId: String,
        mappings: List<SafetyNetItemMapping>,
        siblingCount: Int,
    ): TrashOriginalsResult {
        val execution = galleryCommitter.trashOriginals(jobId, mappings)
        val status = if (
            execution.safetyNetTrashStatus == SafetyNetTrashStatus.TRASHED &&
            mappings.size < siblingCount
        ) {
            SafetyNetTrashStatus.PARTIAL
        } else {
            execution.safetyNetTrashStatus
        }
        if (execution.trashedMappingIds.isNotEmpty() ||
            execution.result.status != TrashOutcomeStatus.NOTHING_TO_TRASH
        ) {
            database.recordTrashOutcome(
                jobId = jobId,
                trashedMappingIds = execution.trashedMappingIds,
                trashStatus = status,
                trashedAtMs = execution.trashedAtEpochMs,
                trashExpiresAtMs = execution.result.trashExpiresAtEpochMs,
                nowMs = clockMillis(),
            )
        }
        getJobSnapshot(jobId)?.let { emitSnapshot(it) }
        return execution.result
    }

    fun dispose() {
        if (disposed.compareAndSet(false, true)) {
            for (handle in activeHandles.values) {
                handle.stopIntent = StopIntent.SYSTEM_PAUSE
                for (itemId in handle.activeItemIds) {
                    mediaCompressor.cancelVideo(itemId)
                }
            }
            scope.cancel()
            activeHandles.clear()
            activeItemProgress.clear()
            observers.clear()
        }
    }

    private suspend fun pauseJobInternal(
        jobId: String,
        intent: StopIntent,
        pausedStatus: BatchJobStatus,
        reason: String?,
    ) {
        val handle = activeHandles[jobId]
        if (handle != null) {
            handle.stopIntent = intent
            handle.stopReason = reason
            for (activeItemId in handle.activeItemIds) {
                mediaCompressor.cancelVideo(activeItemId)
            }
            handle.runnerJob?.cancel(CancellationException(reason ?: "Batch job paused."))
            handle.runnerJob?.join()
        }

        val requeuedItemIds = database.pauseJobControlled(
            jobId = jobId,
            pausedStatus = pausedStatus,
            lastErrorMessage = reason,
            nowMs = clockMillis(),
        )
        for (itemId in requeuedItemIds) {
            activeItemProgress.remove(itemId)
            runCatching { storageGuard.cleanupTaskFiles(itemId) }
        }
        activeHandles.remove(jobId)

        val snapshot = getJobSnapshot(jobId)
        if (snapshot != null) {
            emitSnapshot(snapshot)
            serviceHooks.onBatchStopped(jobId, snapshot.status)
        }
    }

    private suspend fun runJobLoop(handle: ActiveJobHandle) {
        val jobId = handle.jobId
        try {
            val jobRecord = database.getJobRecord(jobId) ?: return
            database.updateJobStatus(jobId, BatchJobStatus.RUNNING, nowMs = clockMillis())
            getJobSnapshot(jobId)?.let { snapshot ->
                emitSnapshot(snapshot)
                serviceHooks.onBatchStartedOrUpdated(snapshot)
            }

            while (!disposed.get() && handle.stopIntent == StopIntent.NONE) {
                if (!handle.externalContinuePredicate()) {
                    handle.stopIntent = StopIntent.SYSTEM_PAUSE
                    handle.stopReason = "Background execution window or constraint ended."
                    break
                }

                // 1. Evaluate Thermal Gate (handles cancellable 5s -> 15s -> THERMAL_PAUSED & CRITICAL).
                val decision = try {
                    thermalController.evaluateBeforeDispatch(
                        isCancelled = { disposed.get() || handle.stopIntent != StopIntent.NONE || !handle.externalContinuePredicate() },
                        onCooldownChanged = { _, _ ->
                            getJobSnapshot(jobId)?.let { emitSnapshot(it) }
                        },
                    )
                } catch (_: CancellationException) {
                    if (handle.stopIntent == StopIntent.NONE) {
                        handle.stopIntent = StopIntent.SYSTEM_PAUSE
                    }
                    break
                }

                when (decision) {
                    is ThermalGateDecision.PauseThermal -> {
                        handle.stopIntent = StopIntent.THERMAL_PAUSE
                        handle.stopReason = decision.reason
                        val requeued = database.pauseJobControlled(
                            jobId = jobId,
                            pausedStatus = BatchJobStatus.THERMAL_PAUSED,
                            lastErrorMessage = decision.reason,
                            nowMs = clockMillis(),
                        )
                        requeued.forEach { runCatching { storageGuard.cleanupTaskFiles(it) } }
                        getJobSnapshot(jobId)?.let { snapshot ->
                            emitSnapshot(snapshot)
                            serviceHooks.onBatchStopped(jobId, snapshot.status)
                        }
                        serviceHooks.showThermalPausedNotification(jobId, decision.reason)
                        observers.forEach { runCatching { it.onThermalPausedNotification(jobId, decision.reason) } }
                        return
                    }
                    is ThermalGateDecision.Proceed -> {
                        val effectiveImageLimit = decision.effectiveImageLimit.coerceAtLeast(1)
                        val queued = database.listQueuedItems(jobId, limit = effectiveImageLimit)
                        if (queued.isEmpty()) {
                            break
                        }

                        val head = queued.first()
                        if (head.mediaType == BatchMediaType.VIDEO) {
                            // Strict mutual exclusion: execute 1 video alone (0 images).
                            if (database.claimItemForRunning(head.itemId, clockMillis())) {
                                processSingleItem(handle, jobRecord, head, effectiveImageLimit)
                            }
                        } else {
                            // Collect contiguous leading non-video items up to effectiveImageLimit (preserving sort_order).
                            val imageWave = mutableListOf<BatchItemRecord>()
                            for (candidate in queued) {
                                if (candidate.mediaType == BatchMediaType.VIDEO) break
                                if (imageWave.size >= effectiveImageLimit) break
                                if (database.claimItemForRunning(candidate.itemId, clockMillis())) {
                                    imageWave.add(candidate)
                                }
                            }
                            if (imageWave.isEmpty()) {
                                continue
                            }
                            if (imageWave.size == 1) {
                                processSingleItem(handle, jobRecord, imageWave.first(), effectiveImageLimit)
                            } else {
                                coroutineScope {
                                    imageWave.map { imgItem ->
                                        async {
                                            processSingleItem(handle, jobRecord, imgItem, effectiveImageLimit)
                                        }
                                    }.awaitAll()
                                }
                            }
                        }
                    }
                }
            }

            // Controlled stop handling (pause / storage pause / external stop)
            if (handle.stopIntent == StopIntent.USER_PAUSE ||
                handle.stopIntent == StopIntent.STORAGE_PAUSE ||
                handle.stopIntent == StopIntent.SYSTEM_PAUSE
            ) {
                val requeued = database.pauseJobControlled(
                    jobId = jobId,
                    pausedStatus = BatchJobStatus.PAUSED,
                    lastErrorMessage = handle.stopReason,
                    nowMs = clockMillis(),
                )
                requeued.forEach {
                    activeItemProgress.remove(it)
                    runCatching { storageGuard.cleanupTaskFiles(it) }
                }
                getJobSnapshot(jobId)?.let { snapshot ->
                    emitSnapshot(snapshot)
                    serviceHooks.onBatchStopped(jobId, snapshot.status)
                }
                return
            }

            if (handle.stopIntent == StopIntent.THERMAL_PAUSE) {
                val requeued = database.pauseJobControlled(
                    jobId = jobId,
                    pausedStatus = BatchJobStatus.THERMAL_PAUSED,
                    lastErrorMessage = handle.stopReason,
                    nowMs = clockMillis(),
                )
                requeued.forEach {
                    activeItemProgress.remove(it)
                    runCatching { storageGuard.cleanupTaskFiles(it) }
                }
                getJobSnapshot(jobId)?.let { snapshot ->
                    emitSnapshot(snapshot)
                    serviceHooks.onBatchStopped(jobId, snapshot.status)
                }
                serviceHooks.showThermalPausedNotification(
                    jobId,
                    handle.stopReason ?: "AeroShrink paused due to device heat — progress saved safely.",
                )
                return
            }

            if (handle.stopIntent == StopIntent.CANCEL) {
                return
            }

            // Job drained naturally -> finalize status (AWAITING_TRASH / COMPLETED / FAILED).
            val finalStatus = database.finalizeJobIfDrained(jobId, clockMillis())
            val finalSnapshot = getJobSnapshot(jobId)
            if (finalSnapshot != null) {
                emitSnapshot(finalSnapshot)
                serviceHooks.onBatchStopped(jobId, finalStatus)
                if (finalStatus == BatchJobStatus.AWAITING_TRASH && finalSnapshot.pendingTrashCount > 0L) {
                    observers.forEach { obs ->
                        runCatching {
                            obs.onTrashConfirmationRequired(jobId, finalSnapshot.pendingTrashCount)
                        }
                    }
                }
            }
        } catch (_: CancellationException) {
            // Coroutine was cancelled by pauseJob / cancelJob / system timeout; caller updates DB cleanly.
            if (handle.stopIntent == StopIntent.NONE) {
                val requeued = database.pauseJobControlled(
                    jobId = jobId,
                    pausedStatus = BatchJobStatus.PAUSED,
                    lastErrorMessage = "Batch execution interrupted.",
                    nowMs = clockMillis(),
                )
                requeued.forEach {
                    activeItemProgress.remove(it)
                    runCatching { storageGuard.cleanupTaskFiles(it) }
                }
            }
        } finally {
            activeHandles.remove(jobId, handle)
        }
    }

    private suspend fun processSingleItem(
        handle: ActiveJobHandle,
        jobRecord: BatchJobRecord,
        item: BatchItemRecord,
        effectiveImageLimit: Int,
    ) {
        val jobId = jobRecord.jobId
        handle.activeItemIds.add(item.itemId)
        activeItemProgress[item.itemId] = 0.0
        emitItemProgress(jobId, item.itemId, 0.0, BatchItemStatus.RUNNING)

        val isItemCancelled: () -> Boolean = {
            disposed.get() ||
                handle.stopIntent != StopIntent.NONE ||
                !handle.externalContinuePredicate()
        }

        var keepTaskDir = false
        var stagedCopyFile: File? = null

        try {
            if (isItemCancelled()) {
                handleControlledItemInterruption(handle, jobId, item.itemId)
                return
            }

            // Step 1: Preflight & Input Resolution
            val resolved = inputResolver.resolveAndPreflight(
                item = item,
                stripPrivacyMetadata = jobRecord.stripPrivacyMetadata,
                storageGuard = storageGuard,
            )

            val inputSource = when (resolved) {
                is InputResolutionOutcome.Failed -> {
                    if (resolved.errorCode == BatchErrorCode.INSUFFICIENT_STORAGE) {
                        database.markItemFailed(
                            jobId = jobId,
                            itemId = item.itemId,
                            errorCode = BatchErrorCode.INSUFFICIENT_STORAGE,
                            errorMessage = resolved.message,
                            incrementAttempt = false,
                            nowMs = clockMillis(),
                        )
                        handle.stopIntent = StopIntent.STORAGE_PAUSE
                        handle.stopReason = resolved.message
                        emitItemProgress(jobId, item.itemId, 0.0, BatchItemStatus.FAILED)
                        emitSnapshotAndNotifyService(jobId)
                        return
                    }
                    database.markItemFailed(
                        jobId = jobId,
                        itemId = item.itemId,
                        errorCode = resolved.errorCode,
                        errorMessage = resolved.message,
                        incrementAttempt = false,
                        nowMs = clockMillis(),
                    )
                    emitItemProgress(jobId, item.itemId, 0.0, BatchItemStatus.FAILED)
                    emitSnapshotAndNotifyService(jobId)
                    return
                }
                is InputResolutionOutcome.Ready -> resolved.source
            }
            if (inputSource.isStagedCopy) {
                stagedCopyFile = inputSource.inputFile
            }

            val compressionRequest = CompressionRequest(
                taskId = item.itemId,
                inputPath = inputSource.inputFile.absolutePath,
                mediaType = BatchContractMapper.toMediaType(item.mediaType),
                preset = BatchContractMapper.toCompressionPreset(jobRecord.preset),
                outputFormat = BatchContractMapper.toOutputFormat(jobRecord.outputFormat),
                stripPrivacyMetadata = jobRecord.stripPrivacyMetadata,
                targetSizeBytes = item.targetSizeBytes,
                maxDimensionPx = item.maxDimensionPx,
                muteAudio = item.muteAudio,
            )

            // Step 2: Compress under strict mutual-exclusion slot lock
            val result: CompressionResult = if (item.mediaType == BatchMediaType.VIDEO) {
                slotController.withVideoSlot(
                    taskId = item.itemId,
                    isCancelled = isItemCancelled,
                ) {
                    mediaCompressor.compressVideo(
                        request = compressionRequest,
                        originalSizeBytes = inputSource.originalSizeBytes,
                        isCancelled = isItemCancelled,
                        onProgress = { fraction ->
                            val clamped = fraction.coerceIn(0.0, 0.95)
                            activeItemProgress[item.itemId] = clamped
                            emitItemProgress(jobId, item.itemId, clamped, BatchItemStatus.RUNNING)
                        },
                    )
                }
            } else {
                slotController.withImageSlot(
                    effectiveImageLimitProvider = {
                        thermalController.effectiveImageLimit().coerceAtMost(effectiveImageLimit)
                    },
                    isCancelled = isItemCancelled,
                ) {
                    mediaCompressor.compressImage(
                        request = compressionRequest,
                        originalSizeBytes = inputSource.originalSizeBytes,
                        isCancelled = isItemCancelled,
                        onProgress = { fraction ->
                            val clamped = fraction.coerceIn(0.0, 0.95)
                            activeItemProgress[item.itemId] = clamped
                            emitItemProgress(jobId, item.itemId, clamped, BatchItemStatus.RUNNING)
                        },
                    )
                }
            }

            when (result.status) {
                CompressionStatus.SKIPPED_NO_GAIN -> {
                    database.markItemSkippedNoGain(
                        jobId = jobId,
                        itemId = item.itemId,
                        reason = result.errorMessage,
                        nowMs = clockMillis(),
                    )
                    emitItemProgress(jobId, item.itemId, 1.0, BatchItemStatus.SKIPPED_NO_GAIN)
                    emitSnapshotAndNotifyService(jobId)
                }
                CompressionStatus.CANCELLED -> {
                    handleControlledItemInterruption(handle, jobId, item.itemId)
                }
                CompressionStatus.THERMAL_PAUSED -> {
                    // Controlled thermal interruption: NEVER increment attempt_count!
                    database.requeueItemWithoutAttemptIncrement(item.itemId, clockMillis())
                    emitItemProgress(jobId, item.itemId, 0.0, BatchItemStatus.QUEUED)
                    emitSnapshotAndNotifyService(jobId)
                }
                CompressionStatus.FAILED -> {
                    val mappedError = BatchContractMapper.toBatchErrorCode(result.errorCode)
                    if (mappedError == BatchErrorCode.INSUFFICIENT_STORAGE) {
                        database.markItemFailed(
                            jobId = jobId,
                            itemId = item.itemId,
                            errorCode = BatchErrorCode.INSUFFICIENT_STORAGE,
                            errorMessage = result.errorMessage,
                            incrementAttempt = false,
                            nowMs = clockMillis(),
                        )
                        handle.stopIntent = StopIntent.STORAGE_PAUSE
                        handle.stopReason = result.errorMessage ?: "Insufficient storage space."
                    } else {
                        val isUnexpectedRuntimeFailure = mappedError == BatchErrorCode.UNKNOWN
                        database.markItemFailed(
                            jobId = jobId,
                            itemId = item.itemId,
                            errorCode = mappedError,
                            errorMessage = result.errorMessage,
                            incrementAttempt = isUnexpectedRuntimeFailure,
                            nowMs = clockMillis(),
                        )
                    }
                    emitItemProgress(jobId, item.itemId, 0.0, BatchItemStatus.FAILED)
                    emitSnapshotAndNotifyService(jobId)
                }
                CompressionStatus.SUCCESS -> {
                    val outputPath = result.outputTempPath
                    if (outputPath.isNullOrBlank()) {
                        database.markItemFailed(
                            jobId = jobId,
                            itemId = item.itemId,
                            errorCode = BatchErrorCode.OUTPUT_VALIDATION_FAILED,
                            errorMessage = "Compression returned SUCCESS with null outputTempPath.",
                            incrementAttempt = false,
                            nowMs = clockMillis(),
                        )
                        emitItemProgress(jobId, item.itemId, 0.0, BatchItemStatus.FAILED)
                        emitSnapshotAndNotifyService(jobId)
                        return
                    }

                    database.updateItemTempOutputPath(item.itemId, outputPath, clockMillis())

                    if (isItemCancelled()) {
                        handleControlledItemInterruption(handle, jobId, item.itemId)
                        return
                    }

                    val outputFile = File(outputPath)
                    if (jobRecord.autoCommitToGallery) {
                        val copyPreflight = storageGuard.checkPreflight(outputFile.length().coerceAtLeast(1L))
                        if (!copyPreflight.hasEnoughSpace) {
                            val message = "Insufficient storage before gallery copy: need > ${copyPreflight.requiredBytes} bytes, available ${copyPreflight.availableBytes} bytes."
                            database.markItemFailed(
                                jobId = jobId,
                                itemId = item.itemId,
                                errorCode = BatchErrorCode.INSUFFICIENT_STORAGE,
                                errorMessage = message,
                                incrementAttempt = false,
                                nowMs = clockMillis(),
                            )
                            handle.stopIntent = StopIntent.STORAGE_PAUSE
                            handle.stopReason = message
                            emitItemProgress(jobId, item.itemId, 0.0, BatchItemStatus.FAILED)
                            emitSnapshotAndNotifyService(jobId)
                            return
                        }
                        // Step 3: Atomic Safe Gallery Commit
                        val commitOutcome = galleryCommitter.commitCompressedMedia(
                            GalleryCommitRequest(
                                sourceUri = item.sourceUri,
                                fallbackDisplayName = item.displayName,
                                fallbackAlbumName = item.albumName,
                                fallbackCreationTimeMs = item.creationTimeMs,
                                mediaType = item.mediaType,
                                compressedTempFile = outputFile,
                                outputMimeType = result.outputMimeType,
                                stripPrivacyMetadata = jobRecord.stripPrivacyMetadata,
                            ),
                        )
                        if (!commitOutcome.success || commitOutcome.committedUri.isNullOrBlank()) {
                            val message = commitOutcome.errorMessage ?: "Gallery commit failed."
                            val commitCode = if (commitOutcome.insufficientStorage) {
                                BatchErrorCode.INSUFFICIENT_STORAGE
                            } else {
                                StorageFailureSignals.batchCodeForCommit(message)
                            }
                            if (commitCode == BatchErrorCode.INSUFFICIENT_STORAGE) {
                                handle.stopIntent = StopIntent.STORAGE_PAUSE
                                handle.stopReason = message
                            }
                            database.markItemFailed(
                                jobId = jobId,
                                itemId = item.itemId,
                                errorCode = commitCode,
                                errorMessage = message,
                                incrementAttempt = false,
                                nowMs = clockMillis(),
                            )
                            emitItemProgress(jobId, item.itemId, 0.0, BatchItemStatus.FAILED)
                            emitSnapshotAndNotifyService(jobId)
                            return
                        }

                        database.commitItemAtomically(
                            jobId = jobId,
                            itemId = item.itemId,
                            originalUri = item.sourceUri,
                            committedUri = commitOutcome.committedUri,
                            displayName = commitOutcome.displayName ?: item.displayName,
                            originalSizeBytes = inputSource.originalSizeBytes,
                            compressedSizeBytes = result.compressedSizeBytes.coerceAtLeast(outputFile.length()),
                            nowMs = clockMillis(),
                        )
                    } else {
                        val committed = database.commitItemAtomically(
                            jobId = jobId,
                            itemId = item.itemId,
                            originalUri = item.sourceUri,
                            committedUri = outputFile.absolutePath,
                            displayName = item.displayName,
                            originalSizeBytes = inputSource.originalSizeBytes,
                            compressedSizeBytes = result.compressedSizeBytes.coerceAtLeast(outputFile.length()),
                            nowMs = clockMillis(),
                        )
                        if (committed) {
                            keepTaskDir = true
                        }
                    }

                    emitItemProgress(jobId, item.itemId, 1.0, BatchItemStatus.COMMITTED)
                    emitSnapshotAndNotifyService(jobId)
                }
            }
        } catch (_: ThermalThrottledException) {
            // Controlled thermal interruption: requeue WITHOUT incrementing attempt_count.
            database.requeueItemWithoutAttemptIncrement(item.itemId, clockMillis())
            emitItemProgress(jobId, item.itemId, 0.0, BatchItemStatus.QUEUED)
            emitSnapshotAndNotifyService(jobId)
        } catch (_: CancellationException) {
            handleControlledItemInterruption(handle, jobId, item.itemId)
        } catch (t: Throwable) {
            // Unexpected runtime failure -> increment attempt_count (poison-pill lock).
            database.markItemFailed(
                jobId = jobId,
                itemId = item.itemId,
                errorCode = BatchErrorCode.UNKNOWN,
                errorMessage = t.message ?: t.javaClass.simpleName,
                incrementAttempt = true,
                nowMs = clockMillis(),
            )
            emitItemProgress(jobId, item.itemId, 0.0, BatchItemStatus.FAILED)
            emitSnapshotAndNotifyService(jobId)
        } finally {
            handle.activeItemIds.remove(item.itemId)
            activeItemProgress.remove(item.itemId)
            // Guaranteed Step 4 / Iron Rule 5 cleanup: zero leaked temp files.
            if (keepTaskDir) {
                stagedCopyFile?.let { staged ->
                    runCatching {
                        if (staged.exists()) {
                            staged.delete()
                        }
                    }
                }
            } else {
                runCatching { storageGuard.cleanupTaskFiles(item.itemId) }
            }
        }
    }

    private fun handleControlledItemInterruption(
        handle: ActiveJobHandle,
        jobId: String,
        itemId: String,
    ) {
        if (handle.stopIntent == StopIntent.CANCEL) {
            database.markItemCancelled(jobId, itemId, clockMillis())
            emitItemProgress(jobId, itemId, 0.0, BatchItemStatus.CANCELLED)
        } else {
            // Controlled pause (user pause, thermal pause, storage pause, onTimeout, WorkManager isStopped):
            // Requeue WITHOUT incrementing attempt_count!
            database.requeueItemWithoutAttemptIncrement(itemId, clockMillis())
            emitItemProgress(jobId, itemId, 0.0, BatchItemStatus.QUEUED)
        }
    }

    private fun emitSnapshot(snapshot: BatchJobSnapshot) {
        observers.forEach { observer ->
            runCatching { observer.onJobSnapshotUpdated(snapshot) }
        }
    }

    private fun emitSnapshotAndNotifyService(jobId: String) {
        val snapshot = getJobSnapshot(jobId) ?: return
        emitSnapshot(snapshot)
        if (snapshot.status == BatchJobStatus.RUNNING) {
            serviceHooks.onBatchStartedOrUpdated(snapshot)
        }
    }

    private fun emitItemProgress(
        jobId: String,
        itemId: String,
        progress: Double,
        status: BatchItemStatus,
    ) {
        observers.forEach { observer ->
            runCatching { observer.onItemProgressUpdated(jobId, itemId, progress, status) }
        }
    }
}
