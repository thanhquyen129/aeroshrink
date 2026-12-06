import XCTest
@testable import Runner

private final class MutableDiskSpaceProvider: DiskSpaceProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: Int64

    init(_ initial: Int64) {
        self.bytes = initial
    }

    func set(_ next: Int64) {
        lock.lock()
        bytes = next
        lock.unlock()
    }

    func availableBytes(for directoryURL: URL) -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return bytes
    }
}

private final class FakeGalleryCommitter: GalleryCommitOperating, @unchecked Sendable {
    private let storageGuard: StorageGuard
    private let lock = NSLock()
    private var committedUris = Set<String>()
    var onCommitSuccess: (() -> Void)?

    init(storageGuard: StorageGuard) {
        self.storageGuard = storageGuard
    }

    func stageInput(item: StoredBatchItem, isCancelled: @escaping @Sendable () -> Bool) async -> StageInputOutcome {
        if isCancelled() {
            return .failed(.unknown, "Cancelled")
        }
        let preflight = storageGuard.checkPreflight(inputFileSizeBytes: item.originalSizeBytes)
        guard preflight.hasEnoughSpace else {
            return .failed(.insufficientStorage, "Insufficient storage for \(item.itemId)")
        }
        return .ready(
            StagedMediaInput(
                localURL: URL(fileURLWithPath: item.sourceUri),
                originalSizeBytes: item.originalSizeBytes,
                isStagedCopy: false,
                photoAssetIdentifier: nil
            )
        )
    }

    func commitCompressedFile(
        tempOutputURL: URL,
        item: StoredBatchItem,
        originalPhotoAssetId: String?,
        stripPrivacyMetadata: Bool
    ) async -> GalleryCommitOutcome {
        guard FileManager.default.fileExists(atPath: tempOutputURL.path) else {
            return .failed(.outputValidationFailed, "Temp output missing")
        }
        let uri = "ph_committed_\(item.itemId)"
        lock.lock()
        committedUris.insert(uri)
        let hook = onCommitSuccess
        lock.unlock()
        hook?()
        return .committed(committedUri: uri)
    }

    func verifyAssetExists(uri: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return committedUris.contains(uri)
    }

    func probeGalleryUri(_ uri: String) -> (exists: Bool, sizeBytes: Int64) {
        let exists = verifyAssetExists(uri: uri)
        return exists ? (true, 1024) : (false, 0)
    }

    func removeCommittedUri(_ uri: String) {
        lock.lock()
        committedUris.remove(uri)
        lock.unlock()
    }

    func requestTrashOriginals(
        jobId: String,
        database: BatchQueueDatabase,
        nowMs: Int64
    ) async -> TrashOriginalsResult {
        return await requestTrashOriginalUris(
            jobId: jobId,
            originalUris: [],
            database: database,
            nowMs: nowMs
        )
    }

    func requestTrashOriginalUris(
        jobId: String,
        originalUris: [String],
        database: BatchQueueDatabase,
        nowMs: Int64
    ) async -> TrashOriginalsResult {
        let allPending = (try? database.listSafetyNetMappings(jobId: jobId, pendingTrashOnly: true)) ?? []
        let pending: [SafetyNetItemMapping]
        if originalUris.isEmpty {
            pending = allPending
        } else {
            pending = allPending.filter { originalUris.contains($0.originalUri) }
        }
        var verifiedIds: [String] = []
        var skipped: Int64 = 0
        var bytes: Int64 = 0
        for mapping in pending {
            if verifyAssetExists(uri: mapping.compressedUri) {
                verifiedIds.append(mapping.mappingId)
                bytes += mapping.originalSizeBytes
            } else {
                skipped += 1
            }
        }
        guard !verifiedIds.isEmpty else {
            return TrashOriginalsResult(
                jobId: jobId,
                status: .nothingToTrash,
                requestedCount: Int64(pending.count),
                trashedCount: 0,
                skippedNonGalleryCount: skipped,
                bytesMarkedForTrash: 0,
                trashExpiresAtEpochMs: 0,
                message: "Compressed copy missing; refused to trash originals."
            )
        }
        let expires = nowMs + BatchQueueDatabase.safetyNetRetentionMs
        try? database.markMappingsTrashed(
            jobId: jobId,
            mappingIds: verifiedIds,
            trashedAtMs: nowMs,
            trashExpiresAtMs: expires,
            trashStatus: verifiedIds.count == pending.count ? .trashed : .partial,
            markJobCompleted: verifiedIds.count == pending.count
        )
        return TrashOriginalsResult(
            jobId: jobId,
            status: .trashed,
            requestedCount: Int64(verifiedIds.count),
            trashedCount: Int64(verifiedIds.count),
            skippedNonGalleryCount: skipped,
            bytesMarkedForTrash: bytes,
            trashExpiresAtEpochMs: expires,
            message: "Trashed"
        )
    }
}

