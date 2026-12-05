import Flutter
import Foundation

/// Pigeon HostApi bridge connecting Flutter to native iOS `StorageGuard`, `ThermalMonitor`,
/// `PerceptualImageCompressor`, and `HardwareVideoCompressor`.
final class MediaEngineBridge: MediaEngineHostApi, @unchecked Sendable {
    private let storageGuard: StorageGuard
    private let thermalMonitor: ThermalMonitor
    private let onThermalLevelChanged: (DeviceThermalLevel) -> Void
    private let onProgressChanged: (String, Double) -> Void
    private let imageCompressor: PerceptualImageCompressor
    private let imageConcurrencyLimiter: ImageConcurrencyLimiter
    private let videoCompressor: HardwareVideoCompressor
    private let videoConcurrencyGate: VideoConcurrencyGate
    private let dispatchToMain: Bool
    private let ownsSharedResources: Bool
    private let fileManager: FileManager
    private let clockProvider: () -> Date
    private let workerQueue = DispatchQueue(
        label: "com.tbapp.aeroshrink.image.worker",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private let stateLock = NSLock()
    private var cancelledTaskIds = Set<String>()
    private var activeVideoTaskIds = Set<String>()
    private var isDisposed = false

    convenience init(
        binaryMessenger: FlutterBinaryMessenger,
        container: AeroShrinkEngineContainer = .shared
    ) {
        let progressApi = MediaEngineProgressApi(binaryMessenger: binaryMessenger)
        self.init(
            storageGuard: container.storageGuard,
            thermalMonitor: container.thermalMonitor,
            onThermalLevelChanged: { level in
                progressApi.onThermalLevelChanged(level: level) { _ in }
            },
            onProgressChanged: { taskId, progress in
                progressApi.onProgress(taskId: taskId, progress: progress) { _ in }
            },
            imageCompressor: container.imageCompressor,
            imageConcurrencyLimiter: container.imageConcurrencyLimiter,
            videoCompressor: container.videoCompressor,
            videoConcurrencyGate: container.videoConcurrencyGate,
            dispatchToMain: true,
            ownsSharedResources: false
        )
    }

    init(
        storageGuard: StorageGuard,
        thermalMonitor: ThermalMonitor,
        onThermalLevelChanged: @escaping (DeviceThermalLevel) -> Void,
        onProgressChanged: @escaping (String, Double) -> Void = { _, _ in },
        imageCompressor: PerceptualImageCompressor? = nil,
        imageConcurrencyLimiter: ImageConcurrencyLimiter? = nil,
        videoCompressor: HardwareVideoCompressor? = nil,
        videoConcurrencyGate: VideoConcurrencyGate? = nil,
        dispatchToMain: Bool = false,
        ownsSharedResources: Bool = true,
        fileManager: FileManager = .default,
        clockProvider: @escaping () -> Date = { Date() }
    ) {
        self.storageGuard = storageGuard
        self.thermalMonitor = thermalMonitor
        self.onThermalLevelChanged = onThermalLevelChanged
        self.onProgressChanged = onProgressChanged
        self.imageCompressor = imageCompressor ?? PerceptualImageCompressor(
            storageGuard: storageGuard,
            clockProvider: clockProvider,
            fileManager: fileManager
        )
        self.imageConcurrencyLimiter = imageConcurrencyLimiter ?? ImageConcurrencyLimiter(
            thermalLevelProvider: { thermalMonitor.currentThermalLevel() }
        )
        self.videoConcurrencyGate = videoConcurrencyGate ?? VideoConcurrencyGate(
            thermalLevelProvider: { thermalMonitor.currentThermalLevel() }
        )
        self.videoCompressor = videoCompressor ?? HardwareVideoCompressor(
            storageGuard: storageGuard,
            thermalLevelProvider: { thermalMonitor.currentThermalLevel() },
            clockProvider: clockProvider,
            fileManager: fileManager
        )
        self.dispatchToMain = dispatchToMain
        self.ownsSharedResources = ownsSharedResources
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
            Task {
                await self.imageConcurrencyLimiter.refreshThermalPolicy()
            }
            self.deliverToMain { [weak self] in
                guard let self = self, !self.isBridgeDisposed() else { return }
                self.onThermalLevelChanged(EnginePigeonMapper.toPigeon(level))
            }
        }
    }

    func dispose() {
        stateLock.lock()
        let shouldDispose = !isDisposed
        isDisposed = true
        cancelledTaskIds.removeAll()
        let ownedVideos = activeVideoTaskIds
        activeVideoTaskIds.removeAll()
        stateLock.unlock()

        if shouldDispose {
            if ownsSharedResources {
                videoCompressor.cancelAll()
                videoConcurrencyGate.reset()
                thermalMonitor.stopListening()
            } else {
                // Only cancel direct single-file video encodes started by this UI bridge;
                // never disrupt shared container locks/monitors used by BatchQueueCoordinator.
                for taskId in ownedVideos {
                    videoCompressor.cancel(taskId: taskId)
                }
            }
        }
    }

