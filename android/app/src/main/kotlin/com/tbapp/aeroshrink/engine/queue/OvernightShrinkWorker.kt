package com.tbapp.aeroshrink.engine.queue

import android.app.ForegroundServiceStartNotAllowedException
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.os.BatteryManager
import android.os.Build
import android.provider.MediaStore
import android.util.Log
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.ForegroundInfo
import androidx.work.OneTimeWorkRequest
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import com.tbapp.aeroshrink.bridge.BatchItemInput
import com.tbapp.aeroshrink.bridge.BatchJobStatus
import com.tbapp.aeroshrink.bridge.BatchJobTrigger
import com.tbapp.aeroshrink.bridge.BatchMediaType
import com.tbapp.aeroshrink.bridge.DeviceThermalLevel
import com.tbapp.aeroshrink.bridge.EnqueueBatchRequest
import com.tbapp.aeroshrink.bridge.OvernightScheduleConfig
import com.tbapp.aeroshrink.engine.common.AeroShrinkEngineContainer
import com.tbapp.aeroshrink.service.BatchProcessingService
import java.time.ZoneId
import java.util.UUID
import java.util.concurrent.TimeUnit

interface OvernightDeviceStateProvider {
    fun isCharging(): Boolean
    fun batteryPercent(): Int
}

class AndroidOvernightDeviceStateProvider(
    private val context: Context,
) : OvernightDeviceStateProvider {
    override fun isCharging(): Boolean {
        val statusIntent = context.applicationContext.registerReceiver(
            null,
            IntentFilter(Intent.ACTION_BATTERY_CHANGED),
        ) ?: return false
        val status = statusIntent.getIntExtra(BatteryManager.EXTRA_STATUS, -1)
        return status == BatteryManager.BATTERY_STATUS_CHARGING ||
            status == BatteryManager.BATTERY_STATUS_FULL
    }

    override fun batteryPercent(): Int {
        val statusIntent = context.applicationContext.registerReceiver(
            null,
            IntentFilter(Intent.ACTION_BATTERY_CHANGED),
        ) ?: return 100
        val level = statusIntent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
        val scale = statusIntent.getIntExtra(BatteryManager.EXTRA_SCALE, -1)
        if (level < 0 || scale <= 0) return 100
        return ((level * 100) / scale).coerceIn(0, 100)
    }
}

interface OvernightMediaScanner {
    fun scanEligibleMedia(
        cutoffEpochMs: Long,
        excludedUris: Set<String>,
        maxFiles: Int,
    ): List<BatchItemInput>
}

