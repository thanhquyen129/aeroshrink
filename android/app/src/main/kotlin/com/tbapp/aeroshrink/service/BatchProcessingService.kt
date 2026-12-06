package com.tbapp.aeroshrink.service

import android.app.ForegroundServiceStartNotAllowedException
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import com.tbapp.aeroshrink.R
import com.tbapp.aeroshrink.bridge.BatchJobSnapshot
import com.tbapp.aeroshrink.locale.AppLocaleContextWrapper
import com.tbapp.aeroshrink.bridge.BatchJobStatus
import com.tbapp.aeroshrink.bridge.BatchJobTrigger
import com.tbapp.aeroshrink.engine.common.AeroShrinkEngineContainer
import com.tbapp.aeroshrink.engine.queue.BatchExecutionServiceHooks
import com.tbapp.aeroshrink.engine.queue.OvernightWindowEvaluator
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import java.util.Locale

/**
 * Foreground Service (`FOREGROUND_SERVICE_TYPE_DATA_SYNC`) displaying live batch progress
 * with direct Pause/Resume and Stop actions, and full Android 15 (`targetSdk = 35`)
 * `onTimeout` graceful suspension without incrementing poison-pill `attempt_count`.
 */
class BatchProcessingService : Service() {

    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(AppLocaleContextWrapper.wrap(newBase))
    }

    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    @Volatile
    private var activeJobId: String? = null

    override fun onCreate() {
        super.onCreate()
        ensureNotificationChannels(this)
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        ensureNotificationChannels(this)
        val action = intent?.action ?: ACTION_START_OR_UPDATE
        val jobId = intent?.getStringExtra(EXTRA_JOB_ID) ?: activeJobId

        when (action) {
            ACTION_START_OR_UPDATE -> {
                activeJobId = jobId
                val total = intent?.getLongExtra(EXTRA_TOTAL_COUNT, 0L) ?: 0L
                val done = intent?.getLongExtra(EXTRA_DONE_COUNT, 0L) ?: 0L
                val savedBytes = intent?.getLongExtra(EXTRA_BYTES_SAVED, 0L) ?: 0L
                val isPaused = intent?.getBooleanExtra(EXTRA_IS_PAUSED, false) ?: false

                val notification = buildProgressNotification(
                    context = this,
                    jobId = jobId,
                    doneCount = done,
                    totalCount = total,
                    bytesSaved = savedBytes,
                    isPaused = isPaused,
                )
                promoteToForeground(notification)
            }
            ACTION_PAUSE_JOB -> {
                if (!jobId.isNullOrBlank()) {
                    val container = AeroShrinkEngineContainer.getInstance(applicationContext)
                    serviceScope.launch {
                        container.batchQueueCoordinator.pauseJob(
                            jobId,
                            AppLocaleContextWrapper.wrap(this@BatchProcessingService)
                                .getString(R.string.notify_title_paused),
                        )
                    }
                }
            }
            ACTION_RESUME_JOB -> {
                if (!jobId.isNullOrBlank()) {
                    val container = AeroShrinkEngineContainer.getInstance(applicationContext)
                    serviceScope.launch {
                        container.batchQueueCoordinator.resumeJob(jobId)
                    }
                }
            }
            ACTION_STOP_JOB -> {
                if (!jobId.isNullOrBlank()) {
                    val container = AeroShrinkEngineContainer.getInstance(applicationContext)
                    serviceScope.launch {
                        container.batchQueueCoordinator.cancelJob(jobId)
                        stopForegroundAndSelf()
                    }
                } else {
                    stopForegroundAndSelf()
                }
            }
            ACTION_STOP_SERVICE -> {
                stopForegroundAndSelf()
            }
        }
        return START_NOT_STICKY
    }

    /**
     * Android 15 (API 35) `dataSync` foreground service time-limit callback.
     * Gracefully pauses active batches (transitioning `RUNNING -> QUEUED` WITHOUT incrementing
     * `attempt_count`), cleans temp scratch files, and stops itself cleanly to avoid
     * `RemoteServiceException`.
     */
    override fun onTimeout(startId: Int, fgsType: Int) {
        try {
            val container = AeroShrinkEngineContainer.getInstance(applicationContext)
            runBlocking {
                withTimeoutOrNull(ON_TIMEOUT_GRACE_MS) {
                    container.batchQueueCoordinator.pauseActiveJobsForSystemLimit(
                        reason = "Android foreground dataSync time limit reached — progress saved safely.",
                    )
                }
            }
        } finally {
            stopForegroundAndSelf(startId)
        }
    }

    override fun onDestroy() {
        serviceScope.cancel()
        super.onDestroy()
    }

    private fun promoteToForeground(notification: Notification) {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                ServiceCompat.startForeground(
                    this,
                    NOTIFICATION_ID_PROGRESS,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
                )
            } else {
                startForeground(NOTIFICATION_ID_PROGRESS, notification)
            }
        } catch (e: IllegalStateException) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                e is ForegroundServiceStartNotAllowedException
            ) {
                Log.w(TAG, "FGS promotion disallowed by OS background restriction: ${e.message}", e)
            } else {
                Log.w(TAG, "IllegalStateException promoting BatchProcessingService to foreground: ${e.message}", e)
            }
            val manager = getSystemService(NotificationManager::class.java)
            runCatching { manager?.notify(NOTIFICATION_ID_PROGRESS, notification) }
        } catch (e: SecurityException) {
            Log.w(TAG, "SecurityException promoting BatchProcessingService to foreground: ${e.message}", e)
            val manager = getSystemService(NotificationManager::class.java)
            runCatching { manager?.notify(NOTIFICATION_ID_PROGRESS, notification) }
        }
    }

    private fun stopForegroundAndSelf(startId: Int? = null) {
        runCatching {
            ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        }
        if (startId != null) {
            stopSelf(startId)
        } else {
            stopSelf()
        }
    }

    companion object {
        const val CHANNEL_BATCH_PROGRESS = "aeroshrink_batch_progress"
        const val CHANNEL_BATCH_SUMMARY = "aeroshrink_batch_summary"

        const val NOTIFICATION_ID_PROGRESS = 4101
        const val NOTIFICATION_ID_THERMAL = 4102
        const val NOTIFICATION_ID_MORNING_SUMMARY = 4103

        const val ACTION_START_OR_UPDATE = "com.tbapp.aeroshrink.action.BATCH_START_OR_UPDATE"
        const val ACTION_PAUSE_JOB = "com.tbapp.aeroshrink.action.BATCH_PAUSE"
        const val ACTION_RESUME_JOB = "com.tbapp.aeroshrink.action.BATCH_RESUME"
        const val ACTION_STOP_JOB = "com.tbapp.aeroshrink.action.BATCH_STOP"
        const val ACTION_STOP_SERVICE = "com.tbapp.aeroshrink.action.BATCH_STOP_SERVICE"

        const val EXTRA_JOB_ID = "extra_job_id"
        const val EXTRA_TOTAL_COUNT = "extra_total_count"
        const val EXTRA_DONE_COUNT = "extra_done_count"
        const val EXTRA_BYTES_SAVED = "extra_bytes_saved"
        const val EXTRA_IS_PAUSED = "extra_is_paused"

        private const val TAG = "BatchProcessingService"
        private const val ON_TIMEOUT_GRACE_MS = 2_500L

        fun ensureNotificationChannels(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            val manager = context.getSystemService(NotificationManager::class.java) ?: return
            val localized = AppLocaleContextWrapper.wrap(context)

            val progressName = localized.getString(R.string.notify_channel_progress)
            val progressDesc = localized.getString(R.string.notify_channel_progress_desc)
            val existingProgress = manager.getNotificationChannel(CHANNEL_BATCH_PROGRESS)
            if (existingProgress == null) {
                val progressChannel = NotificationChannel(
                    CHANNEL_BATCH_PROGRESS,
                    progressName,
                    NotificationManager.IMPORTANCE_LOW,
                ).apply {
                    description = progressDesc
                    setShowBadge(false)
                }
                manager.createNotificationChannel(progressChannel)
            } else {
                existingProgress.name = progressName
                existingProgress.description = progressDesc
                manager.createNotificationChannel(existingProgress)
            }

            val summaryName = localized.getString(R.string.notify_channel_summary)
            val summaryDesc = localized.getString(R.string.notify_channel_summary_desc)
            val existingSummary = manager.getNotificationChannel(CHANNEL_BATCH_SUMMARY)
            if (existingSummary == null) {
                val summaryChannel = NotificationChannel(
                    CHANNEL_BATCH_SUMMARY,
                    summaryName,
                    NotificationManager.IMPORTANCE_DEFAULT,
                ).apply {
                    description = summaryDesc
                }
                manager.createNotificationChannel(summaryChannel)
            } else {
                existingSummary.name = summaryName
                existingSummary.description = summaryDesc
                manager.createNotificationChannel(existingSummary)
            }
        }

        fun buildProgressNotification(
            context: Context,
            jobId: String?,
            doneCount: Long,
            totalCount: Long,
            bytesSaved: Long,
            isPaused: Boolean,
        ): Notification {
            ensureNotificationChannels(context)
            val localized = AppLocaleContextWrapper.wrap(context)
            val savedLabel = formatBytesCompact(bytesSaved)
            val contentText = if (totalCount > 0L) {
                if (isPaused) {
                    localized.getString(
                        R.string.notify_body_paused,
                        doneCount.toInt(),
                        totalCount.toInt(),
                        savedLabel,
                    )
                } else {
                    localized.getString(
                        R.string.notify_body_running,
                        doneCount.toInt(),
                        totalCount.toInt(),
                        savedLabel,
                    )
                }
            } else {
                localized.getString(R.string.notify_body_preparing)
            }

            val toggleAction = if (isPaused) ACTION_RESUME_JOB else ACTION_PAUSE_JOB
            val toggleLabel = if (isPaused) {
                localized.getString(R.string.notify_action_resume)
            } else {
                localized.getString(R.string.notify_action_pause)
            }

            val togglePendingIntent = PendingIntent.getService(
                context,
                if (isPaused) 101 else 102,
                Intent(context, BatchProcessingService::class.java).apply {
                    action = toggleAction
                    if (jobId != null) putExtra(EXTRA_JOB_ID, jobId)
                },
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )

            val stopPendingIntent = PendingIntent.getService(
                context,
                103,
                Intent(context, BatchProcessingService::class.java).apply {
                    action = ACTION_STOP_JOB
                    if (jobId != null) putExtra(EXTRA_JOB_ID, jobId)
                },
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )

            val launchIntent = context.packageManager.getLaunchIntentForPackage(context.packageName)
            val contentIntent = launchIntent?.let {
                PendingIntent.getActivity(
                    context,
                    100,
                    it,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                )
            }

            val builder = NotificationCompat.Builder(context, CHANNEL_BATCH_PROGRESS)
                .setSmallIcon(android.R.drawable.stat_sys_download)
                .setContentTitle(
                    localized.getString(
                        if (isPaused) R.string.notify_title_paused else R.string.notify_title_running,
                    ),
                )
                .setContentText(contentText)
                .setOngoing(!isPaused)
                .setOnlyAlertOnce(true)
                .setSilent(true)
                .setPriority(NotificationCompat.PRIORITY_LOW)
                .setProgress(
                    totalCount.coerceAtMost(Int.MAX_VALUE.toLong()).toInt(),
                    doneCount.coerceAtMost(totalCount).coerceAtMost(Int.MAX_VALUE.toLong()).toInt(),
                    totalCount <= 0L,
                )
                .addAction(0, toggleLabel, togglePendingIntent)
                .addAction(0, localized.getString(R.string.notify_action_stop), stopPendingIntent)

            if (contentIntent != null) {
                builder.setContentIntent(contentIntent)
            }
            return builder.build()
        }

        fun postThermalPausedNotification(
            context: Context,
            @Suppress("UNUSED_PARAMETER") reason: String,
        ) {
            ensureNotificationChannels(context)
            val manager = context.getSystemService(NotificationManager::class.java) ?: return
            val localized = AppLocaleContextWrapper.wrap(context)
            val body = localized.getString(R.string.notify_thermal_body)
            val notification = NotificationCompat.Builder(context, CHANNEL_BATCH_SUMMARY)
                .setSmallIcon(android.R.drawable.stat_sys_warning)
                .setContentTitle(localized.getString(R.string.notify_thermal_title))
                .setContentText(body)
                .setStyle(NotificationCompat.BigTextStyle().bigText(body))
                .setAutoCancel(true)
                .build()
            runCatching { manager.notify(NOTIFICATION_ID_THERMAL, notification) }
        }

        fun postMorningSummaryNotification(
            context: Context,
            bytesSaved: Long,
            filesCommitted: Int,
        ) {
            ensureNotificationChannels(context)
            val manager = context.getSystemService(NotificationManager::class.java) ?: return
            val localized = AppLocaleContextWrapper.wrap(context)
            val summaryText = OvernightWindowEvaluator.formatMorningSummary(
                context,
                bytesSaved,
                filesCommitted,
            )
            val launchIntent = context.packageManager.getLaunchIntentForPackage(context.packageName)
            val contentIntent = launchIntent?.let {
                PendingIntent.getActivity(
                    context,
                    104,
                    it,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                )
            }
            val builder = NotificationCompat.Builder(context, CHANNEL_BATCH_SUMMARY)
                .setSmallIcon(android.R.drawable.stat_sys_download_done)
                .setContentTitle(localized.getString(R.string.notify_morning_title))
                .setContentText(summaryText)
                .setStyle(NotificationCompat.BigTextStyle().bigText(summaryText))
                .setAutoCancel(true)
            if (contentIntent != null) {
                builder.setContentIntent(contentIntent)
            }
            runCatching { manager.notify(NOTIFICATION_ID_MORNING_SUMMARY, builder.build()) }
        }

        fun createServiceHooks(context: Context): BatchExecutionServiceHooks {
            val appContext = context.applicationContext
            return object : BatchExecutionServiceHooks {
                override fun onBatchStartedOrUpdated(snapshot: BatchJobSnapshot) {
                    if (snapshot.trigger == BatchJobTrigger.OVERNIGHT) {
                        // OvernightShrinkWorker already manages WorkManager setForeground on NOTIFICATION_ID_PROGRESS (4101).
                        return
                    }
                    val done = snapshot.committedCount + snapshot.skippedNoGainCount + snapshot.failedCount
                    val intent = Intent(appContext, BatchProcessingService::class.java).apply {
                        action = ACTION_START_OR_UPDATE
                        putExtra(EXTRA_JOB_ID, snapshot.jobId)
                        putExtra(EXTRA_TOTAL_COUNT, snapshot.totalCount)
                        putExtra(EXTRA_DONE_COUNT, done)
                        putExtra(EXTRA_BYTES_SAVED, snapshot.totalBytesSaved)
                        putExtra(
                            EXTRA_IS_PAUSED,
                            snapshot.status == BatchJobStatus.PAUSED || snapshot.status == BatchJobStatus.THERMAL_PAUSED,
                        )
                    }
                    try {
                        ContextCompat.startForegroundService(appContext, intent)
                    } catch (e: IllegalStateException) {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                            e is ForegroundServiceStartNotAllowedException
                        ) {
                            Log.w(
                                TAG,
                                "ForegroundServiceStartNotAllowedException starting BatchProcessingService for job=${snapshot.jobId}: ${e.message}",
                                e,
                            )
                        } else {
                            Log.w(
                                TAG,
                                "IllegalStateException starting BatchProcessingService for job=${snapshot.jobId}: ${e.message}",
                                e,
                            )
                        }
                    } catch (e: SecurityException) {
                        Log.w(
                            TAG,
                            "SecurityException starting BatchProcessingService for job=${snapshot.jobId}: ${e.message}",
                            e,
                        )
                    }
                }

                override fun onBatchStopped(jobId: String, finalStatus: BatchJobStatus) {
                    val stopIntent = Intent(appContext, BatchProcessingService::class.java).apply {
                        action = ACTION_STOP_SERVICE
                    }
                    runCatching { appContext.stopService(stopIntent) }
                }

                override fun showThermalPausedNotification(jobId: String, reason: String) {
                    postThermalPausedNotification(appContext, reason)
                }

                override fun showMorningSummaryNotification(bytesSaved: Long, filesCommitted: Int) {
                    postMorningSummaryNotification(appContext, bytesSaved, filesCommitted)
                }
            }
        }

        private fun formatBytesCompact(bytes: Long): String {
            val safe = bytes.coerceAtLeast(0L)
            return when {
                safe >= 1_000_000_000L -> String.format(Locale.US, "%.2f GB", safe / 1_000_000_000.0)
                safe >= 1_000_000L -> String.format(Locale.US, "%.0f MB", safe / 1_000_000.0)
                safe >= 1_000L -> String.format(Locale.US, "%.0f KB", safe / 1_000.0)
                else -> "$safe B"
            }
        }
    }
}