    func compressMedia(
        request: CompressionRequest,
        completion: @escaping (Result<CompressionResult, Error>) -> Void
    ) {
        let engineRequest = EnginePigeonMapper.toEngine(request)
        let startedAt = clockProvider()

        if consumeCancellation(taskId: request.taskId) {
            _ = try? storageGuard.cleanupTaskFiles(taskId: request.taskId)
            completion(.success(
                cancelledResult(
                    taskId: request.taskId,
                    originalSizeBytes: 0,
                    durationMs: elapsedMs(since: startedAt),
                    message: "Task was cancelled before execution."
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

        if request.mediaType == .video {
            let gate = self.videoConcurrencyGate
            guard gate.tryAcquire(taskId: request.taskId) else {
                _ = try? storageGuard.cleanupTaskFiles(taskId: request.taskId)
                completion(.success(
                    failedResult(
                        taskId: request.taskId,
                        originalSizeBytes: originalSizeBytes,
                        durationMs: elapsedMs(since: startedAt),
                        errorCode: .hardwareEncoderBusy,
                        errorMessage: "Hardware video encoder is currently busy with another task."
                    )
                ))
                return
            }

            stateLock.lock()
            activeVideoTaskIds.insert(request.taskId)
            stateLock.unlock()

            Task { [weak self] in
                var keepOutput = false
                defer {
                    gate.release(taskId: request.taskId)
                    if let self = self {
                        self.stateLock.lock()
                        self.activeVideoTaskIds.remove(request.taskId)
                        self.stateLock.unlock()
                        if !keepOutput {
                            _ = try? self.storageGuard.cleanupTaskFiles(taskId: request.taskId)
                        }
                        _ = self.consumeCancellation(taskId: request.taskId)
                    }
                }

                guard let self = self else { return }

                let currentThermal = self.thermalMonitor.currentThermalLevel()
                if currentThermal == .serious || currentThermal == .critical {
                    let paused = CompressionResult(
                        taskId: request.taskId,
                        status: .thermalPaused,
                        originalSizeBytes: originalSizeBytes,
                        compressedSizeBytes: 0,
                        durationMs: self.elapsedMs(since: startedAt),
                        errorCode: .thermalThrottled,
                        outputTempPath: nil,
                        outputMimeType: nil,
                        errorMessage: "Device thermal state (\(currentThermal)) is too high for hardware video encoding."
                    )
                    self.deliverToMain { completion(.success(paused)) }
                    return
                }

                let engineResult = await self.videoCompressor.compress(
                    request: engineRequest,
                    originalSizeBytes: originalSizeBytes,
                    isCancelled: { [weak self] in
                        guard let self = self else { return true }
                        return self.isTaskCancelled(request.taskId) || self.isBridgeDisposed()
                    },
                    onProgress: { [weak self] progress in
                        guard let self = self else { return }
                        self.deliverToMain { [weak self] in
                            guard let self = self, !self.isBridgeDisposed() else { return }
                            self.onProgressChanged(request.taskId, progress)
                        }
                    }
                )

                let result = EnginePigeonMapper.toPigeon(engineResult)

                // Final atomic cancellation race guard immediately before returning .success
                if result.status == .success && (self.consumeCancellation(taskId: request.taskId) || self.isBridgeDisposed()) {
                    if let path = result.outputTempPath {
                        try? self.fileManager.removeItem(atPath: path)
                    }
                    _ = try? self.storageGuard.cleanupTaskFiles(taskId: request.taskId)
                    let cancelled = self.cancelledResult(
                        taskId: request.taskId,
                        originalSizeBytes: originalSizeBytes,
                        durationMs: self.elapsedMs(since: startedAt),
                        message: "Task cancelled prior to commit."
                    )
                    self.deliverToMain { completion(.success(cancelled)) }
                    return
                }

                if result.status == .success {
                    keepOutput = true
                }
                self.deliverToMain { completion(.success(result)) }
            }
            return
        }

        Task { [weak self] in
            guard let self = self else { return }
            var keepOutput = false
            defer {
                if !keepOutput {
                    _ = try? self.storageGuard.cleanupTaskFiles(taskId: request.taskId)
                }
                _ = self.consumeCancellation(taskId: request.taskId)
            }

            do {
                let engineResult: EngineCompressionResult = try await self.imageConcurrencyLimiter.withPermit(
                    isCancelled: { [weak self] in
                        guard let self = self else { return true }
                        return self.isTaskCancelled(request.taskId) || self.isBridgeDisposed()
                    }
                ) {
                    await withCheckedContinuation { continuation in
                        self.workerQueue.async {
                            let res = self.imageCompressor.compress(
                                request: engineRequest,
                                originalSizeBytes: originalSizeBytes,
                                isCancelled: { [weak self] in
                                    guard let self = self else { return true }
                                    return self.isTaskCancelled(request.taskId) || self.isBridgeDisposed()
                                },
                                onProgress: { [weak self] progress in
                                    guard let self = self else { return }
                                    self.deliverToMain { [weak self] in
                                        guard let self = self, !self.isBridgeDisposed() else { return }
                                        self.onProgressChanged(request.taskId, progress)
                                    }
                                }
                            )
                            continuation.resume(returning: res)
                        }
                    }
                }

                let result = EnginePigeonMapper.toPigeon(engineResult)

                // Final atomic cancellation race guard immediately before returning .success
                if result.status == .success && (self.consumeCancellation(taskId: request.taskId) || self.isBridgeDisposed()) {
                    if let path = result.outputTempPath {
                        try? self.fileManager.removeItem(atPath: path)
                    }
                    _ = try? self.storageGuard.cleanupTaskFiles(taskId: request.taskId)
                    let cancelled = self.cancelledResult(
                        taskId: request.taskId,
                        originalSizeBytes: originalSizeBytes,
                        durationMs: self.elapsedMs(since: startedAt),
                        message: "Task cancelled prior to commit."
                    )
                    self.deliverToMain { completion(.success(cancelled)) }
                    return
                }

                if result.status == .success {
                    keepOutput = true
                }
                self.deliverToMain { completion(.success(result)) }
            } catch ImageConcurrencyError.thermalThrottled(let msg) {
                let paused = CompressionResult(
                    taskId: request.taskId,
                    status: .thermalPaused,
                    originalSizeBytes: originalSizeBytes,
                    compressedSizeBytes: 0,
                    durationMs: self.elapsedMs(since: startedAt),
                    errorCode: .thermalThrottled,
                    outputTempPath: nil,
                    outputMimeType: nil,
                    errorMessage: msg
                )
                self.deliverToMain { completion(.success(paused)) }
            } catch ImageConcurrencyError.cancelled {
                let cancelled = self.cancelledResult(
                    taskId: request.taskId,
                    originalSizeBytes: originalSizeBytes,
                    durationMs: self.elapsedMs(since: startedAt),
                    message: "Task cancelled."
                )
                self.deliverToMain { completion(.success(cancelled)) }
            } catch {
                let failed = self.failedResult(
                    taskId: request.taskId,
                    originalSizeBytes: originalSizeBytes,
                    durationMs: self.elapsedMs(since: startedAt),
                    errorCode: .unknown,
                    errorMessage: error.localizedDescription
                )
                self.deliverToMain { completion(.success(failed)) }
            }
        }
    }

    func cancelTask(taskId: String) throws {
        let trimmed = taskId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        stateLock.lock()
        cancelledTaskIds.insert(trimmed)
        stateLock.unlock()

        if videoCompressor.hasActiveSession(taskId: trimmed) {
            videoCompressor.cancel(taskId: trimmed)
        } else {
            _ = try? storageGuard.cleanupTaskFiles(taskId: trimmed)
        }
    }

    func checkStoragePreflight(inputFileSizeBytes: Int64) throws -> StorageCheckResult {
        return EnginePigeonMapper.toPigeon(
            storageGuard.checkPreflight(inputFileSizeBytes: inputFileSizeBytes)
        )
    }

    func getThermalLevel() throws -> DeviceThermalLevel {
        return EnginePigeonMapper.toPigeon(thermalMonitor.currentThermalLevel())
    }

    func cleanupAllTempFiles() throws -> Int64 {
        return storageGuard.cleanupAllTempFiles()
    }

    private func isBridgeDisposed() -> Bool {
        stateLock.lock()
        let val = isDisposed
        stateLock.unlock()
        return val
    }

    private func isTaskCancelled(_ taskId: String) -> Bool {
        stateLock.lock()
        let val = cancelledTaskIds.contains(taskId)
        stateLock.unlock()
        return val
    }

    private func consumeCancellation(taskId: String) -> Bool {
        stateLock.lock()
        let wasCancelled = cancelledTaskIds.remove(taskId) != nil
        stateLock.unlock()
        return wasCancelled
    }

    private func deliverToMain(_ block: @escaping () -> Void) {
        if dispatchToMain {
            DispatchQueue.main.async(execute: block)
        } else {
            block()
        }
    }

    private func elapsedMs(since startDate: Date) -> Int64 {
        return max(0, Int64(clockProvider().timeIntervalSince(startDate) * 1000))
    }

    private func cancelledResult(
        taskId: String,
        originalSizeBytes: Int64,
        durationMs: Int64,
        message: String
    ) -> CompressionResult {
        return CompressionResult(
            taskId: taskId,
            status: .cancelled,
            originalSizeBytes: originalSizeBytes,
            compressedSizeBytes: 0,
            durationMs: durationMs,
            errorCode: .none,
            outputTempPath: nil,
            outputMimeType: nil,
            errorMessage: message
        )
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
