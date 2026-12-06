package com.tbapp.aeroshrink.engine.queue

import android.app.Application
import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.util.Log
import androidx.work.Configuration
import androidx.work.WorkInfo
import androidx.work.WorkManager
import androidx.work.testing.SynchronousExecutor
import androidx.work.testing.WorkManagerTestInitHelper
import com.tbapp.aeroshrink.bridge.BatchJobSnapshot
import com.tbapp.aeroshrink.bridge.BatchJobStatus
import com.tbapp.aeroshrink.bridge.BatchJobTrigger
import com.tbapp.aeroshrink.bridge.BatchOutputFormat
import com.tbapp.aeroshrink.bridge.BatchPreset
import com.tbapp.aeroshrink.bridge.BatchThermalState
import com.tbapp.aeroshrink.bridge.OvernightScheduleConfig
import com.tbapp.aeroshrink.service.BatchProcessingService
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows
import org.robolectric.annotation.Config
import java.time.LocalDate
import java.time.LocalTime
import java.time.ZoneId
import java.util.concurrent.TimeUnit

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class OvernightShrinkWorkerTest {

    private lateinit var context: Context

    @Before
    fun setUp() {
        context = RuntimeEnvironment.getApplication()
        val config = Configuration.Builder()
            .setMinimumLoggingLevel(Log.DEBUG)
            .setExecutor(SynchronousExecutor())
            .build()
        WorkManagerTestInitHelper.initializeTestWorkManager(context, config)
    }

    @Test
    fun overnightWindowEvaluator_handlesMidnightWrappingAndSameDayWindowsAndMorningSummary() {
        val zone = ZoneId.of("UTC")
        val midnightWrapConfig = OvernightScheduleConfig(
            enabled = true,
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

        fun utcMs(hour: Int, minute: Int): Long =
            LocalDate.of(2026, 12, 4).atTime(LocalTime.of(hour, minute)).atZone(zone).toInstant().toEpochMilli()

        assertFalse(OvernightWindowEvaluator.isWithinWindow(utcMs(22, 59), midnightWrapConfig, zone))
        assertTrue(OvernightWindowEvaluator.isWithinWindow(utcMs(23, 0), midnightWrapConfig, zone))
        assertTrue(OvernightWindowEvaluator.isWithinWindow(utcMs(0, 0), midnightWrapConfig, zone))
        assertTrue(OvernightWindowEvaluator.isWithinWindow(utcMs(5, 59), midnightWrapConfig, zone))
        assertFalse(OvernightWindowEvaluator.isWithinWindow(utcMs(6, 0), midnightWrapConfig, zone))
        assertFalse(OvernightWindowEvaluator.isWithinWindow(utcMs(14, 0), midnightWrapConfig, zone))

        // At 21:00 -> 2 hours until 23:00
        assertEquals(
            TimeUnit.HOURS.toMillis(2),
            OvernightWindowEvaluator.computeNextWindowStartDelayMs(utcMs(21, 0), midnightWrapConfig, zone),
        )
        // Inside window at 23:30 with skipCurrentWindow = false -> 0 ms
        assertEquals(
            0L,
            OvernightWindowEvaluator.computeNextWindowStartDelayMs(utcMs(23, 30), midnightWrapConfig, zone, skipCurrentWindow = false),
        )
        // Inside window at 23:30 with skipCurrentWindow = true -> 23h30m until next night 23:00
        assertEquals(
            TimeUnit.HOURS.toMillis(23) + TimeUnit.MINUTES.toMillis(30),
            OvernightWindowEvaluator.computeNextWindowStartDelayMs(utcMs(23, 30), midnightWrapConfig, zone, skipCurrentWindow = true),
        )

        // Same-day window 01:00 -> 05:00
        val sameDayConfig = midnightWrapConfig.copy(windowStartHour = 1L, windowEndHour = 5L)
        assertFalse(OvernightWindowEvaluator.isWithinWindow(utcMs(0, 59), sameDayConfig, zone))
        assertTrue(OvernightWindowEvaluator.isWithinWindow(utcMs(1, 0), sameDayConfig, zone))
        assertTrue(OvernightWindowEvaluator.isWithinWindow(utcMs(4, 59), sameDayConfig, zone))
        assertFalse(OvernightWindowEvaluator.isWithinWindow(utcMs(5, 0), sameDayConfig, zone))

        // Morning summary exact commercial copy
        assertEquals(
            "Overnight Shrink freed 1.5 GB across 42 file(s) — quality preserved.",
            OvernightWindowEvaluator.formatMorningSummary(context, 1_500_000_000L, 42),
        )
        assertEquals(
            "Overnight Shrink freed 0.5 GB across 1 file(s) — quality preserved.",
            OvernightWindowEvaluator.formatMorningSummary(context, 500_000_000L, 1),
        )
    }

    @Test
    fun overnightWorkScheduler_enqueuesSingleUniqueOneTimeWorkWithAll4HardwareConstraints() {
        val zone = ZoneId.of("UTC")
        val nowMs = LocalDate.of(2026, 12, 4).atTime(LocalTime.of(20, 0)).atZone(zone).toInstant().toEpochMilli()
        val cfg = OvernightScheduleConfig(
            enabled = true,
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

        val request = OvernightWorkScheduler.buildOneTimeWorkRequest(cfg, nowMs, zone)
        val constraints = request.workSpec.constraints
        assertTrue(constraints.requiresCharging())
        assertTrue(constraints.requiresBatteryNotLow())
        assertTrue(constraints.requiresDeviceIdle())
        assertTrue(constraints.requiresStorageNotLow())
        assertFalse("Must NOT be periodic work", request.workSpec.isPeriodic)
        assertEquals(TimeUnit.HOURS.toMillis(3), request.workSpec.initialDelay)

        // Schedule twice -> ExistingWorkPolicy.REPLACE keeps strictly 1 unique work entry.
        OvernightWorkScheduler.scheduleNext(context, cfg, nowMs, zone, isLifetimeUnlocked = true)
        OvernightWorkScheduler.scheduleNext(context, cfg, nowMs, zone, isLifetimeUnlocked = true)

        val workManager = WorkManager.getInstance(context)
        val infos = workManager.getWorkInfosForUniqueWork(OvernightWorkScheduler.UNIQUE_WORK_NAME).get()
        val activeInfos = infos.filter { it.state == WorkInfo.State.ENQUEUED || it.state == WorkInfo.State.RUNNING }
        assertEquals(1, activeInfos.size)

        // Cancel cleanly removes the scheduled overnight job.
        OvernightWorkScheduler.cancel(context)
        val afterCancel = workManager.getWorkInfosForUniqueWork(OvernightWorkScheduler.UNIQUE_WORK_NAME).get()
        assertTrue(afterCancel.all { it.state == WorkInfo.State.CANCELLED })
    }

    @Test
    fun overnightWorkScheduler_refusesToScheduleWhenLifetimeLocked() {
        val zone = ZoneId.of("UTC")
        val nowMs = LocalDate.of(2026, 12, 4).atTime(LocalTime.of(20, 0)).atZone(zone).toInstant().toEpochMilli()
        val cfg = OvernightScheduleConfig(
            enabled = true,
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
        OvernightWorkScheduler.scheduleNext(context, cfg, nowMs, zone, isLifetimeUnlocked = true)
        OvernightWorkScheduler.scheduleNext(context, cfg, nowMs, zone, isLifetimeUnlocked = false)
        val infos = WorkManager.getInstance(context)
            .getWorkInfosForUniqueWork(OvernightWorkScheduler.UNIQUE_WORK_NAME)
            .get()
        assertTrue(infos.all { it.state == WorkInfo.State.CANCELLED })
    }

    @Test
    fun mediaStoreOvernightScanner_addsPendingAndTrashedPredicatesAndExcludesExternalPrimaryMatches() {
        // Verify API-level SQL selection clauses defensively exclude pending (API 29+) and trashed (API 30+).
        val api28Sql = MediaStoreOvernightScanner.buildSelectionSql(
            dateTakenColumn = MediaStore.Images.Media.DATE_TAKEN,
            sdkInt = Build.VERSION_CODES.P,
        )
        assertFalse(api28Sql.contains("${MediaStore.MediaColumns.IS_PENDING} = 0"))
        assertFalse(api28Sql.contains("${MediaStore.MediaColumns.IS_TRASHED} = 0"))

        val api29Sql = MediaStoreOvernightScanner.buildSelectionSql(
            dateTakenColumn = MediaStore.Images.Media.DATE_TAKEN,
            sdkInt = Build.VERSION_CODES.Q,
        )
        assertTrue(api29Sql.contains("${MediaStore.MediaColumns.IS_PENDING} = 0"))
        assertFalse(api29Sql.contains("${MediaStore.MediaColumns.IS_TRASHED} = 0"))

        val api30Sql = MediaStoreOvernightScanner.buildSelectionSql(
            dateTakenColumn = MediaStore.Images.Media.DATE_TAKEN,
            sdkInt = Build.VERSION_CODES.R,
        )
        assertTrue(api30Sql.contains("${MediaStore.MediaColumns.IS_PENDING} = 0"))
        assertTrue(api30Sql.contains("${MediaStore.MediaColumns.IS_TRASHED} = 0"))

        // Register a fake MediaStore ContentProvider returning image IDs 42 and 43.
        val capturedSelections = mutableListOf<String>()
        val provider = FakeMediaStoreProvider(capturedSelections)
        provider.attachInfo(
            context,
            android.content.pm.ProviderInfo().apply { authority = MediaStore.AUTHORITY },
        )
        org.robolectric.shadows.ShadowContentResolver.registerProviderInternal(MediaStore.AUTHORITY, provider)

        val scanner = MediaStoreOvernightScanner(context, sdkInt = Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
        val excluded = setOf("content://media/external_primary/images/media/42")

        val candidates = scanner.scanEligibleMedia(
            cutoffEpochMs = 1_700_000_000_000L,
            excludedUris = excluded,
            maxFiles = 50,
        )

        assertTrue("Expected live MediaStore SQL queries", capturedSelections.isNotEmpty())
        assertTrue(
            "Every API 30+ query must include IS_PENDING = 0 and IS_TRASHED = 0",
            capturedSelections.all {
                it.contains("${MediaStore.MediaColumns.IS_PENDING} = 0") &&
                    it.contains("${MediaStore.MediaColumns.IS_TRASHED} = 0")
            },
        )
        assertEquals(
            listOf("content://media/external/images/media/43"),
            candidates.map { it.sourceUri },
        )
    }

    @Test
    fun batchProcessingServiceHooks_skipsFgsForOvernightAndStartsFgsForManual() {
        val app = context as Application
        val shadowApp = Shadows.shadowOf(app)
        shadowApp.clearStartedServices()

        val hooks = BatchProcessingService.createServiceHooks(context)

        hooks.onBatchStartedOrUpdated(
            BatchJobSnapshot(
                jobId = "overnight_job_1",
                trigger = BatchJobTrigger.OVERNIGHT,
                status = BatchJobStatus.RUNNING,
                createdAtEpochMs = 1_000L,
                updatedAtEpochMs = 2_000L,
                totalCount = 10L,
                queuedCount = 8L,
                runningCount = 1L,
                committedCount = 1L,
                skippedNoGainCount = 0L,
                failedCount = 0L,
                cancelledCount = 0L,
                totalOriginalBytes = 10_000L,
                totalCompressedBytes = 5_000L,
                totalBytesSaved = 5_000L,
                overallProgress = 0.1,
                currentThermalState = BatchThermalState.NOMINAL,
                thermalCooldownSecondsRemaining = 0L,
                pendingTrashCount = 1L,
                trashCompleted = false,
                lastErrorMessage = null,
            ),
        )
        assertNull(
            "OVERNIGHT jobs must NOT start BatchProcessingService FGS (WorkManager already owns notification 4101)",
            shadowApp.nextStartedService,
        )

        hooks.onBatchStartedOrUpdated(
            BatchJobSnapshot(
                jobId = "manual_job_1",
                trigger = BatchJobTrigger.MANUAL,
                status = BatchJobStatus.RUNNING,
                createdAtEpochMs = 1_000L,
                updatedAtEpochMs = 2_000L,
                totalCount = 5L,
                queuedCount = 4L,
                runningCount = 1L,
                committedCount = 0L,
                skippedNoGainCount = 0L,
                failedCount = 0L,
                cancelledCount = 0L,
                totalOriginalBytes = 5_000L,
                totalCompressedBytes = 0L,
                totalBytesSaved = 0L,
                overallProgress = 0.0,
                currentThermalState = BatchThermalState.NOMINAL,
                thermalCooldownSecondsRemaining = 0L,
                pendingTrashCount = 0L,
                trashCompleted = false,
                lastErrorMessage = null,
            ),
        )
        val started = shadowApp.nextStartedService
        assertNotNull("MANUAL jobs must start BatchProcessingService FGS", started)
        assertEquals(BatchProcessingService.ACTION_START_OR_UPDATE, started.action)
        assertEquals("manual_job_1", started.getStringExtra(BatchProcessingService.EXTRA_JOB_ID))
    }

    private class FakeMediaStoreProvider(
        private val capturedSelections: MutableList<String>,
    ) : ContentProvider() {
        override fun onCreate(): Boolean = true

        override fun query(
            uri: Uri,
            projection: Array<out String>?,
            selection: String?,
            selectionArgs: Array<out String>?,
            sortOrder: String?,
        ): Cursor {
            if (selection != null) {
                capturedSelections.add(selection)
            }
            val columns = arrayOf(
                MediaStore.MediaColumns._ID,
                MediaStore.MediaColumns.DISPLAY_NAME,
                MediaStore.MediaColumns.SIZE,
                MediaStore.MediaColumns.DATE_MODIFIED,
                MediaStore.Images.Media.DATE_TAKEN,
                MediaStore.MediaColumns.BUCKET_DISPLAY_NAME,
            )
            val cursor = MatrixCursor(columns)
            if (uri == MediaStore.Images.Media.EXTERNAL_CONTENT_URI) {
                cursor.addRow(arrayOf(42L, "IMG_42.jpg", 2_500_000L, 1_690_000_000L, 1_690_000_000_000L, "Camera"))
                cursor.addRow(arrayOf(43L, "IMG_43.jpg", 2_000_000L, 1_690_000_000L, 1_690_000_000_000L, "Camera"))
            }
            return cursor
        }

        override fun getType(uri: Uri): String? = null
        override fun insert(uri: Uri, values: ContentValues?): Uri? = null
        override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = 0
        override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int = 0
    }
}
