package com.tbapp.aeroshrink.bridge

import android.content.Context
import android.os.Handler
import android.os.Looper
import com.tbapp.aeroshrink.engine.common.AeroShrinkEngineContainer
import com.tbapp.aeroshrink.engine.common.ThermalMonitor
import com.tbapp.aeroshrink.engine.queue.AndroidOvernightDeviceStateProvider
import com.tbapp.aeroshrink.engine.queue.BatchContractMapper
import com.tbapp.aeroshrink.engine.queue.BatchQueueCoordinator
import com.tbapp.aeroshrink.engine.queue.BatchQueueDatabase
import com.tbapp.aeroshrink.engine.queue.BatchQueueObserver
import com.tbapp.aeroshrink.engine.queue.OvernightDeviceStateProvider
import com.tbapp.aeroshrink.engine.queue.OvernightWorkScheduler
import io.flutter.plugin.common.BinaryMessenger
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Pigeon HostApi bridge exposing the persistent batch queue, thermal guard,
 * Overnight Smart Shrink scheduler, and user-confirmed OS Trash / Safety Net 30-day ledger.
 *
 * All [BatchQueueProgressApi] callbacks are strictly dispatched on Android's Main Looper.
 */
class BatchQueueBridge(
    private val appContext: Context,
    private val database: BatchQueueDatabase,
    private val coordinator: BatchQueueCoordinator,
    private val thermalMonitor: ThermalMonitor,
    private val deviceStateProvider: OvernightDeviceStateProvider = AndroidOvernightDeviceStateProvider(appContext),
    private val onJobSnapshotUpdated: (BatchJobSnapshot) -> Unit = {},
    private val onItemProgressUpdated: (String, String, Double, BatchItemStatus) -> Unit = { _, _, _, _ -> },
    private val onBedsideModeChanged: (BedsideModeStatus) -> Unit = {},
    private val onTrashConfirmationRequired: (String, Long) -> Unit = { _, _ -> },
    private val scheduleOvernightAction: (Context, OvernightScheduleConfig) -> Unit = { ctx, cfg ->
        OvernightWorkScheduler.scheduleNext(ctx, cfg)
    },
    private val cancelOvernightAction: (Context) -> Unit = { ctx ->
        OvernightWorkScheduler.cancel(ctx)
    },
    private val backgroundDispatcher: CoroutineDispatcher = Dispatchers.IO,
    private val mainHandler: Handler? = null,
) : BatchQueueHostApi {

    constructor(
        applicationContext: Context,
        container: AeroShrinkEngineContainer,
        binaryMessenger: BinaryMessenger,
    ) : this(
        appContext = applicationContext.applicationContext,
        database = container.batchQueueDatabase,
        coordinator = container.batchQueueCoordinator,
        thermalMonitor = container.thermalMonitor,
        onJobSnapshotUpdated = createSnapshotCallback(binaryMessenger),
        onItemProgressUpdated = createItemProgressCallback(binaryMessenger),
        onBedsideModeChanged = createBedsideCallback(binaryMessenger),
        onTrashConfirmationRequired = createTrashRequiredCallback(binaryMessenger),
        mainHandler = Handler(Looper.getMainLooper()),
    )

    private val disposed = AtomicBoolean(false)
    private val bridgeScope = CoroutineScope(SupervisorJob() + backgroundDispatcher)

    private val observer = object : BatchQueueObserver {
        override fun onJobSnapshotUpdated(snapshot: BatchJobSnapshot) {
            dispatchToMain { this@BatchQueueBridge.onJobSnapshotUpdated(snapshot) }
        }

        override fun onItemProgressUpdated(
            jobId: String,
            itemId: String,
            progress: Double,
            status: BatchItemStatus,
        ) {
            dispatchToMain {
                this@BatchQueueBridge.onItemProgressUpdated(jobId, itemId, progress, status)
            }
        }

        override fun onTrashConfirmationRequired(jobId: String, pendingCount: Long) {
            dispatchToMain {
                this@BatchQueueBridge.onTrashConfirmationRequired(jobId, pendingCount)
            }
        }
    }

    fun start() {
        if (disposed.get()) return
        coordinator.addObserver(observer)
    }

    fun dispose() {
        if (disposed.compareAndSet(false, true)) {
            coordinator.removeObserver(observer)
            bridgeScope.cancel()
        }
    }

    override fun enqueueBatch(
        request: EnqueueBatchRequest,
        callback: (Result<BatchJobSnapshot>) -> Unit,
    ) {
        launchAsync(callback) {
            coordinator.enqueueBatch(request, startImmediately = true)
        }
    }

    override fun getJobSnapshot(
        jobId: String,
        callback: (Result<BatchJobSnapshot?>) -> Unit,
    ) {
        launchAsync(callback) {
            coordinator.getJobSnapshot(jobId)
        }
    }

    override fun listActiveAndRecentJobs(
        limit: Long,
        callback: (Result<List<BatchJobSnapshot>>) -> Unit,
    ) {
        launchAsync(callback) {
            coordinator.listActiveAndRecentJobs(limit.toInt())
        }
    }

    override fun listJobItems(
        jobId: String,
        callback: (Result<List<BatchItemSnapshot>>) -> Unit,
    ) {
        launchAsync(callback) {
            coordinator.listJobItems(jobId)
        }
    }

    override fun pauseJob(
        jobId: String,
        callback: (Result<Unit>) -> Unit,
    ) {
        launchAsync(callback) {
            coordinator.pauseJob(jobId)
        }
    }

    override fun resumeJob(
        jobId: String,
        callback: (Result<Unit>) -> Unit,
    ) {
        launchAsync(callback) {
            coordinator.resumeJob(jobId)
        }
    }

    override fun cancelJob(
        jobId: String,
        callback: (Result<Unit>) -> Unit,
    ) {
        launchAsync(callback) {
            coordinator.cancelJob(jobId)
        }
    }

    override fun recoverAndResumeInterruptedJobs(
        callback: (Result<List<BatchJobSnapshot>>) -> Unit,
    ) {
        launchAsync(callback) {
            coordinator.recoverOnStartup(autoResume = true)
        }
    }

    override fun requestTrashOriginals(
        jobId: String,
        callback: (Result<TrashOriginalsResult>) -> Unit,
    ) {
        launchAsync(callback) {
            coordinator.requestTrashOriginals(jobId)
        }
    }

    override fun probeGalleryUris(
        uris: List<String>,
        callback: (Result<List<GalleryUriProbe>>) -> Unit,
    ) {
        launchAsync(callback) {
            coordinator.probeGalleryUris(uris)
        }
    }

    override fun requestTrashUris(
        jobId: String,
        originalUris: List<String>,
        callback: (Result<TrashOriginalsResult>) -> Unit,
    ) {
        launchAsync(callback) {
            coordinator.requestTrashUris(jobId, originalUris)
        }
    }

    override fun listSafetyNetHistory(
        limit: Long,
        callback: (Result<List<SafetyNetRecord>>) -> Unit,
    ) {
        launchAsync(callback) {
            coordinator.listSafetyNetHistory(limit.toInt())
        }
    }

    override fun listSafetyNetMappings(
        jobId: String,
        callback: (Result<List<SafetyNetItemMapping>>) -> Unit,
    ) {
        launchAsync(callback) {
            coordinator.listSafetyNetMappings(jobId)
        }
    }

    override fun configureOvernightShrink(
        config: OvernightScheduleConfig,
        callback: (Result<Unit>) -> Unit,
    ) {
        launchAsync(callback) {
            database.saveOvernightConfig(config)
            if (config.enabled) {
                scheduleOvernightAction(appContext, config)
            } else {
                cancelOvernightAction(appContext)
            }
        }
    }

    override fun getOvernightConfig(
        callback: (Result<OvernightScheduleConfig>) -> Unit,
    ) {
        launchAsync(callback) {
            database.getOvernightConfig()
        }
    }

    override fun cancelOvernightShrink(
        callback: (Result<Unit>) -> Unit,
    ) {
        launchAsync(callback) {
            val current = database.getOvernightConfig()
            database.saveOvernightConfig(current.copy(enabled = false))
            cancelOvernightAction(appContext)
        }
    }

    override fun startBedsideMode(
        jobId: String,
        callback: (Result<BedsideModeStatus>) -> Unit,
    ) {
        launchAsync(callback) {
            val status = buildAndroidNonBedsideStatus(
                stopReason = ANDROID_BEDSIDE_INFO,
            )
            dispatchToMain { onBedsideModeChanged(status) }
            status
        }
    }

    override fun stopBedsideMode(
        reason: String,
        callback: (Result<BedsideModeStatus>) -> Unit,
    ) {
        launchAsync(callback) {
            val status = buildAndroidNonBedsideStatus(
                stopReason = reason.ifBlank { ANDROID_BEDSIDE_INFO },
            )
            dispatchToMain { onBedsideModeChanged(status) }
            status
        }
    }

    override fun getBedsideModeStatus(
        callback: (Result<BedsideModeStatus>) -> Unit,
    ) {
        launchAsync(callback) {
            buildAndroidNonBedsideStatus(stopReason = ANDROID_BEDSIDE_INFO)
        }
    }

    private fun buildAndroidNonBedsideStatus(stopReason: String?): BedsideModeStatus {
        return BedsideModeStatus(
            isActive = false,
            isCharging = runCatching { deviceStateProvider.isCharging() }.getOrDefault(false),
            batteryLevelPercent = runCatching { deviceStateProvider.batteryPercent().toLong() }.getOrDefault(100L),
            thermalState = BatchContractMapper.toBatchThermalState(thermalMonitor.currentThermalLevel()),
            screenDimmed = false,
            idleTimerDisabled = false,
            activeJobId = null,
            stopReason = stopReason,
        )
    }

    private fun <T> launchAsync(
        callback: (Result<T>) -> Unit,
        block: suspend () -> T,
    ) {
        bridgeScope.launch {
            val result = runCatching { block() }
            deliverResult(callback, result)
        }
    }

    private fun <T> deliverResult(
        callback: (Result<T>) -> Unit,
        result: Result<T>,
    ) {
        val handler = mainHandler
        if (handler != null) {
            handler.post { callback(result) }
        } else {
            callback(result)
        }
    }

    private fun dispatchToMain(action: () -> Unit) {
        if (disposed.get()) return
        val handler = mainHandler
        if (handler != null) {
            handler.post {
                if (!disposed.get()) {
                    action()
                }
            }
        } else {
            action()
        }
    }

    companion object {
        private const val ANDROID_BEDSIDE_INFO =
            "Android uses Foreground Service & WorkManager Overnight Shrink instead of iOS Bedside Mode."

        private fun createSnapshotCallback(
            binaryMessenger: BinaryMessenger,
        ): (BatchJobSnapshot) -> Unit {
            val progressApi = BatchQueueProgressApi(binaryMessenger)
            return { snapshot ->
                progressApi.onJobSnapshotUpdated(snapshot) {}
            }
        }

        private fun createItemProgressCallback(
            binaryMessenger: BinaryMessenger,
        ): (String, String, Double, BatchItemStatus) -> Unit {
            val progressApi = BatchQueueProgressApi(binaryMessenger)
            return { jobId, itemId, progress, status ->
                progressApi.onItemProgressUpdated(jobId, itemId, progress, status) {}
            }
        }

        private fun createBedsideCallback(
            binaryMessenger: BinaryMessenger,
        ): (BedsideModeStatus) -> Unit {
            val progressApi = BatchQueueProgressApi(binaryMessenger)
            return { status ->
                progressApi.onBedsideModeChanged(status) {}
            }
        }

        private fun createTrashRequiredCallback(
            binaryMessenger: BinaryMessenger,
        ): (String, Long) -> Unit {
            val progressApi = BatchQueueProgressApi(binaryMessenger)
            return { jobId, pendingCount ->
                progressApi.onTrashConfirmationRequired(jobId, pendingCount) {}
            }
        }
    }
}
