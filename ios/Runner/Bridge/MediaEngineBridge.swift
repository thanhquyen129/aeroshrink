import Flutter
import Foundation

/// Pigeon HostApi bridge connecting Flutter to native iOS `StorageGuard` and `ThermalMonitor`.
final class MediaEngineBridge: MediaEngineHostApi {
    private let storageGuard: StorageGuard
    private let thermalMonitor: ThermalMonitor
    private let onThermalLevelChanged: (DeviceThermalLevel) -> Void
    private let dispatchThermalToMain: Bool
    private let fileManager: FileManager
    private let clockProvider: () -> Date

    private let stateLock = NSLock()
    private var cancelledTaskIds = Set<String>()
    private var isDisposed = false

    convenience init(binaryMessenger: FlutterBinaryMessenger) {
        let progressApi = MediaEngineProgressApi(binaryMessenger: binaryMessenger)
        self.init(
            storageGuard: StorageGuard(),
            thermalMonitor: ThermalMonitor(),
            onThermalLevelChanged: { level in
                progressApi.onThermalLevelChanged(level: level) { _ in }
            },
            dispatchThermalToMain: true
        )
    }

    init(
        storageGuard: StorageGuard,
        thermalMonitor: ThermalMonitor,
        onThermalLevelChanged: @escaping (DeviceThermalLevel) -> Void,
        dispatchThermalToMain: Bool = false,
        fileManager: FileManager = .default,
        clockProvider: @escaping () -> Date = { Date() }
    ) {
        self.storageGuard = storageGuard
        self.thermalMonitor = thermalMonitor
        self.onThermalLevelChanged = onThermalLevelChanged
        self.dispatchThermalToMain = dispatchThermalToMain
        self.fileManager = fileManager
        self.clockProvider = clockProvider
    }

    deinit {
        dispose()
    }

    func start() {
        stateLock.lock()
        let disposed = isDisposed
        stateLock.unlock()
        guard !disposed else { return }

        _ = storageGuard.sweepOrphanedTempFiles()
        thermalMonitor.startListening { [weak self] level in
            guard let self = self else { return }
            let deliver = { [weak self] in
                guard let self = self else { return }
                self.stateLock.lock()
                let currentlyDisposed = self.isDisposed
                self.stateLock.unlock()
                if !currentlyDisposed {
                    self.onThermalLevelChanged(level)
                }
            }
            if self.dispatchThermalToMain {
                DispatchQueue.main.async(execute: deliver)
            } else {
                deliver()
            }
        }
    }

    func dispose() {
        stateLock.lock()
        let shouldDispose = !isDisposed
        isDisposed = true
        cancelledTaskIds.removeAll()
        stateLock.unlock()

        if shouldDispose {
            thermalMonitor.stopListening()
        }
    }