class MediaStoreOvernightScanner(
    private val context: Context,
    private val sdkInt: Int = Build.VERSION.SDK_INT,
) : OvernightMediaScanner {

    override fun scanEligibleMedia(
        cutoffEpochMs: Long,
        excludedUris: Set<String>,
        maxFiles: Int,
    ): List<BatchItemInput> {
        val limit = maxFiles.coerceIn(1, 2000)
        val results = mutableListOf<BatchItemInput>()
        val cutoffSec = cutoffEpochMs / 1000L
        val normalizedExcluded = MediaStoreUriNormalizer.normalizeExclusionSet(excludedUris)

        scanCollection(
            collectionUri = MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
            mediaType = BatchMediaType.IMAGE,
            cutoffEpochMs = cutoffEpochMs,
            cutoffSec = cutoffSec,
            normalizedExcludedUris = normalizedExcluded,
            limit = limit,
            sink = results,
        )

        if (results.size < limit) {
            scanCollection(
                collectionUri = MediaStore.Video.Media.EXTERNAL_CONTENT_URI,
                mediaType = BatchMediaType.VIDEO,
                cutoffEpochMs = cutoffEpochMs,
                cutoffSec = cutoffSec,
                normalizedExcludedUris = normalizedExcluded,
                limit = limit,
                sink = results,
            )
        }
        return results
    }

    private fun scanCollection(
        collectionUri: android.net.Uri,
        mediaType: BatchMediaType,
        cutoffEpochMs: Long,
        cutoffSec: Long,
        normalizedExcludedUris: Set<String>,
        limit: Int,
        sink: MutableList<BatchItemInput>,
    ) {
        val resolver = context.applicationContext.contentResolver
        val dateTakenColumn = if (mediaType == BatchMediaType.VIDEO) {
            MediaStore.Video.Media.DATE_TAKEN
        } else {
            MediaStore.Images.Media.DATE_TAKEN
        }
        val projection = mutableListOf(
            MediaStore.MediaColumns._ID,
            MediaStore.MediaColumns.DISPLAY_NAME,
            MediaStore.MediaColumns.SIZE,
            MediaStore.MediaColumns.DATE_MODIFIED,
            dateTakenColumn,
        )
        if (sdkInt >= Build.VERSION_CODES.Q) {
            projection.add(MediaStore.MediaColumns.BUCKET_DISPLAY_NAME)
        }

        val selection = buildSelectionSql(dateTakenColumn = dateTakenColumn, sdkInt = sdkInt)
        val selectionArgs = arrayOf(cutoffEpochMs.toString(), cutoffSec.toString())
        val sortOrder = "${MediaStore.MediaColumns.SIZE} DESC"

        runCatching {
            resolver.query(
                collectionUri,
                projection.toTypedArray(),
                selection,
                selectionArgs,
                sortOrder,
            )?.use { cursor ->
                val idIdx = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns._ID)
                val nameIdx = cursor.getColumnIndex(MediaStore.MediaColumns.DISPLAY_NAME)
                val sizeIdx = cursor.getColumnIndex(MediaStore.MediaColumns.SIZE)
                val modIdx = cursor.getColumnIndex(MediaStore.MediaColumns.DATE_MODIFIED)
                val takenIdx = cursor.getColumnIndex(dateTakenColumn)
                val bucketIdx = if (sdkInt >= Build.VERSION_CODES.Q) {
                    cursor.getColumnIndex(MediaStore.MediaColumns.BUCKET_DISPLAY_NAME)
                } else {
                    -1
                }

                while (cursor.moveToNext() && sink.size < limit) {
                    val id = cursor.getLong(idIdx)
                    val contentUri = ContentUris.withAppendedId(collectionUri, id).toString()
                    if (MediaStoreUriNormalizer.matchesNormalizedSet(contentUri, normalizedExcludedUris)) {
                        continue
                    }
                    val size = if (sizeIdx >= 0) cursor.getLong(sizeIdx) else 0L
                    if (size <= 0L) continue
                    val displayName = if (nameIdx >= 0 && !cursor.isNull(nameIdx)) {
                        cursor.getString(nameIdx)
                    } else {
                        "media_$id"
                    }
                    val takenMs = if (takenIdx >= 0 && !cursor.isNull(takenIdx)) cursor.getLong(takenIdx) else 0L
                    val modSec = if (modIdx >= 0 && !cursor.isNull(modIdx)) cursor.getLong(modIdx) else 0L
                    val effectiveCreationMs = if (takenMs > 0L) takenMs else modSec * 1000L
                    val albumName = if (bucketIdx >= 0 && !cursor.isNull(bucketIdx)) cursor.getString(bucketIdx) else null

                    sink.add(
                        BatchItemInput(
                            itemId = "ov_${UUID.randomUUID().toString().replace("-", "").take(16)}",
                            sourceUri = contentUri,
                            displayName = displayName,
                            mediaType = mediaType,
                            originalSizeBytes = size,
                            albumName = albumName,
                            creationTimeEpochMs = effectiveCreationMs.takeIf { it > 0L },
                            targetSizeBytes = null,
                            maxDimensionPx = null,
                            muteAudio = false,
                        ),
                    )
                }
            }
        }
    }

    companion object {
        internal fun buildSelectionSql(
            dateTakenColumn: String,
            sdkInt: Int = Build.VERSION.SDK_INT,
        ): String {
            val clauses = mutableListOf(
                "${MediaStore.MediaColumns.SIZE} > 0",
                "(($dateTakenColumn > 0 AND $dateTakenColumn <= ?) OR " +
                    "(($dateTakenColumn IS NULL OR $dateTakenColumn <= 0) AND ${MediaStore.MediaColumns.DATE_MODIFIED} <= ?))",
            )
            if (sdkInt >= Build.VERSION_CODES.Q) {
                clauses.add("${MediaStore.MediaColumns.IS_PENDING} = 0")
            }
            if (sdkInt >= Build.VERSION_CODES.R) {
                clauses.add("${MediaStore.MediaColumns.IS_TRASHED} = 0")
            }
            return clauses.joinToString(" AND ")
        }
    }
}

/**
 * Single scheduling mechanism for Overnight Smart Shrink:
 * Always uses `WorkManager.enqueueUniqueWork("aeroshrink_overnight_shrink", REPLACE, oneTimeRequest)`
 * aligned to the next `windowStart` and self-rescheduling after each run (zero parallel PeriodicWork).
 */
object OvernightWorkScheduler {
    const val UNIQUE_WORK_NAME = "aeroshrink_overnight_shrink"

    fun buildConstraints(): Constraints {
        return Constraints.Builder()
            .setRequiresCharging(true)
            .setRequiresBatteryNotLow(true)
            .setRequiresDeviceIdle(true)
            .setRequiresStorageNotLow(true)
            .build()
    }

