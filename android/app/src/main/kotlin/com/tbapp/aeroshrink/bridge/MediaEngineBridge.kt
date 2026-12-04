package com.tbapp.aeroshrink.bridge

import android.content.Context
import android.os.Handler
import android.os.Looper
import com.tbapp.aeroshrink.engine.common.AeroShrinkEngineContainer
import com.tbapp.aeroshrink.engine.common.StorageGuard
import com.tbapp.aeroshrink.engine.common.ThermalMonitor
import com.tbapp.aeroshrink.engine.image.ImageConcurrencyLimiter
import com.tbapp.aeroshrink.engine.image.PerceptualImageCompressor
import com.tbapp.aeroshrink.engine.image.ThermalThrottledException
import com.tbapp.aeroshrink.engine.video.HardwareVideoCompressor
import com.tbapp.aeroshrink.engine.video.VideoConcurrencyGate
import io.flutter.plugin.common.BinaryMessenger
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Pigeon HostApi bridge connecting Flutter to native `StorageGuard`, `ThermalMonitor`,
 * `PerceptualImageCompressor`, and Media3-backed `HardwareVideoCompressor`.
 */
class MediaEngineBridge(
    private val storageGuard: StorageGuard,
    private val thermalMonitor: ThermalMonitor,
    private val onThermalLevelChanged: (DeviceThermalLevel) -> Unit,
    private val onProgressChanged: (String, Double) -> Unit = { _, _ -> },
    private val imageCompressor: PerceptualImageCompressor = PerceptualImageCompressor(storageGuard),
    private val imageConcurrencyLimiter: ImageConcurrencyLimiter = ImageConcurrencyLimiter(
        thermalLevelProvider = { thermalMonitor.currentThermalLevel() },
    ),
    private val videoCompressor: HardwareVideoCompressor = HardwareVideoCompressor(
        storageGuard = storageGuard,
        thermalMonitor = thermalMonitor,
    ),
    private val videoConcurrencyGate: VideoConcurrencyGate = VideoConcurrencyGate(thermalMonitor),
    private val backgroundDispatcher: CoroutineDispatcher = Dispatchers.IO,
    private val clockMillis: () -> Long = { System.currentTimeMillis() },
    private val mainHandler: Handler? = null,
    private val ownsSharedResources: Boolean = true,
    private val sharedContainer: AeroShrinkEngineContainer? = null,
) : MediaEngineHostApi {

    constructor(
        applicationContext: Context,
        binaryMessenger: BinaryMessenger,
    ) : this(
        appContext = applicationContext.applicationContext,
        binaryMessenger = binaryMessenger,
    )

    constructor(
        container: AeroShrinkEngineContainer,
        binaryMessenger: BinaryMessenger,
    ) : this(
        storageGuard = container.storageGuard,
        thermalMonitor = container.thermalMonitor,
        onThermalLevelChanged = createProgressThermalCallback(binaryMessenger),
        onProgressChanged = createProgressUpdateCallback(binaryMessenger),
        imageCompressor = container.imageCompressor,
        imageConcurrencyLimiter = container.imageConcurrencyLimiter,
        videoCompressor = container.videoCompressor,
        videoConcurrencyGate = container.videoConcurrencyGate,
        mainHandler = Handler(Looper.getMainLooper()),
        ownsSharedResources = false,
        sharedContainer = container,
    )

    private constructor(
        appContext: Context,
        binaryMessenger: BinaryMessenger,
        guard: StorageGuard = StorageGuard(appContext.cacheDir),
        thermal: ThermalMonitor = ThermalMonitor(appContext),
    ) : this(
        storageGuard = guard,
        thermalMonitor = thermal,
        onThermalLevelChanged = createProgressThermalCallback(binaryMessenger),
        onProgressChanged = createProgressUpdateCallback(binaryMessenger),
        videoCompressor = HardwareVideoCompressor(
            applicationContext = appContext,
            storageGuard = guard,
            thermalMonitor = thermal,
        ),
        videoConcurrencyGate = VideoConcurrencyGate(thermal),
        mainHandler = Handler(Looper.getMainLooper()),
    )

    private val cancelledTaskIds = ConcurrentHashMap.newKeySet<String>()
    private val disposed = AtomicBoolean(false)
    private val bridgeScope = CoroutineScope(SupervisorJob() + backgroundDispatcher)
    private val sharedThermalListener: (DeviceThermalLevel) -> Unit = { level ->
        if (!disposed.get()) {
            dispatchToMain {
                onThermalLevelChanged(level)
            }
        }
    }

    fun start() {
        if (disposed.get()) {
            return
        }
        val container = sharedContainer
        if (container != null) {
            container.addThermalListener(sharedThermalListener)
            return
        }
        runCatching { storageGuard.sweepOrphanedTempFiles() }
        thermalMonitor.startListening { level ->
            if (disposed.get()) {
                return@startListening
            }
            bridgeScope.launch {
                imageConcurrencyLimiter.refreshThermalPolicy()
            }
            dispatchToMain {
                onThermalLevelChanged(level)
            }
        }
    }

    fun dispose() {
        if (disposed.compareAndSet(false, true)) {
            sharedContainer?.removeThermalListener(sharedThermalListener)
            if (ownsSharedResources) {
                thermalMonitor.stopListening()
                videoCompressor.dispose()
            }
            cancelledTaskIds.clear()
            bridgeScope.cancel()
        }
    }

    override fun compressMedia(
        request: CompressionRequest,
        callback: (Result<CompressionResult>) -> Unit,
    ) {
        val startedAtMs = clockMillis()

        if (cancelledTaskIds.remove(request.taskId)) {
            runCatching { storageGuard.cleanupTaskFiles(request.taskId) }
            callback(
                Result.success(
                    cancelledResult(
                        taskId = request.taskId,
                        originalSizeBytes = 0L,
                        durationMs = elapsedSince(startedAtMs),
                        message = "Task was cancelled before execution.",
                    ),
                ),
            )
            return
        }

        if (request.inputPath.isBlank()) {
            callback(
                Result.success(
                    failedResult(
                        taskId = request.taskId,
                        originalSizeBytes = 0L,
                        durationMs = elapsedSince(startedAtMs),
                        errorCode = CompressionErrorCode.CORRUPTED_INPUT,
                        errorMessage = "Input file path is blank.",
                    ),
                ),
            )
            return
        }

        val inputFile = File(request.inputPath)
        val originalSizeBytes: Long
        try {
            if (!inputFile.exists() || !inputFile.isFile) {
                callback(
                    Result.success(
                        failedResult(
                            taskId = request.taskId,
                            originalSizeBytes = 0L,
                            durationMs = elapsedSince(startedAtMs),
                            errorCode = CompressionErrorCode.CORRUPTED_INPUT,
                            errorMessage = "Input file does not exist or is not a file: ${request.inputPath}",
                        ),
                    ),
                )
                return
            }
            if (!inputFile.canRead()) {
                callback(
                    Result.success(
                        failedResult(
                            taskId = request.taskId,
                            originalSizeBytes = 0L,
                            durationMs = elapsedSince(startedAtMs),
                            errorCode = CompressionErrorCode.PERMISSION_DENIED,
                            errorMessage = "Permission denied reading input file: ${request.inputPath}",
                        ),
                    ),
                )
                return
            }
            originalSizeBytes = inputFile.length()
        } catch (securityException: SecurityException) {
            callback(
                Result.success(
                    failedResult(
                        taskId = request.taskId,
                        originalSizeBytes = 0L,
                        durationMs = elapsedSince(startedAtMs),
                        errorCode = CompressionErrorCode.PERMISSION_DENIED,
                        errorMessage = securityException.message ?: "Permission denied reading input file.",
                    ),
                ),
            )
            return
        }

        if (originalSizeBytes <= 0L) {
            callback(
                Result.success(
                    failedResult(
                        taskId = request.taskId,
                        originalSizeBytes = 0L,
                        durationMs = elapsedSince(startedAtMs),
                        errorCode = CompressionErrorCode.CORRUPTED_INPUT,
                        errorMessage = "Input file is empty (0 bytes).",
                    ),
                ),
            )
            return
        }

        val preflight = storageGuard.checkPreflight(originalSizeBytes)
        if (!preflight.hasEnoughSpace) {
            callback(
                Result.success(
                    failedResult(
                        taskId = request.taskId,
                        originalSizeBytes = originalSizeBytes,
                        durationMs = elapsedSince(startedAtMs),
                        errorCode = CompressionErrorCode.INSUFFICIENT_STORAGE,
                        errorMessage = "Insufficient free space: need > ${preflight.requiredBytes} bytes, available ${preflight.availableBytes} bytes.",
                    ),
                ),
            )
            return
        }

        if (request.mediaType == MediaType.VIDEO) {
            compressVideo(request, originalSizeBytes, startedAtMs, callback)
            return
        }

        bridgeScope.launch {
            var keepOutput = false
            try {
                val result = imageConcurrencyLimiter.withPermit(
                    isCancelled = { cancelledTaskIds.contains(request.taskId) || disposed.get() },
                ) {
                    imageCompressor.compress(
                        request = request,
                        originalSizeBytes = originalSizeBytes,
                        isCancelled = { cancelledTaskIds.contains(request.taskId) || disposed.get() },
                        onProgress = { progress ->
                            dispatchToMain {
                                onProgressChanged(request.taskId, progress)
                            }
                        },
                    )
                }

                // Final atomic cancellation race guard immediately before delivering SUCCESS.
                if (result.status == CompressionStatus.SUCCESS &&
                    (cancelledTaskIds.remove(request.taskId) || disposed.get())
                ) {
                    result.outputTempPath?.let { path -> runCatching { File(path).delete() } }
                    runCatching { storageGuard.cleanupTaskFiles(request.taskId) }
                    deliverResult(
                        callback,
                        cancelledResult(
                            taskId = request.taskId,
                            originalSizeBytes = originalSizeBytes,
                            durationMs = elapsedSince(startedAtMs),
                            message = "Task cancelled prior to commit.",
                        ),
                    )
                    return@launch
                }

                if (result.status == CompressionStatus.SUCCESS) {
                    keepOutput = true
                }
                deliverResult(callback, result)
            } catch (_: ThermalThrottledException) {
                deliverResult(
                    callback,
                    CompressionResult(
                        taskId = request.taskId,
                        status = CompressionStatus.THERMAL_PAUSED,
                        originalSizeBytes = originalSizeBytes,
                        compressedSizeBytes = 0L,
                        durationMs = elapsedSince(startedAtMs),
                        errorCode = CompressionErrorCode.THERMAL_THROTTLED,
                        outputTempPath = null,
                        outputMimeType = null,
                        errorMessage = "Paused image compression due to severe device thermal state.",
                    ),
                )
            } catch (_: CancellationException) {
                cancelledTaskIds.remove(request.taskId)
                deliverResult(
                    callback,
                    cancelledResult(
                        taskId = request.taskId,
                        originalSizeBytes = originalSizeBytes,
                        durationMs = elapsedSince(startedAtMs),
                        message = "Task cancelled.",
                    ),
                )
            } catch (oom: OutOfMemoryError) {
                deliverResult(
                    callback,
                    failedResult(
                        taskId = request.taskId,
                        originalSizeBytes = originalSizeBytes,
                        durationMs = elapsedSince(startedAtMs),
                        errorCode = CompressionErrorCode.UNKNOWN,
                        errorMessage = oom.message ?: "Out of memory during image compression.",
                    ),
                )
            } catch (t: Throwable) {
                deliverResult(
                    callback,
                    failedResult(
                        taskId = request.taskId,
                        originalSizeBytes = originalSizeBytes,
                        durationMs = elapsedSince(startedAtMs),
                        errorCode = CompressionErrorCode.UNKNOWN,
                        errorMessage = t.message ?: "Unexpected image compression error.",
                    ),
                )
            } finally {
                if (!keepOutput) {
                    runCatching { storageGuard.cleanupTaskFiles(request.taskId) }
                }
                cancelledTaskIds.remove(request.taskId)
            }
        }
    }

    private fun compressVideo(
        request: CompressionRequest,
        originalSizeBytes: Long,
        startedAtMs: Long,
        callback: (Result<CompressionResult>) -> Unit,
    ) {
        if (disposed.get()) {
            runCatching { storageGuard.cleanupTaskFiles(request.taskId) }
            deliverResult(
                callback,
                cancelledResult(
                    taskId = request.taskId,
                    originalSizeBytes = originalSizeBytes,
                    durationMs = elapsedSince(startedAtMs),
                    message = "Engine bridge is disposed.",
                ),
            )
            return
        }

        if (!videoConcurrencyGate.tryAcquire(request.taskId)) {
            runCatching { storageGuard.cleanupTaskFiles(request.taskId) }
            deliverResult(
                callback,
                failedResult(
                    taskId = request.taskId,
                    originalSizeBytes = originalSizeBytes,
                    durationMs = elapsedSince(startedAtMs),
                    errorCode = CompressionErrorCode.HARDWARE_ENCODER_BUSY,
                    errorMessage = "Hardware video encoder is busy with another active task.",
                ),
            )
            return
        }

        val job = bridgeScope.launch {
            var keepOutput = false
            try {
                if (videoConcurrencyGate.isThermalSevereOrCritical()) {
                    deliverResult(
                        callback,
                        CompressionResult(
                            taskId = request.taskId,
                            status = CompressionStatus.THERMAL_PAUSED,
                            originalSizeBytes = originalSizeBytes,
                            compressedSizeBytes = 0L,
                            durationMs = elapsedSince(startedAtMs),
                            errorCode = CompressionErrorCode.THERMAL_THROTTLED,
                            outputTempPath = null,
                            outputMimeType = null,
                            errorMessage = "Paused hardware video compression due to severe device thermal state.",
                        ),
                    )
                    return@launch
                }

                val result = videoCompressor.compress(
                    request = request,
                    originalSizeBytes = originalSizeBytes,
                    isCancelled = { cancelledTaskIds.contains(request.taskId) || disposed.get() },
                    onProgress = { progress ->
                        dispatchToMain {
                            onProgressChanged(request.taskId, progress)
                        }
                    },
                )

                // Final atomic cancellation race guard immediately before delivering SUCCESS.
                if (result.status == CompressionStatus.SUCCESS &&
                    (cancelledTaskIds.remove(request.taskId) || disposed.get())
                ) {
                    result.outputTempPath?.let { path -> runCatching { File(path).delete() } }
                    runCatching { storageGuard.cleanupTaskFiles(request.taskId) }
                    deliverResult(
                        callback,
                        cancelledResult(
                            taskId = request.taskId,
                            originalSizeBytes = originalSizeBytes,
                            durationMs = elapsedSince(startedAtMs),
                            message = "Task cancelled prior to commit.",
                        ),
                    )
                    return@launch
                }

                if (result.status == CompressionStatus.SUCCESS) {
                    keepOutput = true
                }
                deliverResult(callback, result)
            } catch (_: CancellationException) {
                cancelledTaskIds.remove(request.taskId)
                deliverResult(
                    callback,
                    cancelledResult(
                        taskId = request.taskId,
                        originalSizeBytes = originalSizeBytes,
                        durationMs = elapsedSince(startedAtMs),
                        message = "Video compression cancelled.",
                    ),
                )
            } catch (oom: OutOfMemoryError) {
                deliverResult(
                    callback,
                    failedResult(
                        taskId = request.taskId,
                        originalSizeBytes = originalSizeBytes,
                        durationMs = elapsedSince(startedAtMs),
                        errorCode = CompressionErrorCode.UNKNOWN,
                        errorMessage = oom.message ?: "Out of memory during video compression.",
                    ),
                )
            } catch (t: Throwable) {
                deliverResult(
                    callback,
                    failedResult(
                        taskId = request.taskId,
                        originalSizeBytes = originalSizeBytes,
                        durationMs = elapsedSince(startedAtMs),
                        errorCode = CompressionErrorCode.UNKNOWN,
                        errorMessage = t.message ?: "Unexpected video compression error.",
                    ),
                )
            } finally {
                videoConcurrencyGate.release(request.taskId)
                if (!keepOutput) {
                    runCatching { storageGuard.cleanupTaskFiles(request.taskId) }
                }
                cancelledTaskIds.remove(request.taskId)
            }
        }
        job.invokeOnCompletion {
            videoConcurrencyGate.release(request.taskId)
        }
    }

    override fun cancelTask(taskId: String) {
        if (taskId.isNotBlank()) {
            cancelledTaskIds.add(taskId)
            videoCompressor.cancel(taskId)
            runCatching { storageGuard.cleanupTaskFiles(taskId) }
        }
    }

    override fun checkStoragePreflight(inputFileSizeBytes: Long): StorageCheckResult {
        return storageGuard.checkPreflight(inputFileSizeBytes)
    }

    override fun getThermalLevel(): DeviceThermalLevel {
        return thermalMonitor.currentThermalLevel()
    }

    override fun cleanupAllTempFiles(): Long {
        return storageGuard.cleanupAllTempFiles()
    }

    private fun deliverResult(
        callback: (Result<CompressionResult>) -> Unit,
        result: CompressionResult,
    ) {
        val handler = mainHandler
        if (handler != null) {
            handler.post {
                callback(Result.success(result))
            }
        } else {
            callback(Result.success(result))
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

    private fun elapsedSince(startedAtMs: Long): Long {
        return (clockMillis() - startedAtMs).coerceAtLeast(0L)
    }

    private fun cancelledResult(
        taskId: String,
        originalSizeBytes: Long,
        durationMs: Long,
        message: String,
    ): CompressionResult {
        return CompressionResult(
            taskId = taskId,
            status = CompressionStatus.CANCELLED,
            originalSizeBytes = originalSizeBytes,
            compressedSizeBytes = 0L,
            durationMs = durationMs,
            errorCode = CompressionErrorCode.NONE,
            outputTempPath = null,
            outputMimeType = null,
            errorMessage = message,
        )
    }

    private fun failedResult(
        taskId: String,
        originalSizeBytes: Long,
        durationMs: Long,
        errorCode: CompressionErrorCode,
        errorMessage: String,
    ): CompressionResult {
        return CompressionResult(
            taskId = taskId,
            status = CompressionStatus.FAILED,
            originalSizeBytes = originalSizeBytes,
            compressedSizeBytes = 0L,
            durationMs = durationMs,
            errorCode = errorCode,
            outputTempPath = null,
            outputMimeType = null,
            errorMessage = errorMessage,
        )
    }

    companion object {
        private fun createProgressThermalCallback(
            binaryMessenger: BinaryMessenger,
        ): (DeviceThermalLevel) -> Unit {
            val progressApi = MediaEngineProgressApi(binaryMessenger)
            return { level ->
                progressApi.onThermalLevelChanged(level) {}
            }
        }

        private fun createProgressUpdateCallback(
            binaryMessenger: BinaryMessenger,
        ): (String, Double) -> Unit {
            val progressApi = MediaEngineProgressApi(binaryMessenger)
            return { taskId, progress ->
                progressApi.onProgress(taskId, progress) {}
            }
        }
    }
}
