package com.tbapp.aeroshrink.engine.common

import android.content.Context
import com.tbapp.aeroshrink.bridge.DeviceThermalLevel
import com.tbapp.aeroshrink.bridge.TrashConfirmationHostRegistry
import com.tbapp.aeroshrink.engine.image.ImageConcurrencyLimiter
import com.tbapp.aeroshrink.engine.image.PerceptualImageCompressor
import com.tbapp.aeroshrink.engine.queue.AndroidBatchInputSourceResolver
import com.tbapp.aeroshrink.engine.queue.AndroidGalleryCommitter
import com.tbapp.aeroshrink.engine.queue.BatchQueueCoordinator
import com.tbapp.aeroshrink.engine.queue.BatchQueueDatabase
import com.tbapp.aeroshrink.engine.queue.BatchSlotController
import com.tbapp.aeroshrink.engine.queue.BatchThermalController
import com.tbapp.aeroshrink.engine.queue.Phase1BatchMediaCompressor
import com.tbapp.aeroshrink.engine.video.HardwareVideoCompressor
import com.tbapp.aeroshrink.engine.video.VideoConcurrencyGate
import com.tbapp.aeroshrink.service.BatchProcessingService
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import java.util.concurrent.CopyOnWriteArraySet
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Single process-scoped dependency container holding shared native media engine instances
 * so single-file calls (`MediaEngineBridge`), foreground batch execution (`BatchQueueCoordinator`),
 * and background `OvernightShrinkWorker` strictly share one `StorageGuard`, one `ThermalMonitor`,
 * one `ImageConcurrencyLimiter`, and one `VideoConcurrencyGate`.
 */
class AeroShrinkEngineContainer private constructor(
    applicationContext: Context,
) {
    private val appContext: Context = applicationContext.applicationContext
    private val containerScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val thermalListeners = CopyOnWriteArraySet<(DeviceThermalLevel) -> Unit>()
    private val thermalMonitorStarted = AtomicBoolean(false)

    val storageGuard: StorageGuard = StorageGuard(appContext.cacheDir)
    val thermalMonitor: ThermalMonitor = ThermalMonitor(appContext)
    val imageCompressor: PerceptualImageCompressor = PerceptualImageCompressor(storageGuard)
    val imageConcurrencyLimiter: ImageConcurrencyLimiter = ImageConcurrencyLimiter(
        thermalLevelProvider = { thermalMonitor.currentThermalLevel() },
    )
    val videoCompressor: HardwareVideoCompressor = HardwareVideoCompressor(
        applicationContext = appContext,
        storageGuard = storageGuard,
        thermalMonitor = thermalMonitor,
    )
    val videoConcurrencyGate: VideoConcurrencyGate = VideoConcurrencyGate(thermalMonitor)

    val batchQueueDatabase: BatchQueueDatabase = BatchQueueDatabase(appContext)
    val trashHostRegistry: TrashConfirmationHostRegistry = TrashConfirmationHostRegistry()
    val galleryCommitter: AndroidGalleryCommitter = AndroidGalleryCommitter(
        applicationContext = appContext,
        trashHostRegistry = trashHostRegistry,
    )
    val thermalController: BatchThermalController = BatchThermalController(
        thermalLevelProvider = { thermalMonitor.currentThermalLevel() },
    )
    val slotController: BatchSlotController = BatchSlotController(
        imageConcurrencyLimiter = imageConcurrencyLimiter,
        videoConcurrencyGate = videoConcurrencyGate,
    )
    val batchQueueCoordinator: BatchQueueCoordinator = BatchQueueCoordinator(
        database = batchQueueDatabase,
        storageGuard = storageGuard,
        thermalController = thermalController,
        slotController = slotController,
        mediaCompressor = Phase1BatchMediaCompressor(
            imageCompressor = imageCompressor,
            videoCompressor = videoCompressor,
        ),
        galleryCommitter = galleryCommitter,
        inputResolver = AndroidBatchInputSourceResolver(appContext),
        serviceHooks = BatchProcessingService.createServiceHooks(appContext),
    )

    fun ensureThermalListeningStarted() {
        if (thermalMonitorStarted.compareAndSet(false, true)) {
            thermalMonitor.startListening { level ->
                containerScope.launch {
                    imageConcurrencyLimiter.refreshThermalPolicy()
                    slotController.notifyPolicyChanged()
                }
                for (listener in thermalListeners) {
                    runCatching { listener(level) }
                }
            }
        }
    }

    fun addThermalListener(listener: (DeviceThermalLevel) -> Unit) {
        thermalListeners.add(listener)
        ensureThermalListeningStarted()
    }

    fun removeThermalListener(listener: (DeviceThermalLevel) -> Unit) {
        thermalListeners.remove(listener)
    }

    companion object {
        @Volatile
        private var instance: AeroShrinkEngineContainer? = null

        fun getInstance(context: Context): AeroShrinkEngineContainer {
            val existing = instance
            if (existing != null) return existing
            return synchronized(this) {
                instance ?: AeroShrinkEngineContainer(context.applicationContext).also { created ->
                    instance = created
                }
            }
        }

        internal fun resetForTesting() {
            synchronized(this) {
                val existing = instance
                instance = null
                if (existing != null) {
                    runCatching { existing.batchQueueCoordinator.dispose() }
                    runCatching { existing.batchQueueDatabase.close() }
                    runCatching { existing.thermalMonitor.stopListening() }
                    runCatching { existing.videoCompressor.dispose() }
                }
            }
        }
    }
}