    fun buildOneTimeWorkRequest(
        config: OvernightScheduleConfig,
        nowEpochMs: Long = System.currentTimeMillis(),
        zoneId: ZoneId = ZoneId.systemDefault(),
        skipCurrentWindow: Boolean = false,
    ): OneTimeWorkRequest {
        val delayMs = OvernightWindowEvaluator.computeNextWindowStartDelayMs(
            nowEpochMs = nowEpochMs,
            config = config,
            zoneId = zoneId,
            skipCurrentWindow = skipCurrentWindow,
        )
        return OneTimeWorkRequestBuilder<OvernightShrinkWorker>()
            .setConstraints(buildConstraints())
            .setInitialDelay(delayMs, TimeUnit.MILLISECONDS)
            .addTag(UNIQUE_WORK_NAME)
            .build()
    }

    fun scheduleNext(
        context: Context,
        config: OvernightScheduleConfig,
        nowEpochMs: Long = System.currentTimeMillis(),
        zoneId: ZoneId = ZoneId.systemDefault(),
        skipCurrentWindow: Boolean = false,
        isLifetimeUnlocked: Boolean = com.tbapp.aeroshrink.billing.EntitlementStore
            .isUnlockedFailClosed(context),
    ) {
        val workManager = WorkManager.getInstance(context.applicationContext)
        val unlocked = isLifetimeUnlocked
        if (!config.enabled || !unlocked) {
            workManager.cancelUniqueWork(UNIQUE_WORK_NAME)
            return
        }
        val request = buildOneTimeWorkRequest(
            config = config,
            nowEpochMs = nowEpochMs,
            zoneId = zoneId,
            skipCurrentWindow = skipCurrentWindow,
        )
        workManager.enqueueUniqueWork(
            UNIQUE_WORK_NAME,
            ExistingWorkPolicy.REPLACE,
            request,
        )
    }

    fun cancel(context: Context) {
        WorkManager.getInstance(context.applicationContext).cancelUniqueWork(UNIQUE_WORK_NAME)
    }
}

/**
 * Overnight Smart Shrink `CoroutineWorker`:
 * - Enforces charging, battery >= minBatteryPercent, midnight-wrapping `[windowStart, windowEnd]`,
 *   thermal safety, and full Overnight Exclusion Lock (`original_uri` + `compressed_uri` + active/committed/skipped items).
 * - Safely attempts `setForeground` with `FOREGROUND_SERVICE_TYPE_DATA_SYNC` inside `try/catch`
 *   for `ForegroundServiceStartNotAllowedException` / `IllegalStateException`.
 * - Stops at `AWAITING_TRASH` (NEVER auto-trashes originals overnight), posts morning summary
 *   notification, and self-reschedules for the next night.
 */