    func compressMedia(
        request: CompressionRequest,
        completion: @escaping (Result<CompressionResult, Error>) -> Void
    ) {
        let startedAt = clockProvider()
        autoreleasepool {
            defer {
                _ = try? storageGuard.cleanupTaskFiles(taskId: request.taskId)
            }

            if consumeCancellation(taskId: request.taskId) {
                completion(.success(
                    CompressionResult(
                        taskId: request.taskId,
                        status: .cancelled,
                        originalSizeBytes: 0,
                        compressedSizeBytes: 0,
                        durationMs: elapsedMs(since: startedAt),
                        errorCode: .none,
                        outputTempPath: nil,
                        outputMimeType: nil,
                        errorMessage: "Task was cancelled before execution."
                    )
                ))
                return
            }

            let trimmedPath = request.inputPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedPath.isEmpty else {
                completion(.success(
                    failedResult(
                        taskId: request.taskId,
                        originalSizeBytes: 0,
                        durationMs: elapsedMs(since: startedAt),
                        errorCode: .corruptedInput,
                        errorMessage: "Input file path is empty."
                    )
                ))
                return
            }

            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: trimmedPath, isDirectory: &isDir),
                  !isDir.boolValue else {
                completion(.success(
                    failedResult(
                        taskId: request.taskId,
                        originalSizeBytes: 0,
                        durationMs: elapsedMs(since: startedAt),
                        errorCode: .corruptedInput,
                        errorMessage: "Input media file does not exist: \(trimmedPath)"
                    )
                ))
                return
            }

            let originalSizeBytes: Int64
            do {
                let attrs = try fileManager.attributesOfItem(atPath: trimmedPath)
                let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                guard fileManager.isReadableFile(atPath: trimmedPath) else {
                    completion(.success(
                        failedResult(
                            taskId: request.taskId,
                            originalSizeBytes: 0,
                            durationMs: elapsedMs(since: startedAt),
                            errorCode: .permissionDenied,
                            errorMessage: "Permission denied reading input media file."
                        )
                    ))
                    return
                }
                originalSizeBytes = size
            } catch let nsError as NSError {
                let errorCode: CompressionErrorCode = nsError.code == NSFileReadNoPermissionError
                    ? .permissionDenied
                    : .corruptedInput
                completion(.success(
                    failedResult(
                        taskId: request.taskId,
                        originalSizeBytes: 0,
                        durationMs: elapsedMs(since: startedAt),
                        errorCode: errorCode,
                        errorMessage: nsError.localizedDescription
                    )
                ))
                return
            }

            guard originalSizeBytes > 0 else {
                completion(.success(
                    failedResult(
                        taskId: request.taskId,
                        originalSizeBytes: 0,
                        durationMs: elapsedMs(since: startedAt),
                        errorCode: .corruptedInput,
                        errorMessage: "Input media file is empty (0 bytes)."
                    )
                ))
                return
            }

            let preflight = storageGuard.checkPreflight(inputFileSizeBytes: originalSizeBytes)
            guard preflight.hasEnoughSpace else {
                completion(.success(
                    failedResult(
                        taskId: request.taskId,
                        originalSizeBytes: originalSizeBytes,
                        durationMs: elapsedMs(since: startedAt),
                        errorCode: .insufficientStorage,
                        errorMessage: "Insufficient storage: need > \(preflight.requiredBytes) bytes, available \(preflight.availableBytes) bytes."
                    )
                ))
                return
            }

            if consumeCancellation(taskId: request.taskId) {
                completion(.success(
                    CompressionResult(
                        taskId: request.taskId,
                        status: .cancelled,
                        originalSizeBytes: originalSizeBytes,
                        compressedSizeBytes: 0,
                        durationMs: elapsedMs(since: startedAt),
                        errorCode: .none,
                        outputTempPath: nil,
                        outputMimeType: nil,
                        errorMessage: "Task cancelled."
                    )
                ))
                return
            }

            completion(.success(
                failedResult(
                    taskId: request.taskId,
                    originalSizeBytes: originalSizeBytes,
                    durationMs: elapsedMs(since: startedAt),
                    errorCode: .unsupportedCodec,
                    errorMessage: "Hardware \(request.mediaType) compression engine will be enabled in Prompts 01 & 02."
                )
            ))
        }
    }

    func cancelTask(taskId: String) throws {
        guard !taskId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        stateLock.lock()
        cancelledTaskIds.insert(taskId)
        stateLock.unlock()
        _ = try? storageGuard.cleanupTaskFiles(taskId: taskId)
    }

    func checkStoragePreflight(inputFileSizeBytes: Int64) throws -> StorageCheckResult {
        return storageGuard.checkPreflight(inputFileSizeBytes: inputFileSizeBytes)
    }

    func getThermalLevel() throws -> DeviceThermalLevel {
        return thermalMonitor.currentThermalLevel()
    }

    func cleanupAllTempFiles() throws -> Int64 {
        return storageGuard.cleanupAllTempFiles()
    }

    private func consumeCancellation(taskId: String) -> Bool {
        stateLock.lock()
        let wasCancelled = cancelledTaskIds.remove(taskId) != nil
        stateLock.unlock()
        return wasCancelled
    }

    private func elapsedMs(since startDate: Date) -> Int64 {
        return max(0, Int64(clockProvider().timeIntervalSince(startDate) * 1000))
    }

    private func failedResult(
        taskId: String,
        originalSizeBytes: Int64,
        durationMs: Int64,
        errorCode: CompressionErrorCode,
        errorMessage: String
    ) -> CompressionResult {
        return CompressionResult(
            taskId: taskId,
            status: .failed,
            originalSizeBytes: originalSizeBytes,
            compressedSizeBytes: 0,
            durationMs: durationMs,
            errorCode: errorCode,
            outputTempPath: nil,
            outputMimeType: nil,
            errorMessage: errorMessage
        )
    }
}
