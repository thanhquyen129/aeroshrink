import Foundation

protocol BatchMediaCompressing: AnyObject, Sendable {
    func compressImage(
        request: EngineCompressionRequest,
        originalSizeBytes: Int64,
        isCancelled: @escaping @Sendable () -> Bool,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async -> EngineCompressionResult

    func compressVideo(
        request: EngineCompressionRequest,
        originalSizeBytes: Int64,
        isCancelled: @escaping @Sendable () -> Bool,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async -> EngineCompressionResult

    func cancelVideo(taskId: String)
    func cancelAllVideos()
}

final class NativeBatchMediaCompressor: BatchMediaCompressing, @unchecked Sendable {
    private let imageCompressor: PerceptualImageCompressor
    private let videoCompressor: HardwareVideoCompressor
    private let imageWorkerQueue = DispatchQueue(
        label: "com.tbapp.aeroshrink.batch.image.worker",
        qos: .utility,
        attributes: .concurrent
    )

    init(
        imageCompressor: PerceptualImageCompressor,
        videoCompressor: HardwareVideoCompressor
    ) {
        self.imageCompressor = imageCompressor
        self.videoCompressor = videoCompressor
    }

    func compressImage(
        request: EngineCompressionRequest,
        originalSizeBytes: Int64,
        isCancelled: @escaping @Sendable () -> Bool,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async -> EngineCompressionResult {
        return await withCheckedContinuation { continuation in
            imageWorkerQueue.async { [imageCompressor] in
                let result = autoreleasepool {
                    imageCompressor.compress(
                        request: request,
                        originalSizeBytes: originalSizeBytes,
                        isCancelled: isCancelled,
                        onProgress: onProgress
                    )
                }
                continuation.resume(returning: result)
            }
        }
    }

    func compressVideo(
        request: EngineCompressionRequest,
        originalSizeBytes: Int64,
        isCancelled: @escaping @Sendable () -> Bool,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async -> EngineCompressionResult {
        return await videoCompressor.compress(
            request: request,
            originalSizeBytes: originalSizeBytes,
            isCancelled: isCancelled,
            onProgress: onProgress
        )
    }

    func cancelVideo(taskId: String) {
        videoCompressor.cancel(taskId: taskId)
    }

    func cancelAllVideos() {
        videoCompressor.cancelAll()
    }
}

struct BatchQueueObserver: Sendable {
    let onJobSnapshotUpdated: @Sendable (BatchJobSnapshot) -> Void
    let onItemProgressUpdated: @Sendable (String, String, Double, BatchItemStatus) -> Void
    let onTrashConfirmationRequired: @Sendable (String, Int64) -> Void
    let onThermalPaused: @Sendable (String, String) -> Void

    init(
        onJobSnapshotUpdated: @escaping @Sendable (BatchJobSnapshot) -> Void = { _ in },
        onItemProgressUpdated: @escaping @Sendable (String, String, Double, BatchItemStatus) -> Void = { _, _, _, _ in },
        onTrashConfirmationRequired: @escaping @Sendable (String, Int64) -> Void = { _, _ in },
        onThermalPaused: @escaping @Sendable (String, String) -> Void = { _, _ in }
    ) {
        self.onJobSnapshotUpdated = onJobSnapshotUpdated
        self.onItemProgressUpdated = onItemProgressUpdated
        self.onTrashConfirmationRequired = onTrashConfirmationRequired
        self.onThermalPaused = onThermalPaused
    }
}

/// Core resumable batch execution coordinator enforcing:
/// - Mutual-exclusion concurrency (`1 video` OR `<= 3 images`, zero overlap) via `BatchSlotController`
/// - Progressive thermal cooldown (`5s -> 15s -> thermalPaused`) via `BatchThermalController`
/// - 4-Step Safe Write & atomic SQLite + PhotoKit commit with guaranteed `defer` temp cleanup
/// - Crash recovery (`RUNNING -> QUEUED` with poison-pill `>= 3` guard) vs. controlled pause (`attempt_count` untouched)
/// - Explicit-only OS Trash via `requestTrashOriginals(jobId:)`
final class BatchQueueCoordinator: @unchecked Sendable {
    private enum JobControlSignal {
        case pause(targetStatus: BatchJobStatus, reason: String?)
        case cancel
    }

    let database: BatchQueueDatabase
    let storageGuard: StorageGuard
    let thermalController: BatchThermalController
    let slotController: BatchSlotController
    let galleryCommitter: GalleryCommitOperating

    private let mediaCompressor: BatchMediaCompressing
    private let fileManager: FileManager
    private let clockProvider: @Sendable () -> Date

    private let stateLock = NSLock()
    private var observers: [String: BatchQueueObserver] = [:]
    private var controlSignals: [String: JobControlSignal] = [:]
    private var activeItemProgress: [String: Double] = [:]
    private var activeVideoItemIds: [String: Set<String>] = [:]
    private var activeRunningItemIds = Set<String>()
    private var activeCooldownTasks: [String: Task<BatchThermalDecision, Never>] = [:]
    private var activeDriverTask: Task<Void, Never>?
    private var externalStopPredicate: (@Sendable () -> Bool)?
    private var externalStopJobId: String?

    init(
        database: BatchQueueDatabase,
        storageGuard: StorageGuard,
        thermalController: BatchThermalController,
        slotController: BatchSlotController,
        galleryCommitter: GalleryCommitOperating,
        mediaCompressor: BatchMediaCompressing,
        fileManager: FileManager = .default,
        clockProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.database = database
        self.storageGuard = storageGuard
        self.thermalController = thermalController
        self.slotController = slotController
        self.galleryCommitter = galleryCommitter
        self.mediaCompressor = mediaCompressor
        self.fileManager = fileManager
        self.clockProvider = clockProvider
    }

    // MARK: - Observers

    func addObserver(id: String, observer: BatchQueueObserver) {
        stateLock.lock()
        observers[id] = observer
        stateLock.unlock()
    }

    func removeObserver(id: String) {
        stateLock.lock()
        observers.removeValue(forKey: id)
        stateLock.unlock()
    }

    // MARK: - Public Queue Lifecycle API

    func enqueueBatch(
        _ request: EnqueueBatchRequest,
        startImmediately: Bool = true
    ) throws -> BatchJobSnapshot {
        let nowMs = currentEpochMs()
        let snapshot = try database.enqueueJob(
            request: request,
            nowMs: nowMs,
            thermalState: thermalController.currentThermalState()
        )
        clearControlSignal(jobId: request.jobId)
        emitSnapshot(snapshot)

        if startImmediately && !request.items.isEmpty {
            ensureDriverRunning()
        }
        return snapshot
    }

    func getJobSnapshot(jobId: String) throws -> BatchJobSnapshot? {
        return try database.getJobSnapshot(
            jobId: jobId,
            thermalState: thermalController.currentThermalState(),
            cooldownSecondsRemaining: thermalController.currentCooldownSecondsRemaining()
        )
    }

    func listActiveAndRecentJobs(limit: Int) throws -> [BatchJobSnapshot] {
        return try database.listActiveAndRecentJobs(
            limit: limit,
            thermalState: thermalController.currentThermalState()
        )
    }

    func listJobItems(jobId: String) throws -> [BatchItemSnapshot] {
        let progressCopy: [String: Double] = {
            stateLock.lock()
            defer { stateLock.unlock() }
            return activeItemProgress
        }()
        return try database.listJobItemSnapshots(jobId: jobId, activeProgress: progressCopy)
    }

    func pauseJob(jobId: String, reason: String? = nil) async throws {
        await pauseForControlledStop(
            jobId: jobId,
            targetJobStatus: .paused,
            reason: reason ?? "Paused by user."
        )
    }

    func resumeJob(jobId: String) throws {
        guard let job = try database.getJob(jobId: jobId) else {
            throw BatchQueueDatabaseError.jobNotFound(jobId)
        }
        guard job.status == .paused || job.status == .thermalPaused || job.status == .queued else {
            return
        }
        clearControlSignal(jobId: jobId)
        try database.markJobStatus(
            jobId: jobId,
            status: .queued,
            nowMs: currentEpochMs(),
            cooldownUntilMs: 0,
            clearLastError: true
        )
        if let snap = try getJobSnapshot(jobId: jobId) {
            emitSnapshot(snap)
        }
        ensureDriverRunning()
    }

    func cancelJob(jobId: String) async throws {
        setControlSignal(jobId: jobId, signal: .cancel)
        cancelActiveCooldown(forJobId: jobId)
        cancelActiveVideos(forJobId: jobId)

        try database.cancelJobAndRemainingItems(jobId: jobId, nowMs: currentEpochMs())

        if let items = try? database.listJobItems(jobId: jobId) {
            for item in items where item.status == .cancelled && !isItemActivelyRunning(item.itemId) {
                _ = try? storageGuard.cleanupTaskFiles(taskId: item.itemId)
            }
        }

        if let snap = try getJobSnapshot(jobId: jobId) {
            emitSnapshot(snap)
        }
    }

    /// Performs atomic startup crash recovery (incrementing `attempt_count` for crashed `RUNNING` items,
    /// failing poison-pills at `>= 3`), immediately deletes orphaned temp files for interrupted items,
    /// and sweeps stale temp files older than 24 hours.
    @discardableResult
    func recoverOnStartup() throws -> CrashRecoveryReport {
        let report = try database.recoverOnStartup(nowMs: currentEpochMs())

        for itemId in report.interruptedItemIds {
            autoreleasepool {
                _ = try? storageGuard.cleanupTaskFiles(taskId: itemId)
            }
        }
        for path in report.orphanedTempPaths {
            autoreleasepool {
                if fileManager.fileExists(atPath: path) {
                    try? fileManager.removeItem(atPath: path)
                }
            }
        }
        _ = storageGuard.sweepOrphanedTempFiles(
            activeTaskIds: [],
            maxAgeSeconds: StorageGuard.defaultOrphanMaxAgeSeconds
        )
        return report
    }

    func recoverAndResumeInterruptedJobs() throws -> [BatchJobSnapshot] {
        let report = try recoverOnStartup()
        var snapshots: [BatchJobSnapshot] = []
        for jobId in report.resumableJobIds {
            clearControlSignal(jobId: jobId)
            if let snap = try getJobSnapshot(jobId: jobId) {
                snapshots.append(snap)
                emitSnapshot(snap)
            }
        }
        if !report.resumableJobIds.isEmpty {
            ensureDriverRunning()
        }
        return snapshots
    }

    /// Controlled pause for user pause, thermal pause, storage pause, `BGProcessingTask` expiration,
    /// Bedside unplug, or app termination. Returns `RUNNING -> QUEUED` WITHOUT incrementing `attempt_count`
    /// and cleans up any scratch files immediately.
    func pauseForControlledStop(
        jobId: String?,
        targetJobStatus: BatchJobStatus,
        reason: String?
    ) async {
        let affectedJobIds: [String]
        if let jobId = jobId {
            setControlSignal(jobId: jobId, signal: .pause(targetStatus: targetJobStatus, reason: reason))
            cancelActiveCooldown(forJobId: jobId)
            cancelActiveVideos(forJobId: jobId)
            affectedJobIds = [jobId]
        } else {
            let activeJobs = (try? database.listActiveAndRecentJobs(limit: 50, thermalState: thermalController.currentThermalState())) ?? []
            var ids: [String] = []
            for snap in activeJobs where snap.status == .running || snap.status == .queued {
                setControlSignal(jobId: snap.jobId, signal: .pause(targetStatus: targetJobStatus, reason: reason))
                ids.append(snap.jobId)
            }
            cancelAllActiveCooldowns()
            mediaCompressor.cancelAllVideos()
            affectedJobIds = ids
        }

        let requeuedItemIds = (try? database.requeueRunningItemsForControlledStop(
            jobId: jobId,
            targetJobStatus: targetJobStatus,
            reason: reason,
            nowMs: currentEpochMs()
        )) ?? []

        // Clean only items that are not currently mid-write in `executeSingleItem`
        // (active items deterministically clean their scratch dir in `executeSingleItem`'s `defer`).
        for itemId in requeuedItemIds where !isItemActivelyRunning(itemId) {
            autoreleasepool {
                _ = try? storageGuard.cleanupTaskFiles(taskId: itemId)
            }
        }

        for id in affectedJobIds {
            if let snap = try? getJobSnapshot(jobId: id) {
                emitSnapshot(snap)
            }
            if targetJobStatus == .thermalPaused {
                emitThermalPaused(jobId: id, reason: reason ?? "Device thermal guard paused batch.")
            }
        }
    }

    /// Awaits active driver loop completion (useful for deterministic XCTests and `BGProcessingTask`).
    func waitForIdle() async {
        let task: Task<Void, Never>? = {
            stateLock.lock()
            defer { stateLock.unlock() }
            return activeDriverTask
        }()
        await task?.value
    }

    /// Runs a specific job synchronously to completion or controlled pause (used by `OvernightBackgroundTaskManager`).
    func runJobToCompletionOrPause(
        jobId: String,
        shouldStop: @escaping @Sendable () -> Bool
    ) async -> BatchJobSnapshot? {
        stateLock.lock()
        externalStopJobId = jobId
        externalStopPredicate = shouldStop
        stateLock.unlock()

        defer {
            stateLock.lock()
            if externalStopJobId == jobId {
                externalStopJobId = nil
                externalStopPredicate = nil
            }
            stateLock.unlock()
        }

        clearControlSignal(jobId: jobId)

        // Resume previously `.paused` or `.thermalPaused` overnight jobs cleanly so
        // `nextRunnableJobId()` picks them up instead of stalling permanently.
        if let existingJob = try? database.getJob(jobId: jobId),
           existingJob.status == .paused || existingJob.status == .thermalPaused {
            thermalController.reset()
            try? database.markJobStatus(
                jobId: jobId,
                status: .queued,
                nowMs: currentEpochMs(),
                cooldownUntilMs: 0,
                clearLastError: true
            )
            if let snap = try? getJobSnapshot(jobId: jobId) {
                emitSnapshot(snap)
            }
        }

        ensureDriverRunning()
        await waitForIdle()

        return try? getJobSnapshot(jobId: jobId)
    }

    // MARK: - Step 4: Explicit OS Trash & Safety Net Queries

    func probeGalleryUris(uris: [String]) -> [GalleryUriProbe] {
        return uris.prefix(500).map { uri in
            let probe = galleryCommitter.probeGalleryUri(uri)
            return GalleryUriProbe(
                uri: uri,
                exists: probe.exists,
                sizeBytes: probe.sizeBytes
            )
        }
    }

    func requestTrashOriginals(jobId: String) async -> TrashOriginalsResult {
        let result = await galleryCommitter.requestTrashOriginals(
            jobId: jobId,
            database: database,
            nowMs: currentEpochMs()
        )
        if let snap = try? getJobSnapshot(jobId: jobId) {
            emitSnapshot(snap)
        }
        return result
    }

    func requestTrashUris(jobId: String, originalUris: [String]) async -> TrashOriginalsResult {
        let live = (try? database.loadLiveBatchSourceUris()) ?? []
        let filtered = originalUris.filter { uri in
            !live.contains { Self.galleryUrisMatch($0, uri) }
        }
        if filtered.isEmpty {
            return TrashOriginalsResult(
                jobId: jobId,
                status: .nothingToTrash,
                requestedCount: 0,
                trashedCount: 0,
                skippedNonGalleryCount: 0,
                bytesMarkedForTrash: 0,
                trashExpiresAtEpochMs: 0,
                message: "No selected originals are still safe to move to Trash."
            )
        }
        let result = await galleryCommitter.requestTrashOriginalUris(
            jobId: jobId,
            originalUris: filtered,
            database: database,
            nowMs: currentEpochMs()
        )
        if let snap = try? getJobSnapshot(jobId: jobId) {
            emitSnapshot(snap)
        }
        return result
    }

    private static func galleryUrisMatch(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs { return true }
        return photoKey(lhs) == photoKey(rhs)
    }

    private static func photoKey(_ uri: String) -> String {
        let trimmed = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "phasset://"
        if trimmed.lowercased().hasPrefix(prefix) {
            return String(trimmed.dropFirst(prefix.count))
        }
        return trimmed
    }

    func listSafetyNetHistory(limit: Int) throws -> [SafetyNetRecord] {
        return try database.listSafetyNetHistory(limit: limit)
    }

    func listSafetyNetMappings(jobId: String) throws -> [SafetyNetItemMapping] {
        return try database.listSafetyNetMappings(jobId: jobId, pendingTrashOnly: false)
    }

    // MARK: - Internal Execution Driver

    private func ensureDriverRunning() {
        stateLock.lock()
        if activeDriverTask != nil {
            stateLock.unlock()
            return
        }
        let task = Task { [weak self] in
            guard let self = self else { return }
            await self.runDriverLoop()
        }
        activeDriverTask = task
        stateLock.unlock()
    }

    private func runDriverLoop() async {
        defer {
            stateLock.lock()
            activeDriverTask = nil
            stateLock.unlock()
        }

        while !Task.isCancelled {
            guard let nextJobId = try? database.nextRunnableJobId() else {
                break
            }
            await processJob(jobId: nextJobId)

            // If an external stop predicate (e.g. BGProcessingTask expiration) triggered, stop loop cleanly.
            if isExternallyStopped(jobId: nextJobId) {
                break
            }
        }
    }

    private func processJob(jobId: String) async {
        guard let initialJob = try? database.getJob(jobId: jobId) else { return }
        if initialJob.status == .paused || initialJob.status == .thermalPaused ||
            initialJob.status == .cancelled || initialJob.status == .completed ||
            initialJob.status == .awaitingTrash {
            return
        }

        try? database.markJobStatus(
            jobId: jobId,
            status: .running,
            nowMs: currentEpochMs(),
            cooldownUntilMs: 0,
            clearLastError: true
        )
        if let snap = try? getJobSnapshot(jobId: jobId) {
            emitSnapshot(snap)
        }

        while !Task.isCancelled {
            if let signal = currentControlSignal(jobId: jobId) {
                await applyControlSignal(jobId: jobId, signal: signal)
                return
            }

            if isExternallyStopped(jobId: jobId) {
                await pauseForControlledStop(
                    jobId: jobId,
                    targetJobStatus: .queued,
                    reason: "Background execution window ended; remaining items saved for next run."
                )
                return
            }

            // Thermal evaluation + immediately-cancellable progressive cooldown (`5s -> 15s -> thermalPaused`)
            let cooldownTask = Task<BatchThermalDecision, Never> { [weak self] in
                guard let self = self else { return .cancelled }
                return await self.thermalController.evaluateAndCooldownIfNeeded(
                    isCancelled: { [weak self] in
                        guard let self = self else { return true }
                        return self.hasStopSignal(jobId: jobId) || self.isExternallyStopped(jobId: jobId)
                    },
                    onCooldownStateChanged: { [weak self] state, secondsRemaining in
                        guard let self = self else { return }
                        let untilMs = secondsRemaining > 0
                            ? self.currentEpochMs() + (secondsRemaining * 1000)
                            : 0
                        try? self.database.markJobStatus(
                            jobId: jobId,
                            status: .running,
                            nowMs: self.currentEpochMs(),
                            cooldownUntilMs: untilMs
                        )
                        if let snap = try? self.database.getJobSnapshot(
                            jobId: jobId,
                            thermalState: state,
                            cooldownSecondsRemaining: secondsRemaining
                        ) {
                            self.emitSnapshot(snap)
                        }
                    }
                )
            }
            registerActiveCooldown(jobId: jobId, task: cooldownTask)
            let thermalDecision = await cooldownTask.value
            unregisterActiveCooldown(jobId: jobId, task: cooldownTask)

            let effectiveImageLimit: Int
            switch thermalDecision {
            case .cancelled:
                if let signal = currentControlSignal(jobId: jobId) {
                    await applyControlSignal(jobId: jobId, signal: signal)
                } else {
                    await pauseForControlledStop(jobId: jobId, targetJobStatus: .queued, reason: "Execution interrupted.")
                }
                return

            case .pauseThermal(_, let reason):
                await pauseForControlledStop(
                    jobId: jobId,
                    targetJobStatus: .thermalPaused,
                    reason: reason
                )
                return

            case .proceed(let limit, _):
                effectiveImageLimit = max(1, limit)
            }

            guard let job = try? database.getJob(jobId: jobId), job.status == .running else {
                return
            }

            let queuedItems = (try? database.listQueuedItems(jobId: jobId)) ?? []
            if queuedItems.isEmpty {
                finalizeJobIfDone(job: job)
                return
            }

            // Anti-starvation mutual-exclusion wave scheduling:
            // - If head is VIDEO -> run exclusively via video slot (0 images active)
            // - If head is IMAGE / MOTION_PHOTO -> take up to `effectiveImageLimit` consecutive non-video items
            if queuedItems[0].mediaType == .video {
                let videoItem = queuedItems[0]
                await executeVideoWave(job: job, item: videoItem)
            } else {
                var imageBatch: [StoredBatchItem] = []
                for item in queuedItems {
                    if item.mediaType == .video || imageBatch.count >= effectiveImageLimit {
                        break
                    }
                    imageBatch.append(item)
                }
                await executeImageWave(job: job, items: imageBatch, effectiveImageLimit: effectiveImageLimit)
            }

            if let signal = currentControlSignal(jobId: jobId) {
                await applyControlSignal(jobId: jobId, signal: signal)
                return
            }
        }
    }

    private func executeVideoWave(job: StoredBatchJob, item: StoredBatchItem) async {
        do {
            try await slotController.withVideoSlot(
                taskId: item.itemId,
                isCancelled: { [weak self] in
                    guard let self = self else { return true }
                    return self.hasStopSignal(jobId: job.jobId) || self.isExternallyStopped(jobId: job.jobId)
                }
            ) { [weak self] in
                guard let self = self else { return }
                await self.executeSingleItem(job: job, item: item)
            }
        } catch BatchSlotError.cancelled {
            try? database.requeueItemControlled(itemId: item.itemId, nowMs: currentEpochMs())
        } catch BatchSlotError.thermalThrottled(let msg) {
            try? database.requeueItemControlled(itemId: item.itemId, nowMs: currentEpochMs())
            setControlSignal(jobId: job.jobId, signal: .pause(targetStatus: .thermalPaused, reason: msg))
        } catch {
            try? database.markItemFailed(
                itemId: item.itemId,
                errorCode: .unknown,
                errorMessage: error.localizedDescription,
                incrementAttempt: true,
                nowMs: currentEpochMs()
            )
        }
    }

    private func executeImageWave(
        job: StoredBatchJob,
        items: [StoredBatchItem],
        effectiveImageLimit: Int
    ) async {
        await withTaskGroup(of: Void.self) { group in
            for item in items {
                group.addTask { [weak self] in
                    guard let self = self else { return }
                    do {
                        try await self.slotController.withImageSlot(
                            effectiveLimit: effectiveImageLimit,
                            isCancelled: { [weak self] in
                                guard let self = self else { return true }
                                return self.hasStopSignal(jobId: job.jobId) || self.isExternallyStopped(jobId: job.jobId)
                            }
                        ) { [weak self] in
                            guard let self = self else { return }
                            await self.executeSingleItem(job: job, item: item)
                        }
                    } catch BatchSlotError.cancelled {
                        try? self.database.requeueItemControlled(itemId: item.itemId, nowMs: self.currentEpochMs())
                    } catch BatchSlotError.thermalThrottled(let msg) {
                        try? self.database.requeueItemControlled(itemId: item.itemId, nowMs: self.currentEpochMs())
                        self.setControlSignal(jobId: job.jobId, signal: .pause(targetStatus: .thermalPaused, reason: msg))
                    } catch {
                        try? self.database.markItemFailed(
                            itemId: item.itemId,
                            errorCode: .unknown,
                            errorMessage: error.localizedDescription,
                            incrementAttempt: true,
                            nowMs: self.currentEpochMs()
                        )
                    }
                }
            }
        }
    }

    private func executeSingleItem(job: StoredBatchJob, item: StoredBatchItem) async {
        var keepTaskDir = false
        var stagedCopyToClean: URL?

        registerRunningItem(item.itemId)
        defer {
            clearItemProgress(itemId: item.itemId)
            unregisterActiveVideo(jobId: job.jobId, itemId: item.itemId)
            unregisterRunningItem(item.itemId)
            autoreleasepool {
                if let stagedURL = stagedCopyToClean, keepTaskDir {
                    try? fileManager.removeItem(at: stagedURL)
                }
                if !keepTaskDir {
                    _ = try? storageGuard.cleanupTaskFiles(taskId: item.itemId)
                }
            }
        }

        if hasStopSignal(jobId: job.jobId) || isExternallyStopped(jobId: job.jobId) {
            return
        }

        guard (try? database.markItemRunning(itemId: item.itemId, nowMs: currentEpochMs())) == true else {
            return
        }

        if item.mediaType == .video {
            registerActiveVideo(jobId: job.jobId, itemId: item.itemId)
        }

        setItemProgress(itemId: item.itemId, progress: 0.0)
        emitItemProgress(jobId: job.jobId, itemId: item.itemId, progress: 0.0, status: .running)
        if let snap = try? getJobSnapshot(jobId: job.jobId) {
            emitSnapshot(snap)
        }

        // Step 1: Preflight & Input Resolution
        let stageOutcome = await galleryCommitter.stageInput(
            item: item,
            isCancelled: { [weak self] in
                guard let self = self else { return true }
                return self.hasStopSignal(jobId: job.jobId) || self.isExternallyStopped(jobId: job.jobId)
            }
        )

        let staged: StagedMediaInput
        switch stageOutcome {
        case .ready(let input):
            staged = input
            if input.isStagedCopy {
                stagedCopyToClean = input.localURL
            }
        case .failed(let code, let msg):
            if hasStopSignal(jobId: job.jobId) || isExternallyStopped(jobId: job.jobId) {
                handleControlledStopForItem(jobId: job.jobId, itemId: item.itemId)
                return
            }
            try? database.markItemFailed(
                itemId: item.itemId,
                errorCode: code,
                errorMessage: msg,
                incrementAttempt: false,
                nowMs: currentEpochMs()
            )
            emitItemProgress(jobId: job.jobId, itemId: item.itemId, progress: 0.0, status: .failed)
            if code == .insufficientStorage {
                setControlSignal(jobId: job.jobId, signal: .pause(targetStatus: .paused, reason: msg))
            }
            if let snap = try? getJobSnapshot(jobId: job.jobId) {
                emitSnapshot(snap)
            }
            return
        }

        // Step 2: Hardware Compression in Isolated Sandbox (`aeroshrink_work/<item_id>/`)
        let compressionRequest = BatchContractMapper.makeCompressionRequest(
            job: job,
            item: item,
            inputPath: staged.localURL.path
        )

        let isItemCancelled: @Sendable () -> Bool = { [weak self] in
            guard let self = self else { return true }
            return self.hasStopSignal(jobId: job.jobId) || self.isExternallyStopped(jobId: job.jobId)
        }
        let onItemProgress: @Sendable (Double) -> Void = { [weak self] progress in
            guard let self = self else { return }
            let clamped = min(0.95, max(0.0, progress))
            self.setItemProgress(itemId: item.itemId, progress: clamped)
            self.emitItemProgress(jobId: job.jobId, itemId: item.itemId, progress: clamped, status: .running)
        }

        let result: EngineCompressionResult
        if item.mediaType == .video {
            result = await mediaCompressor.compressVideo(
                request: compressionRequest,
                originalSizeBytes: staged.originalSizeBytes,
                isCancelled: isItemCancelled,
                onProgress: onItemProgress
            )
        } else {
            result = await mediaCompressor.compressImage(
                request: compressionRequest,
                originalSizeBytes: staged.originalSizeBytes,
                isCancelled: isItemCancelled,
                onProgress: onItemProgress
            )
        }

        // Process Phase 1 EngineCompressionResult
        switch result.status {
        case .skippedNoGain:
            try? database.markItemSkippedNoGain(
                itemId: item.itemId,
                message: result.errorMessage,
                nowMs: currentEpochMs()
            )
            emitItemProgress(jobId: job.jobId, itemId: item.itemId, progress: 1.0, status: .skippedNoGain)
            if let snap = try? getJobSnapshot(jobId: job.jobId) {
                emitSnapshot(snap)
            }
            return

        case .cancelled:
            handleControlledStopForItem(jobId: job.jobId, itemId: item.itemId)
            return

        case .thermalPaused:
            try? database.requeueItemControlled(itemId: item.itemId, nowMs: currentEpochMs())
            setControlSignal(
                jobId: job.jobId,
                signal: .pause(
                    targetStatus: .thermalPaused,
                    reason: result.errorMessage ?? "Hardware encoder paused due to device heat."
                )
            )
            return

        case .failed:
            // Controlled pause/cancel race guard: if a stop signal fired mid-encode,
            // never treat the interrupted write as a poison-pill crash or increment `attempt_count`.
            if hasStopSignal(jobId: job.jobId) || isExternallyStopped(jobId: job.jobId) {
                handleControlledStopForItem(jobId: job.jobId, itemId: item.itemId)
                return
            }

            let mappedCode = BatchContractMapper.toBatchErrorCode(result.errorCode)
            if mappedCode == .thermalThrottled {
                try? database.requeueItemControlled(itemId: item.itemId, nowMs: currentEpochMs())
                setControlSignal(
                    jobId: job.jobId,
                    signal: .pause(
                        targetStatus: .thermalPaused,
                        reason: result.errorMessage ?? "Hardware encoder throttled due to device heat."
                    )
                )
                return
            }
            let isControlledError = (
                mappedCode == .insufficientStorage ||
                mappedCode == .permissionDenied ||
                mappedCode == .cloudAssetNotDownloaded ||
                mappedCode == .hardwareEncoderBusy
            )
            try? database.markItemFailed(
                itemId: item.itemId,
                errorCode: mappedCode,
                errorMessage: result.errorMessage,
                incrementAttempt: !isControlledError,
                nowMs: currentEpochMs()
            )
            emitItemProgress(jobId: job.jobId, itemId: item.itemId, progress: 0.0, status: .failed)
            if mappedCode == .insufficientStorage {
                setControlSignal(
                    jobId: job.jobId,
                    signal: .pause(
                        targetStatus: .paused,
                        reason: result.errorMessage ?? "Insufficient storage during batch compression."
                    )
                )
            }
            if let snap = try? getJobSnapshot(jobId: job.jobId) {
                emitSnapshot(snap)
            }
            return

        case .success:
            break
        }

        // Check cancellation race right before gallery commit
        if hasStopSignal(jobId: job.jobId) || isExternallyStopped(jobId: job.jobId) {
            handleControlledStopForItem(jobId: job.jobId, itemId: item.itemId)
            return
        }

        guard let outputTempPath = result.outputTempPath, !outputTempPath.isEmpty else {
            try? database.markItemFailed(
                itemId: item.itemId,
                errorCode: .outputValidationFailed,
                errorMessage: "Compression succeeded without an outputTempPath.",
                incrementAttempt: true,
                nowMs: currentEpochMs()
            )
            emitItemProgress(jobId: job.jobId, itemId: item.itemId, progress: 0.0, status: .failed)
            if let snap = try? getJobSnapshot(jobId: job.jobId) {
                emitSnapshot(snap)
            }
            return
        }

        try? database.updateItemTempOutputPath(
            itemId: item.itemId,
            tempOutputPath: outputTempPath,
            nowMs: currentEpochMs()
        )

        let outputURL = URL(fileURLWithPath: outputTempPath)

        // Step 3: Post-Validate & Atomic Gallery Commit
        let committedUri: String
        if job.autoCommitToGallery {
            let outputBytes = (try? fileManager.attributesOfItem(atPath: outputURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            let copyPreflight = storageGuard.checkPreflight(inputFileSizeBytes: max(outputBytes, 1))
            if !copyPreflight.hasEnoughSpace {
                let message = "Insufficient storage before gallery copy: need > \(copyPreflight.requiredBytes) bytes, available \(copyPreflight.availableBytes) bytes."
                try? database.markItemFailed(
                    itemId: item.itemId,
                    errorCode: .insufficientStorage,
                    errorMessage: message,
                    incrementAttempt: false,
                    nowMs: currentEpochMs()
                )
                emitItemProgress(jobId: job.jobId, itemId: item.itemId, progress: 0.0, status: .failed)
                setControlSignal(
                    jobId: job.jobId,
                    signal: .pause(targetStatus: .paused, reason: message)
                )
                if let snap = try? getJobSnapshot(jobId: job.jobId) {
                    emitSnapshot(snap)
                }
                return
            }
            let commitOutcome = await galleryCommitter.commitCompressedFile(
                tempOutputURL: outputURL,
                item: item,
                originalPhotoAssetId: staged.photoAssetIdentifier,
                stripPrivacyMetadata: job.stripPrivacyMetadata
            )
            switch commitOutcome {
            case .committed(let uri):
                committedUri = uri
            case .failed(let code, let msg):
                try? database.markItemFailed(
                    itemId: item.itemId,
                    errorCode: code,
                    errorMessage: msg,
                    incrementAttempt: code != .permissionDenied && code != .insufficientStorage,
                    nowMs: currentEpochMs()
                )
                emitItemProgress(jobId: job.jobId, itemId: item.itemId, progress: 0.0, status: .failed)
                if let snap = try? getJobSnapshot(jobId: job.jobId) {
                    emitSnapshot(snap)
                }
                return
            }
        } else {
            guard fileManager.fileExists(atPath: outputURL.path) else {
                try? database.markItemFailed(
                    itemId: item.itemId,
                    errorCode: .outputValidationFailed,
                    errorMessage: "Compressed output vanished before commit.",
                    incrementAttempt: true,
                    nowMs: currentEpochMs()
                )
                emitItemProgress(jobId: job.jobId, itemId: item.itemId, progress: 0.0, status: .failed)
                return
            }
            committedUri = outputURL.path
            keepTaskDir = true
        }

        // Atomic SQLite commit (batch_items + safety_net_mappings + safety_net_history in 1 transaction)
        do {
            try database.commitItemAtomically(
                jobId: job.jobId,
                item: item,
                originalSizeBytes: staged.originalSizeBytes,
                compressedSizeBytes: result.compressedSizeBytes,
                committedUri: committedUri,
                nowMs: currentEpochMs()
            )
            emitItemProgress(jobId: job.jobId, itemId: item.itemId, progress: 1.0, status: .committed)
            if let snap = try? getJobSnapshot(jobId: job.jobId) {
                emitSnapshot(snap)
            }
        } catch {
            keepTaskDir = false
            try? database.markItemFailed(
                itemId: item.itemId,
                errorCode: .galleryCommitFailed,
                errorMessage: "SQLite commit failed: \(error.localizedDescription)",
                incrementAttempt: true,
                nowMs: currentEpochMs()
            )
            emitItemProgress(jobId: job.jobId, itemId: item.itemId, progress: 0.0, status: .failed)
            if let snap = try? getJobSnapshot(jobId: job.jobId) {
                emitSnapshot(snap)
            }
        }
    }

    private func handleControlledStopForItem(jobId: String, itemId: String) {
        if case .cancel = currentControlSignal(jobId: jobId) {
            try? database.markItemCancelled(itemId: itemId, nowMs: currentEpochMs())
            emitItemProgress(jobId: jobId, itemId: itemId, progress: 0.0, status: .cancelled)
        } else {
            // Controlled pause/stop: NEVER increment attempt_count
            try? database.requeueItemControlled(itemId: itemId, nowMs: currentEpochMs())
            emitItemProgress(jobId: jobId, itemId: itemId, progress: 0.0, status: .queued)
        }
    }

    private func applyControlSignal(jobId: String, signal: JobControlSignal) async {
        switch signal {
        case .cancel:
            try? database.cancelJobAndRemainingItems(jobId: jobId, nowMs: currentEpochMs())
            if let snap = try? getJobSnapshot(jobId: jobId) {
                emitSnapshot(snap)
            }
        case .pause(let targetStatus, let reason):
            let requeued = (try? database.requeueRunningItemsForControlledStop(
                jobId: jobId,
                targetJobStatus: targetStatus,
                reason: reason,
                nowMs: currentEpochMs()
            )) ?? []
            for itemId in requeued {
                _ = try? storageGuard.cleanupTaskFiles(taskId: itemId)
            }
            if let snap = try? getJobSnapshot(jobId: jobId) {
                emitSnapshot(snap)
            }
            if targetStatus == .thermalPaused {
                emitThermalPaused(jobId: jobId, reason: reason ?? "Device thermal guard paused batch.")
            }
        }
    }

    private func finalizeJobIfDone(job: StoredBatchJob) {
        let nowMs = currentEpochMs()
        guard let snap = try? getJobSnapshot(jobId: job.jobId) else { return }

        let finalStatus: BatchJobStatus
        if snap.committedCount > 0 && !job.trashCompleted && job.autoCommitToGallery {
            finalStatus = .awaitingTrash
        } else if snap.committedCount == 0 && snap.skippedNoGainCount == 0 && snap.failedCount > 0 {
            finalStatus = .failed
        } else {
            finalStatus = .completed
        }

        try? database.markJobStatus(
            jobId: job.jobId,
            status: finalStatus,
            nowMs: nowMs,
            cooldownUntilMs: 0
        )
        try? database.upsertSafetyNetHistory(
            jobId: job.jobId,
            trashStatusOverride: nil,
            trashExpiresAtMs: nil,
            nowMs: nowMs
        )

        if let updated = try? getJobSnapshot(jobId: job.jobId) {
            emitSnapshot(updated)
            if finalStatus == .awaitingTrash && updated.pendingTrashCount > 0 {
                emitTrashConfirmationRequired(jobId: job.jobId, pendingCount: updated.pendingTrashCount)
            }
        }
    }

    // MARK: - Thread-Safe Control & Observer Helpers

    private func setControlSignal(jobId: String, signal: JobControlSignal) {
        stateLock.lock()
        controlSignals[jobId] = signal
        stateLock.unlock()
    }

    private func clearControlSignal(jobId: String) {
        stateLock.lock()
        controlSignals.removeValue(forKey: jobId)
        stateLock.unlock()
    }

    private func currentControlSignal(jobId: String) -> JobControlSignal? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return controlSignals[jobId]
    }

    private func hasStopSignal(jobId: String) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return controlSignals[jobId] != nil
    }

    private func isExternallyStopped(jobId: String) -> Bool {
        stateLock.lock()
        let pred = (externalStopJobId == nil || externalStopJobId == jobId) ? externalStopPredicate : nil
        stateLock.unlock()
        return pred?() ?? false
    }

    private func setItemProgress(itemId: String, progress: Double) {
        stateLock.lock()
        activeItemProgress[itemId] = progress
        stateLock.unlock()
    }

    private func clearItemProgress(itemId: String) {
        stateLock.lock()
        activeItemProgress.removeValue(forKey: itemId)
        stateLock.unlock()
    }

    private func registerActiveVideo(jobId: String, itemId: String) {
        stateLock.lock()
        var set = activeVideoItemIds[jobId] ?? Set<String>()
        set.insert(itemId)
        activeVideoItemIds[jobId] = set
        stateLock.unlock()
    }

    private func unregisterActiveVideo(jobId: String, itemId: String) {
        stateLock.lock()
        activeVideoItemIds[jobId]?.remove(itemId)
        stateLock.unlock()
    }

    private func cancelActiveVideos(forJobId jobId: String) {
        stateLock.lock()
        let itemIds = activeVideoItemIds[jobId] ?? []
        stateLock.unlock()
        for itemId in itemIds {
            mediaCompressor.cancelVideo(taskId: itemId)
        }
    }

    private func registerRunningItem(_ itemId: String) {
        stateLock.lock()
        activeRunningItemIds.insert(itemId)
        stateLock.unlock()
    }

    private func unregisterRunningItem(_ itemId: String) {
        stateLock.lock()
        activeRunningItemIds.remove(itemId)
        stateLock.unlock()
    }

    private func isItemActivelyRunning(_ itemId: String) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return activeRunningItemIds.contains(itemId)
    }

    private func registerActiveCooldown(jobId: String, task: Task<BatchThermalDecision, Never>) {
        stateLock.lock()
        activeCooldownTasks[jobId] = task
        stateLock.unlock()
    }

    private func unregisterActiveCooldown(jobId: String, task: Task<BatchThermalDecision, Never>) {
        stateLock.lock()
        if activeCooldownTasks[jobId] == task {
            activeCooldownTasks.removeValue(forKey: jobId)
        }
        stateLock.unlock()
    }

    private func cancelActiveCooldown(forJobId jobId: String) {
        stateLock.lock()
        let task = activeCooldownTasks.removeValue(forKey: jobId)
        stateLock.unlock()
        task?.cancel()
    }

    private func cancelAllActiveCooldowns() {
        stateLock.lock()
        let tasks = Array(activeCooldownTasks.values)
        activeCooldownTasks.removeAll()
        stateLock.unlock()
        for task in tasks {
            task.cancel()
        }
    }

    private func emitSnapshot(_ snapshot: BatchJobSnapshot) {
        let currentObservers = snapshotObservers()
        for obs in currentObservers {
            obs.onJobSnapshotUpdated(snapshot)
        }
    }

    private func emitItemProgress(jobId: String, itemId: String, progress: Double, status: BatchItemStatus) {
        let currentObservers = snapshotObservers()
        for obs in currentObservers {
            obs.onItemProgressUpdated(jobId, itemId, progress, status)
        }
    }

    private func emitTrashConfirmationRequired(jobId: String, pendingCount: Int64) {
        let currentObservers = snapshotObservers()
        for obs in currentObservers {
            obs.onTrashConfirmationRequired(jobId, pendingCount)
        }
    }

    private func emitThermalPaused(jobId: String, reason: String) {
        let currentObservers = snapshotObservers()
        for obs in currentObservers {
            obs.onThermalPaused(jobId, reason)
        }
    }

    private func snapshotObservers() -> [BatchQueueObserver] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return Array(observers.values)
    }

    private func currentEpochMs() -> Int64 {
        return Int64((clockProvider().timeIntervalSince1970 * 1000.0).rounded())
    }
}