class OvernightShrinkWorker(
    appContext: Context,
    workerParams: WorkerParameters,
) : CoroutineWorker(appContext, workerParams) {

    internal var deviceStateProvider: OvernightDeviceStateProvider =
        AndroidOvernightDeviceStateProvider(appContext)
    internal var mediaScanner: OvernightMediaScanner =
        MediaStoreOvernightScanner(appContext)
    internal var clockMillis: () -> Long = { System.currentTimeMillis() }
    internal var zoneIdProvider: () -> ZoneId = { ZoneId.systemDefault() }
    internal var rescheduleEnabled: Boolean = true

    override suspend fun doWork(): Result {
        val container = AeroShrinkEngineContainer.getInstance(applicationContext)
        val database = container.batchQueueDatabase
        val coordinator = container.batchQueueCoordinator
        val thermalMonitor = container.thermalMonitor

        val config = database.getOvernightConfig()
        if (!config.enabled) {
            return Result.success()
        }
        if (!com.tbapp.aeroshrink.billing.EntitlementStore.isUnlockedFailClosed(applicationContext)) {
            OvernightWorkScheduler.cancel(applicationContext)
            return Result.success()
        }

        val nowMs = clockMillis()
        val zoneId = zoneIdProvider()

        val inWindow = OvernightWindowEvaluator.isWithinWindow(nowMs, config, zoneId)
        val charging = deviceStateProvider.isCharging()
        val battery = deviceStateProvider.batteryPercent()
        val thermal = thermalMonitor.currentThermalLevel()

        if (!inWindow || !charging || battery < config.minBatteryPercent ||
            thermal == DeviceThermalLevel.SERIOUS || thermal == DeviceThermalLevel.CRITICAL
        ) {
            rescheduleForNextNightIfEnabled(config, skipCurrentWindow = inWindow)
            return Result.success()
        }

        // Promote to ForegroundInfo(DATA_SYNC) safely without crashing on Android 12+ background restrictions.
        trySetForegroundSafely()

        // Recover any interrupted jobs first (cleaning orphan temp files).
        coordinator.recoverOnStartup(autoResume = false)

        val continuePredicate: () -> Boolean = {
            !isStopped &&
                OvernightWindowEvaluator.isWithinWindow(clockMillis(), config, zoneIdProvider()) &&
                deviceStateProvider.isCharging() &&
                deviceStateProvider.batteryPercent() >= config.minBatteryPercent
        }

        // Check for an existing paused/queued overnight job or scan MediaStore for new candidates.
        val existingOvernight = database.listActiveAndRecentJobs(limit = 20)
            .firstOrNull { snapshot ->
                snapshot.trigger == BatchJobTrigger.OVERNIGHT &&
                    (snapshot.status == BatchJobStatus.QUEUED ||
                        snapshot.status == BatchJobStatus.PAUSED ||
                        snapshot.status == BatchJobStatus.THERMAL_PAUSED) &&
                    snapshot.queuedCount > 0L
            }

        val activeJobId: String? = if (existingOvernight != null) {
            existingOvernight.jobId
        } else {
            val excludedUris = database.loadExcludedOvernightUris()
            val cutoffMs = OvernightWindowEvaluator.computeMinAgeCutoffEpochMs(
                nowEpochMs = clockMillis(),
                minMediaAgeMonths = config.minMediaAgeMonths,
                zoneId = zoneId,
            )
            val candidates = mediaScanner.scanEligibleMedia(
                cutoffEpochMs = cutoffMs,
                excludedUris = excludedUris,
                maxFiles = config.maxFilesPerNight.toInt(),
            )
            if (candidates.isEmpty()) {
                null
            } else {
                val newJobId = "overnight_${UUID.randomUUID().toString().replace("-", "").take(16)}"
                coordinator.enqueueBatch(
                    request = EnqueueBatchRequest(
                        jobId = newJobId,
                        trigger = BatchJobTrigger.OVERNIGHT,
                        preset = config.preset,
                        outputFormat = config.outputFormat,
                        stripPrivacyMetadata = false,
                        autoCommitToGallery = true,
                        items = candidates,
                    ),
                    startImmediately = false,
                )
                newJobId
            }
        }

        if (activeJobId != null) {
            val finalSnapshot = coordinator.runJobUntilIdle(
                jobId = activeJobId,
                externalContinuePredicate = continuePredicate,
            )

            // If WorkManager stopped us mid-flight, guarantee controlled pause (attempt_count unchanged).
            if (isStopped) {
                coordinator.pauseActiveJobsForSystemLimit(
                    reason = "Overnight WorkManager stopped by OS constraints.",
                )
            }

            // NEVER auto-trash overnight! Post morning summary notification if any files were committed.
            if (finalSnapshot != null && finalSnapshot.committedCount > 0L) {
                BatchProcessingService.postMorningSummaryNotification(
                    context = applicationContext,
                    bytesSaved = finalSnapshot.totalBytesSaved,
                    filesCommitted = finalSnapshot.committedCount.toInt(),
                )
            }
        }

        val latestConfig = database.getOvernightConfig()
        rescheduleForNextNightIfEnabled(latestConfig, skipCurrentWindow = true)
        return Result.success()
    }

    private suspend fun trySetForegroundSafely() {
        val notification = BatchProcessingService.buildProgressNotification(
            context = applicationContext,
            jobId = null,
            doneCount = 0L,
            totalCount = 0L,
            bytesSaved = 0L,
            isPaused = false,
        )
        val foregroundInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            ForegroundInfo(
                BatchProcessingService.NOTIFICATION_ID_PROGRESS,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
            )
        } else {
            ForegroundInfo(
                BatchProcessingService.NOTIFICATION_ID_PROGRESS,
                notification,
            )
        }

        try {
            setForeground(foregroundInfo)
        } catch (e: IllegalStateException) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                e is ForegroundServiceStartNotAllowedException
            ) {
                Log.w(TAG, "OvernightShrinkWorker FGS promotion disallowed by OS: ${e.message}", e)
            } else {
                Log.w(TAG, "OvernightShrinkWorker IllegalStateException calling setForeground: ${e.message}", e)
            }
        } catch (e: SecurityException) {
            Log.w(TAG, "OvernightShrinkWorker SecurityException calling setForeground: ${e.message}", e)
        }
    }

    private fun rescheduleForNextNightIfEnabled(
        config: OvernightScheduleConfig,
        skipCurrentWindow: Boolean,
    ) {
        if (!rescheduleEnabled || !config.enabled) return
        runCatching {
            OvernightWorkScheduler.scheduleNext(
                context = applicationContext,
                config = config,
                nowEpochMs = clockMillis(),
                zoneId = zoneIdProvider(),
                skipCurrentWindow = skipCurrentWindow,
            )
        }
    }

    companion object {
        private const val TAG = "OvernightShrinkWorker"
    }
}
