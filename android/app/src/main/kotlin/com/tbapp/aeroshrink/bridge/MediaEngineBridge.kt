package com.tbapp.aeroshrink.bridge

import android.content.Context
import android.os.Handler
import android.os.Looper
import com.tbapp.aeroshrink.engine.common.StorageGuard
import com.tbapp.aeroshrink.engine.common.ThermalMonitor
import io.flutter.plugin.common.BinaryMessenger
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Pigeon HostApi bridge connecting Flutter to native `StorageGuard` and `ThermalMonitor`.
 */
class MediaEngineBridge(
    private val storageGuard: StorageGuard,
    private val thermalMonitor: ThermalMonitor,
    private val onThermalLevelChanged: (DeviceThermalLevel) -> Unit,
    private val clockMillis: () -> Long = { System.currentTimeMillis() },
    private val mainHandler: Handler? = null,
) : MediaEngineHostApi {

    constructor(
        applicationContext: Context,
        binaryMessenger: BinaryMessenger,
    ) : this(
        storageGuard = StorageGuard(applicationContext.applicationContext.cacheDir),
        thermalMonitor = ThermalMonitor(applicationContext.applicationContext),
        onThermalLevelChanged = createProgressThermalCallback(binaryMessenger),
        mainHandler = Handler(Looper.getMainLooper()),
    )

    private val cancelledTaskIds = ConcurrentHashMap.newKeySet<String>()
    private val disposed = AtomicBoolean(false)

    fun start() {
        if (disposed.get()) {
            return
        }
        runCatching { storageGuard.sweepOrphanedTempFiles() }
        thermalMonitor.startListening { level ->
            if (disposed.get()) {
                return@startListening
            }
            val handler = mainHandler
            if (handler != null) {
                handler.post {
                    if (!disposed.get()) {
                        onThermalLevelChanged(level)
                    }
                }
            } else {
                onThermalLevelChanged(level)
            }
        }
    }

    fun dispose() {
        if (disposed.compareAndSet(false, true)) {
            thermalMonitor.stopListening()
            cancelledTaskIds.clear()
        }
    }

    override fun compressMedia(
        request: CompressionRequest,
        callback: (Result<CompressionResult>) -> Unit,
    ) {
        val startedAtMs = clockMillis()
        try {
            if (cancelledTaskIds.remove(request.taskId)) {
                callback(
                    Result.success(
                        CompressionResult(
                            taskId = request.taskId,
                            status = CompressionStatus.CANCELLED,
                            originalSizeBytes = 0L,
                            compressedSizeBytes = 0L,
                            durationMs = elapsedSince(startedAtMs),
                            errorCode = CompressionErrorCode.NONE,
                            outputTempPath = null,
                            outputMimeType = null,
                            errorMessage = "Task was cancelled before execution.",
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

            if (cancelledTaskIds.remove(request.taskId)) {
                callback(
                    Result.success(
                        CompressionResult(
                            taskId = request.taskId,
                            status = CompressionStatus.CANCELLED,
                            originalSizeBytes = originalSizeBytes,
                            compressedSizeBytes = 0L,
                            durationMs = elapsedSince(startedAtMs),
                            errorCode = CompressionErrorCode.NONE,
                            outputTempPath = null,
                            outputMimeType = null,
                            errorMessage = "Task cancelled.",
                        ),
                    ),
                )
                return
            }

            callback(
                Result.success(
                    failedResult(
                        taskId = request.taskId,
                        originalSizeBytes = originalSizeBytes,
                        durationMs = elapsedSince(startedAtMs),
                        errorCode = CompressionErrorCode.UNSUPPORTED_CODEC,
                        errorMessage = "Hardware ${request.mediaType.name.lowercase()} engine will be enabled in Prompts 01 & 02.",
                    ),
                ),
            )
        } finally {
            runCatching { storageGuard.cleanupTaskFiles(request.taskId) }
        }
    }

    override fun cancelTask(taskId: String) {
        if (taskId.isNotBlank()) {
            cancelledTaskIds.add(taskId)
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

    private fun elapsedSince(startedAtMs: Long): Long {
        return (clockMillis() - startedAtMs).coerceAtLeast(0L)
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
    }
}