private final class InstrumentedFakeMediaCompressor: BatchMediaCompressing, @unchecked Sendable {
    private let storageGuard: StorageGuard
    private let delayNs: UInt64
    private let lock = NSLock()
    private var activeVideos = 0
    private var activeImages = 0
    private var maxVideos = 0
    private var maxImages = 0
    private var overlapDetected = false

    init(storageGuard: StorageGuard, delayNs: UInt64 = 20_000_000) {
        self.storageGuard = storageGuard
        self.delayNs = delayNs
    }

    func metrics() -> (maxVideos: Int, maxImages: Int, overlapDetected: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (maxVideos, maxImages, overlapDetected)
    }

    func compressImage(
        request: EngineCompressionRequest,
        originalSizeBytes: Int64,
        isCancelled: @escaping @Sendable () -> Bool,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async -> EngineCompressionResult {
        lock.lock()
        activeImages += 1
        maxImages = max(maxImages, activeImages)
        if activeVideos > 0 { overlapDetected = true }
        lock.unlock()

        defer {
            lock.lock()
            activeImages -= 1
            lock.unlock()
        }

        if delayNs > 0 {
            try? await Task.sleep(nanoseconds: delayNs)
        }
        if isCancelled() {
            return EngineCompressionResult(taskId: request.taskId, status: .cancelled, originalSizeBytes: originalSizeBytes, compressedSizeBytes: 0, durationMs: 5, errorCode: .none, outputTempPath: nil, outputMimeType: nil, errorMessage: "Cancelled")
        }

        onProgress(0.5)
        guard let tempURL = try? storageGuard.createTempOutputFile(taskId: request.taskId, extension: "heic") else {
            return EngineCompressionResult(taskId: request.taskId, status: .failed, originalSizeBytes: originalSizeBytes, compressedSizeBytes: 0, durationMs: 5, errorCode: .unknown, outputTempPath: nil, outputMimeType: nil, errorMessage: "Temp failed")
        }
        let compressedBytes = max(128, originalSizeBytes / 2)
        try? Data(repeating: 0xAA, count: 256).write(to: tempURL)
        onProgress(1.0)
        return EngineCompressionResult(
            taskId: request.taskId,
            status: .success,
            originalSizeBytes: originalSizeBytes,
            compressedSizeBytes: compressedBytes,
            durationMs: 10,
            errorCode: .none,
            outputTempPath: tempURL.path,
            outputMimeType: "image/heic",
            errorMessage: nil
        )
    }

    func compressVideo(
        request: EngineCompressionRequest,
        originalSizeBytes: Int64,
        isCancelled: @escaping @Sendable () -> Bool,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async -> EngineCompressionResult {
        lock.lock()
        activeVideos += 1
        maxVideos = max(maxVideos, activeVideos)
        if activeImages > 0 { overlapDetected = true }
        lock.unlock()

        defer {
            lock.lock()
            activeVideos -= 1
            lock.unlock()
        }

        if delayNs > 0 {
            try? await Task.sleep(nanoseconds: delayNs)
        }
        if isCancelled() {
            return EngineCompressionResult(taskId: request.taskId, status: .cancelled, originalSizeBytes: originalSizeBytes, compressedSizeBytes: 0, durationMs: 5, errorCode: .none, outputTempPath: nil, outputMimeType: nil, errorMessage: "Cancelled")
        }

        onProgress(0.5)
        guard let tempURL = try? storageGuard.createTempOutputFile(taskId: request.taskId, extension: "mp4") else {
            return EngineCompressionResult(taskId: request.taskId, status: .failed, originalSizeBytes: originalSizeBytes, compressedSizeBytes: 0, durationMs: 5, errorCode: .unknown, outputTempPath: nil, outputMimeType: nil, errorMessage: "Temp failed")
        }
        let compressedBytes = max(512, originalSizeBytes / 2)
        try? Data(repeating: 0xBB, count: 512).write(to: tempURL)
        onProgress(1.0)
        return EngineCompressionResult(
            taskId: request.taskId,
            status: .success,
            originalSizeBytes: originalSizeBytes,
            compressedSizeBytes: compressedBytes,
            durationMs: 20,
            errorCode: .none,
            outputTempPath: tempURL.path,
            outputMimeType: "video/mp4",
            errorMessage: nil
        )
    }

    func cancelVideo(taskId: String) {}
    func cancelAllVideos() {}
}

final class BatchQueueCoordinatorTests: XCTestCase {
    private var tempRoot: URL!
    private var dbURL: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("aeroshrink_coord_tests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        dbURL = tempRoot.appendingPathComponent("queue.db")
    }

    override func tearDownWithError() throws {
        if let root = tempRoot {
            try? FileManager.default.removeItem(at: root)
        }
    }

    func testMutualExclusionConcurrency1VideoOrUpTo3ImagesZeroOverlap() async throws {
        let disk = MutableDiskSpaceProvider(500_000_000)
        let guardUtil = StorageGuard(workParentDirectory: tempRoot, diskSpaceProvider: disk)
        let db = try BatchQueueDatabase(databaseURL: dbURL)
        defer { db.close() }

        let imageLimiter = ImageConcurrencyLimiter(thermalLevelProvider: { .nominal }, maxNominalPermits: 3)
        let videoGate = VideoConcurrencyGate(thermalLevelProvider: { .nominal })
        let thermalCtrl = BatchThermalController(thermalProvider: { .nominal }, processorCount: 6)
        let slotCtrl = BatchSlotController(imageConcurrencyLimiter: imageLimiter, videoConcurrencyGate: videoGate)
        let committer = FakeGalleryCommitter(storageGuard: guardUtil)
        let compressor = InstrumentedFakeMediaCompressor(storageGuard: guardUtil, delayNs: 35_000_000)

        let coordinator = BatchQueueCoordinator(
            database: db,
            storageGuard: guardUtil,
            thermalController: thermalCtrl,
            slotController: slotCtrl,
            galleryCommitter: committer,
            mediaCompressor: compressor
        )

        // Mixed sequence: 5 images -> 2 videos -> 4 images
        var items: [BatchItemInput] = []
        let pattern: [BatchMediaType] = [.image, .image, .image, .image, .image, .video, .video, .image, .image, .image, .image]
        for (idx, type) in pattern.enumerated() {
            items.append(
                BatchItemInput(
                    itemId: "mix_\(idx)",
                    sourceUri: "/fake/mix_\(idx)",
                    displayName: "mix_\(idx)",
                    mediaType: type,
                    originalSizeBytes: 2_000_000,
                    albumName: nil,
                    creationTimeEpochMs: nil,
                    targetSizeBytes: nil,
                    maxDimensionPx: nil,
                    muteAudio: false
                )
            )
        }

        _ = try coordinator.enqueueBatch(
            EnqueueBatchRequest(
                jobId: "job_mutex",
                trigger: .manual,
                preset: .smartBalance,
                outputFormat: .autoOptimal,
                stripPrivacyMetadata: false,
                autoCommitToGallery: true,
                items: items
            )
        )
        await coordinator.waitForIdle()

        let snap = try XCTUnwrap(try coordinator.getJobSnapshot(jobId: "job_mutex"))
        XCTAssertEqual(snap.status, .awaitingTrash)
        XCTAssertEqual(snap.committedCount, Int64(pattern.count))
        XCTAssertEqual(snap.pendingTrashCount, Int64(pattern.count))

        let compressorMetrics = compressor.metrics()
        XCTAssertEqual(compressorMetrics.maxVideos, 1)
        XCTAssertLessThanOrEqual(compressorMetrics.maxImages, 3)
        XCTAssertGreaterThanOrEqual(compressorMetrics.maxImages, 2, "Images should run concurrently up to limit when no video is active")
        XCTAssertFalse(compressorMetrics.overlapDetected, "Video and image must NEVER execute simultaneously")

        let slotMetrics = slotCtrl.invariantMetrics()
        XCTAssertEqual(slotMetrics.maxVideos, 1)
        XCTAssertLessThanOrEqual(slotMetrics.maxImages, 3)
        XCTAssertFalse(slotMetrics.hadOverlap)

        // Temp directory must be completely empty after commit (0 temp leaks)
        let leftover = (try? FileManager.default.contentsOfDirectory(atPath: guardUtil.workDirectory.path)) ?? []
        XCTAssertTrue(leftover.isEmpty)
    }

    func testMidBatchDiskFullPausesGracefullyWithZeroTempLeaks() async throws {
        let disk = MutableDiskSpaceProvider(500_000_000)
        let guardUtil = StorageGuard(workParentDirectory: tempRoot, diskSpaceProvider: disk)
        let db = try BatchQueueDatabase(databaseURL: dbURL)
        defer { db.close() }

        let imageLimiter = ImageConcurrencyLimiter(thermalLevelProvider: { .nominal }, maxNominalPermits: 1)
        let videoGate = VideoConcurrencyGate(thermalLevelProvider: { .nominal })
        // processorCount = 2 -> effectiveImageLimit = 1 so item-by-item disk depletion is 100% deterministic
        let thermalCtrl = BatchThermalController(thermalProvider: { .nominal }, processorCount: 2)
        let slotCtrl = BatchSlotController(imageConcurrencyLimiter: imageLimiter, videoConcurrencyGate: videoGate)
        let committer = FakeGalleryCommitter(storageGuard: guardUtil)
        let compressor = InstrumentedFakeMediaCompressor(storageGuard: guardUtil, delayNs: 5_000_000)

        var commitsSoFar = 0
        committer.onCommitSuccess = {
            commitsSoFar += 1
            if commitsSoFar == 5 {
                // Drop free space below 1.5x (1_000_000 * 1.5 = 1_500_000) right after item 5 commits
                disk.set(1_000_000)
            }
        }

        let coordinator = BatchQueueCoordinator(
            database: db,
            storageGuard: guardUtil,
            thermalController: thermalCtrl,
            slotController: slotCtrl,
            galleryCommitter: committer,
            mediaCompressor: compressor
        )

        var items: [BatchItemInput] = []
        for idx in 1...10 {
            items.append(
                BatchItemInput(
                    itemId: "disk_\(idx)",
                    sourceUri: "/fake/disk_\(idx)",
                    displayName: "disk_\(idx).jpg",
                    mediaType: .image,
                    originalSizeBytes: 1_000_000,
                    albumName: nil,
                    creationTimeEpochMs: nil,
                    targetSizeBytes: nil,
                    maxDimensionPx: nil,
                    muteAudio: false
                )
            )
        }

        _ = try coordinator.enqueueBatch(
            EnqueueBatchRequest(
                jobId: "job_disk_full",
                trigger: .manual,
                preset: .smartBalance,
                outputFormat: .autoOptimal,
                stripPrivacyMetadata: false,
                autoCommitToGallery: true,
                items: items
            )
        )
        await coordinator.waitForIdle()

        let snap = try XCTUnwrap(try coordinator.getJobSnapshot(jobId: "job_disk_full"))
        XCTAssertEqual(snap.status, .paused)
        XCTAssertEqual(snap.committedCount, 5)
        XCTAssertEqual(snap.failedCount, 1)
        XCTAssertEqual(snap.queuedCount, 4, "Items 7..10 must remain safely QUEUED for resume")

        let failedItem = try XCTUnwrap(try coordinator.listJobItems(jobId: "job_disk_full").first(where: { $0.itemId == "disk_6" }))
        XCTAssertEqual(failedItem.status, .failed)
        XCTAssertEqual(failedItem.errorCode, .insufficientStorage)

        // Zero temp file leaks
        let leftover = (try? FileManager.default.contentsOfDirectory(atPath: guardUtil.workDirectory.path)) ?? []
        XCTAssertTrue(leftover.isEmpty, "aeroshrink_work/ must contain 0 files after mid-batch disk full pause")
    }

    func testCrashRecoveryResumesCleanlyWithZeroDuplicateCommitsAndZeroOrphans() async throws {
        let disk = MutableDiskSpaceProvider(500_000_000)
        let guardUtil = StorageGuard(workParentDirectory: tempRoot, diskSpaceProvider: disk)
        let db = try BatchQueueDatabase(databaseURL: dbURL)
        defer { db.close() }

        let nowMs: Int64 = 1_700_000_000_000
        var items: [BatchItemInput] = []
        for idx in 0..<20 {
            items.append(
                BatchItemInput(
                    itemId: "cr_\(idx)",
                    sourceUri: "/fake/cr_\(idx)",
                    displayName: "cr_\(idx).jpg",
                    mediaType: idx % 7 == 0 ? .video : .image,
                    originalSizeBytes: 2_000_000,
                    albumName: nil,
                    creationTimeEpochMs: nil,
                    targetSizeBytes: nil,
                    maxDimensionPx: nil,
                    muteAudio: false
                )
            )
        }

        _ = try db.enqueueJob(
            request: EnqueueBatchRequest(
                jobId: "job_crash_resume",
                trigger: .manual,
                preset: .smartBalance,
                outputFormat: .autoOptimal,
                stripPrivacyMetadata: false,
                autoCommitToGallery: true,
                items: items
            ),
            nowMs: nowMs
        )

        let stored = try db.listJobItems(jobId: "job_crash_resume")
        // Simulate 5 items already committed prior to OS kill
        for idx in 0..<5 {
            try db.commitItemAtomically(
                jobId: "job_crash_resume",
                item: stored[idx],
                originalSizeBytes: 2_000_000,
                compressedSizeBytes: 1_000_000,
                committedUri: "ph_committed_cr_\(idx)",
                nowMs: nowMs + Int64(idx)
            )
        }

        // Simulate 3 items mid-flight (RUNNING) with real temp files on disk when OS killed process
        try db.markJobStatus(jobId: "job_crash_resume", status: .running, nowMs: nowMs + 50)
        for idx in 5..<8 {
            XCTAssertTrue(try db.markItemRunning(itemId: "cr_\(idx)", nowMs: nowMs + 60))
            let orphanFile = try guardUtil.createTempOutputFile(taskId: "cr_\(idx)", extension: "heic")
            try Data(repeating: 0x77, count: 1024).write(to: orphanFile)
            try db.updateItemTempOutputPath(itemId: "cr_\(idx)", tempOutputPath: orphanFile.path, nowMs: nowMs + 61)
        }

        // Boot fresh coordinator & recover
        let imageLimiter = ImageConcurrencyLimiter(thermalLevelProvider: { .nominal }, maxNominalPermits: 3)
        let videoGate = VideoConcurrencyGate(thermalLevelProvider: { .nominal })
        let thermalCtrl = BatchThermalController(thermalProvider: { .nominal }, processorCount: 6)
        let slotCtrl = BatchSlotController(imageConcurrencyLimiter: imageLimiter, videoConcurrencyGate: videoGate)
        let committer = FakeGalleryCommitter(storageGuard: guardUtil)
        let compressor = InstrumentedFakeMediaCompressor(storageGuard: guardUtil, delayNs: 5_000_000)

        let coordinator = BatchQueueCoordinator(
            database: db,
            storageGuard: guardUtil,
            thermalController: thermalCtrl,
            slotController: slotCtrl,
            galleryCommitter: committer,
            mediaCompressor: compressor
        )

        let recoveredJobs = try coordinator.recoverAndResumeInterruptedJobs()
        XCTAssertEqual(recoveredJobs.map(\.jobId), ["job_crash_resume"])

        // Verify all 3 orphan temp dirs were wiped immediately on recovery
        for idx in 5..<8 {
            let taskDir = guardUtil.workDirectory.appendingPathComponent("cr_\(idx)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: taskDir.path))
        }

        await coordinator.waitForIdle()

        let finalSnap = try XCTUnwrap(try coordinator.getJobSnapshot(jobId: "job_crash_resume"))
        XCTAssertEqual(finalSnap.status, .awaitingTrash)
        XCTAssertEqual(finalSnap.committedCount, 20)
        XCTAssertEqual(finalSnap.failedCount, 0)

        // Verify 0 duplicate mappings in safety_net_mappings
        let mappings = try coordinator.listSafetyNetMappings(jobId: "job_crash_resume")
        XCTAssertEqual(mappings.count, 20)
        XCTAssertEqual(Set(mappings.map(\.itemId)).count, 20)

        // Verify trash refuses if compressed copy is missing
        committer.removeCommittedUri("ph_committed_cr_10")
        let trashResult = await coordinator.requestTrashOriginals(jobId: "job_crash_resume")
        XCTAssertEqual(trashResult.status, .trashed)
        // 5 pre-committed URIs weren't in FakeGalleryCommitter's in-memory set + 1 removed = 6 skipped, 14 trashed
        XCTAssertEqual(trashResult.trashedCount, 14)
        XCTAssertEqual(trashResult.skippedNonGalleryCount, 6)
    }

    func testPauseJobCancelsSeriousThermalCooldownImmediatelyWithoutAttemptIncrement() async throws {
        let disk = MutableDiskSpaceProvider(500_000_000)
        let guardUtil = StorageGuard(workParentDirectory: tempRoot, diskSpaceProvider: disk)
        let db = try BatchQueueDatabase(databaseURL: dbURL)
        defer { db.close() }

        let imageLimiter = ImageConcurrencyLimiter(thermalLevelProvider: { .nominal }, maxNominalPermits: 1)
        let videoGate = VideoConcurrencyGate(thermalLevelProvider: { .nominal })
        // Real TaskSleepProvider with serious thermal state -> enters 5s sleep immediately
        let thermalCtrl = BatchThermalController(
            thermalProvider: { .serious },
            sleepProvider: TaskSleepProvider(),
            processorCount: 4
        )
        let slotCtrl = BatchSlotController(imageConcurrencyLimiter: imageLimiter, videoConcurrencyGate: videoGate)
        let committer = FakeGalleryCommitter(storageGuard: guardUtil)
        let compressor = InstrumentedFakeMediaCompressor(storageGuard: guardUtil, delayNs: 5_000_000)

        let coordinator = BatchQueueCoordinator(
            database: db,
            storageGuard: guardUtil,
            thermalController: thermalCtrl,
            slotController: slotCtrl,
            galleryCommitter: committer,
            mediaCompressor: compressor
        )

        _ = try coordinator.enqueueBatch(
            EnqueueBatchRequest(
                jobId: "job_cooldown_cancel",
                trigger: .manual,
                preset: .smartBalance,
                outputFormat: .autoOptimal,
                stripPrivacyMetadata: false,
                autoCommitToGallery: true,
                items: [
                    BatchItemInput(
                        itemId: "cool_1",
                        sourceUri: "/fake/cool_1",
                        displayName: "cool_1.jpg",
                        mediaType: .image,
                        originalSizeBytes: 1_000_000,
                        albumName: nil,
                        creationTimeEpochMs: nil,
                        targetSizeBytes: nil,
                        maxDimensionPx: nil,
                        muteAudio: false
                    )
                ]
            )
        )

        // Allow driver to enter the 5-second thermal cooldown sleep
        try await Task.sleep(nanoseconds: 80_000_000)

        let startedPause = Date()
        try await coordinator.pauseJob(jobId: "job_cooldown_cancel", reason: "User paused during cooldown")
        await coordinator.waitForIdle()
        let elapsedSeconds = Date().timeIntervalSince(startedPause)

        XCTAssertLessThan(elapsedSeconds, 1.5, "pauseJob must cancel 5s/15s thermal cooldown Task.sleep immediately")
        let snap = try XCTUnwrap(try coordinator.getJobSnapshot(jobId: "job_cooldown_cancel"))
        XCTAssertEqual(snap.status, .paused)

        let storedItems = try db.listJobItems(jobId: "job_cooldown_cancel")
        XCTAssertEqual(storedItems.count, 1)
        XCTAssertEqual(storedItems[0].status, .queued)
        XCTAssertEqual(storedItems[0].attemptCount, 0)
    }

    func testRunJobToCompletionOrPauseResumesPausedAndThermalPausedOvernightJobs() async throws {
        let disk = MutableDiskSpaceProvider(500_000_000)
        let guardUtil = StorageGuard(workParentDirectory: tempRoot, diskSpaceProvider: disk)
        let db = try BatchQueueDatabase(databaseURL: dbURL)
        defer { db.close() }

        let nowMs: Int64 = 1_750_000_000_000
        for (jobId, initialStatus) in [("ov_paused", BatchJobStatus.paused), ("ov_thermal", BatchJobStatus.thermalPaused)] {
            _ = try db.enqueueJob(
                request: EnqueueBatchRequest(
                    jobId: jobId,
                    trigger: .overnight,
                    preset: .smartBalance,
                    outputFormat: .autoOptimal,
                    stripPrivacyMetadata: false,
                    autoCommitToGallery: true,
                    items: [
                        BatchItemInput(
                            itemId: "\(jobId)_item_1",
                            sourceUri: "/fake/\(jobId)_1",
                            displayName: "\(jobId)_1.jpg",
                            mediaType: .image,
                            originalSizeBytes: 1_500_000,
                            albumName: nil,
                            creationTimeEpochMs: nil,
                            targetSizeBytes: nil,
                            maxDimensionPx: nil,
                            muteAudio: false
                        )
                    ]
                ),
                nowMs: nowMs
            )
            try db.markJobStatus(jobId: jobId, status: initialStatus, nowMs: nowMs + 10)
        }

        let imageLimiter = ImageConcurrencyLimiter(thermalLevelProvider: { .nominal }, maxNominalPermits: 2)
        let videoGate = VideoConcurrencyGate(thermalLevelProvider: { .nominal })
        let thermalCtrl = BatchThermalController(thermalProvider: { .nominal }, processorCount: 4)
        let slotCtrl = BatchSlotController(imageConcurrencyLimiter: imageLimiter, videoConcurrencyGate: videoGate)
        let committer = FakeGalleryCommitter(storageGuard: guardUtil)
        let compressor = InstrumentedFakeMediaCompressor(storageGuard: guardUtil, delayNs: 5_000_000)

        let coordinator = BatchQueueCoordinator(
            database: db,
            storageGuard: guardUtil,
            thermalController: thermalCtrl,
            slotController: slotCtrl,
            galleryCommitter: committer,
            mediaCompressor: compressor
        )

        let pausedResumed = await coordinator.runJobToCompletionOrPause(jobId: "ov_paused", shouldStop: { false })
        XCTAssertEqual(pausedResumed?.status, .awaitingTrash)
        XCTAssertEqual(pausedResumed?.committedCount, 1)

        let thermalResumed = await coordinator.runJobToCompletionOrPause(jobId: "ov_thermal", shouldStop: { false })
        XCTAssertEqual(thermalResumed?.status, .awaitingTrash)
        XCTAssertEqual(thermalResumed?.committedCount, 1)
    }

    func testContainerBackedMediaEngineBridgeDisposePreservesSharedVideoGate() {
        let guardUtil = StorageGuard(workParentDirectory: tempRoot)
        let thermal = ThermalMonitor()
        let sharedVideoGate = VideoConcurrencyGate(thermalLevelProvider: { .nominal })
        XCTAssertTrue(sharedVideoGate.tryAcquire(taskId: "batch_video_in_flight"))

        let bridge = MediaEngineBridge(
            storageGuard: guardUtil,
            thermalMonitor: thermal,
            onThermalLevelChanged: { _ in },
            videoConcurrencyGate: sharedVideoGate,
            dispatchToMain: false,
            ownsSharedResources: false
        )
        bridge.dispose()

        XCTAssertEqual(
            sharedVideoGate.currentActiveTaskId,
            "batch_video_in_flight",
            "Disposing a shared-container MediaEngineBridge must NOT reset shared VideoConcurrencyGate"
        )
        sharedVideoGate.release(taskId: "batch_video_in_flight")
    }
}
