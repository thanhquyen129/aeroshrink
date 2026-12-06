import Flutter
import Foundation

/// Pigeon HostApi bridge exposing AeroShrink's persistent SQLite batch queue,
/// thermal guard, 4-step safe PhotoKit commit/trash, Overnight `BGProcessingTask`,
/// and iOS Bedside Mode to Flutter.
final class BatchQueueBridge: BatchQueueHostApi, @unchecked Sendable {
    private static let observerId = "com.tbapp.aeroshrink.bridge.batch_queue"

    private let coordinator: BatchQueueCoordinator
    private let overnightTaskManager: OvernightBackgroundTaskManager
    private let bedsideController: BedsideModeController
    private let onJobSnapshotUpdated: (BatchJobSnapshot) -> Void
    private let onItemProgressUpdated: (String, String, Double, BatchItemStatus) -> Void
    private let onBedsideModeChanged: (BedsideModeStatus) -> Void
    private let onTrashConfirmationRequired: (String, Int64) -> Void
    private let dispatchToMain: Bool

    private let stateLock = NSLock()
    private var isDisposed = false

    convenience init(
        binaryMessenger: FlutterBinaryMessenger,
        container: AeroShrinkEngineContainer = .shared
    ) {
        let progressApi = BatchQueueProgressApi(binaryMessenger: binaryMessenger)
        self.init(
            coordinator: container.batchCoordinator,
            overnightTaskManager: container.overnightTaskManager,
            thermalMonitor: container.thermalMonitor,
            onJobSnapshotUpdated: { snapshot in
                progressApi.onJobSnapshotUpdated(snapshot: snapshot) { _ in }
            },
            onItemProgressUpdated: { jobId, itemId, progress, status in
                progressApi.onItemProgressUpdated(
                    jobId: jobId,
                    itemId: itemId,
                    progress: progress,
                    status: status
                ) { _ in }
            },
            onBedsideModeChanged: { status in
                progressApi.onBedsideModeChanged(status: status) { _ in }
            },
            onTrashConfirmationRequired: { jobId, pendingCount in
                progressApi.onTrashConfirmationRequired(jobId: jobId, pendingCount: pendingCount) { _ in }
            },
            dispatchToMain: true,
            lifetimeUnlockedProvider: { container.lifetimeUnlock.isUnlocked() }
        )
    }

    init(
        coordinator: BatchQueueCoordinator,
        overnightTaskManager: OvernightBackgroundTaskManager,
        thermalMonitor: ThermalMonitor,
        bedsideController: BedsideModeController? = nil,
        onJobSnapshotUpdated: @escaping (BatchJobSnapshot) -> Void = { _ in },
        onItemProgressUpdated: @escaping (String, String, Double, BatchItemStatus) -> Void = { _, _, _, _ in },
        onBedsideModeChanged: @escaping (BedsideModeStatus) -> Void = { _ in },
        onTrashConfirmationRequired: @escaping (String, Int64) -> Void = { _, _ in },
        dispatchToMain: Bool = false,
        lifetimeUnlockedProvider: @escaping () -> Bool = { true }
    ) {
        self.coordinator = coordinator
        self.overnightTaskManager = overnightTaskManager
        self.onJobSnapshotUpdated = onJobSnapshotUpdated
        self.onItemProgressUpdated = onItemProgressUpdated
        self.onBedsideModeChanged = onBedsideModeChanged
        self.onTrashConfirmationRequired = onTrashConfirmationRequired
        self.dispatchToMain = dispatchToMain

        if let provided = bedsideController {
            self.bedsideController = provided
        } else {
            let db = coordinator.database
            self.bedsideController = BedsideModeController(
                thermalLevelProvider: { thermalMonitor.currentThermalLevel() },
                minBatteryPercentProvider: {
                    (try? db.loadOvernightConfig().minBatteryPercent) ?? BedsideModeController.defaultMinBatteryPercent
                },
                onStatusChanged: { status in
                    if dispatchToMain {
                        DispatchQueue.main.async {
                            onBedsideModeChanged(status)
                        }
                    } else {
                        onBedsideModeChanged(status)
                    }
                },
                onControlledPauseRequested: { jobId, targetStatus, reason in
                    Task {
                        await coordinator.pauseForControlledStop(
                            jobId: jobId,
                            targetJobStatus: targetStatus,
                            reason: reason
                        )
                    }
                },
                lifetimeUnlockedProvider: lifetimeUnlockedProvider
            )
        }
    }

    deinit {
        dispose()
    }

    func start() {
        stateLock.lock()
        let disposed = isDisposed
        stateLock.unlock()
        guard !disposed else { return }

        coordinator.addObserver(
            id: Self.observerId,
            observer: BatchQueueObserver(
                onJobSnapshotUpdated: { [weak self] snapshot in
                    guard let self = self else { return }
                    self.bedsideController.handleJobSnapshotUpdated(snapshot)
                    self.deliverToMain { [weak self] in
                        guard let self = self, !self.isBridgeDisposed() else { return }
                        self.onJobSnapshotUpdated(snapshot)
                    }
                },
                onItemProgressUpdated: { [weak self] jobId, itemId, progress, status in
                    guard let self = self else { return }
                    self.deliverToMain { [weak self] in
                        guard let self = self, !self.isBridgeDisposed() else { return }
                        self.onItemProgressUpdated(jobId, itemId, progress, status)
                    }
                },
                onTrashConfirmationRequired: { [weak self] jobId, pendingCount in
                    guard let self = self else { return }
                    self.deliverToMain { [weak self] in
                        guard let self = self, !self.isBridgeDisposed() else { return }
                        self.onTrashConfirmationRequired(jobId, pendingCount)
                    }
                },
                onThermalPaused: { [weak self] jobId, reason in
                    guard let self = self else { return }
                    self.bedsideController.handleThermalPaused(jobId: jobId, reason: reason)
                }
            )
        )
    }

    func dispose() {
        stateLock.lock()
        let shouldDispose = !isDisposed
        isDisposed = true
        stateLock.unlock()

        if shouldDispose {
            _ = bedsideController.stop(reason: "Bridge disposed.", pauseActiveJob: false)
            coordinator.removeObserver(id: Self.observerId)
        }
    }

    // MARK: - BatchQueueHostApi

    func enqueueBatch(
        request: EnqueueBatchRequest,
        completion: @escaping (Result<BatchJobSnapshot, Error>) -> Void
    ) {
        Task { [weak self] in
            guard let self = self else { return }
            do {
                let snapshot = try self.coordinator.enqueueBatch(request, startImmediately: true)
                self.deliverToMain { completion(.success(snapshot)) }
            } catch {
                self.deliverToMain { completion(.failure(error)) }
            }
        }
    }

    func getJobSnapshot(
        jobId: String,
        completion: @escaping (Result<BatchJobSnapshot?, Error>) -> Void
    ) {
        Task { [weak self] in
            guard let self = self else { return }
            do {
                let snapshot = try self.coordinator.getJobSnapshot(jobId: jobId)
                self.deliverToMain { completion(.success(snapshot)) }
            } catch {
                self.deliverToMain { completion(.failure(error)) }
            }
        }
    }

    func listActiveAndRecentJobs(
        limit: Int64,
        completion: @escaping (Result<[BatchJobSnapshot], Error>) -> Void
    ) {
        Task { [weak self] in
            guard let self = self else { return }
            do {
                let snapshots = try self.coordinator.listActiveAndRecentJobs(limit: Int(limit))
                self.deliverToMain { completion(.success(snapshots)) }
            } catch {
                self.deliverToMain { completion(.failure(error)) }
            }
        }
    }

    func listJobItems(
        jobId: String,
        completion: @escaping (Result<[BatchItemSnapshot], Error>) -> Void
    ) {
        Task { [weak self] in
            guard let self = self else { return }
            do {
                let items = try self.coordinator.listJobItems(jobId: jobId)
                self.deliverToMain { completion(.success(items)) }
            } catch {
                self.deliverToMain { completion(.failure(error)) }
            }
        }
    }

    func pauseJob(
        jobId: String,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        Task { [weak self] in
            guard let self = self else { return }
            do {
                try await self.coordinator.pauseJob(jobId: jobId)
                self.deliverToMain { completion(.success(())) }
            } catch {
                self.deliverToMain { completion(.failure(error)) }
            }
        }
    }

    func resumeJob(
        jobId: String,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        Task { [weak self] in
            guard let self = self else { return }
            do {
                try self.coordinator.resumeJob(jobId: jobId)
                self.deliverToMain { completion(.success(())) }
            } catch {
                self.deliverToMain { completion(.failure(error)) }
            }
        }
    }

    func cancelJob(
        jobId: String,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        Task { [weak self] in
            guard let self = self else { return }
            do {
                try await self.coordinator.cancelJob(jobId: jobId)
                self.deliverToMain { completion(.success(())) }
            } catch {
                self.deliverToMain { completion(.failure(error)) }
            }
        }
    }

    func recoverAndResumeInterruptedJobs(
        completion: @escaping (Result<[BatchJobSnapshot], Error>) -> Void
    ) {
        Task { [weak self] in
            guard let self = self else { return }
            do {
                let resumed = try self.coordinator.recoverAndResumeInterruptedJobs()
                self.deliverToMain { completion(.success(resumed)) }
            } catch {
                self.deliverToMain { completion(.failure(error)) }
            }
        }
    }

    func requestTrashOriginals(
        jobId: String,
        completion: @escaping (Result<TrashOriginalsResult, Error>) -> Void
    ) {
        Task { [weak self] in
            guard let self = self else { return }
            let result = await self.coordinator.requestTrashOriginals(jobId: jobId)
            self.deliverToMain { completion(.success(result)) }
        }
    }

    func probeGalleryUris(
        uris: [String],
        completion: @escaping (Result<[GalleryUriProbe], Error>) -> Void
    ) {
        Task { [weak self] in
            guard let self = self else { return }
            let probes = self.coordinator.probeGalleryUris(uris: uris)
            self.deliverToMain { completion(.success(probes)) }
        }
    }

    func requestTrashUris(
        jobId: String,
        originalUris: [String],
        completion: @escaping (Result<TrashOriginalsResult, Error>) -> Void
    ) {
        Task { [weak self] in
            guard let self = self else { return }
            let result = await self.coordinator.requestTrashUris(jobId: jobId, originalUris: originalUris)
            self.deliverToMain { completion(.success(result)) }
        }
    }

    func listSafetyNetHistory(
        limit: Int64,
        completion: @escaping (Result<[SafetyNetRecord], Error>) -> Void
    ) {
        Task { [weak self] in
            guard let self = self else { return }
            do {
                let history = try self.coordinator.listSafetyNetHistory(limit: Int(limit))
                self.deliverToMain { completion(.success(history)) }
            } catch {
                self.deliverToMain { completion(.failure(error)) }
            }
        }
    }

    func listSafetyNetMappings(
        jobId: String,
        completion: @escaping (Result<[SafetyNetItemMapping], Error>) -> Void
    ) {
        Task { [weak self] in
            guard let self = self else { return }
            do {
                let mappings = try self.coordinator.listSafetyNetMappings(jobId: jobId)
                self.deliverToMain { completion(.success(mappings)) }
            } catch {
                self.deliverToMain { completion(.failure(error)) }
            }
        }
    }

    func configureOvernightShrink(
        config: OvernightScheduleConfig,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        Task { [weak self] in
            guard let self = self else { return }
            do {
                try self.overnightTaskManager.configureOvernightShrink(config)
                self.deliverToMain { completion(.success(())) }
            } catch {
                self.deliverToMain { completion(.failure(error)) }
            }
        }
    }

    func getOvernightConfig(
        completion: @escaping (Result<OvernightScheduleConfig, Error>) -> Void
    ) {
        Task { [weak self] in
            guard let self = self else { return }
            do {
                let config = try self.overnightTaskManager.getOvernightConfig()
                self.deliverToMain { completion(.success(config)) }
            } catch {
                self.deliverToMain { completion(.failure(error)) }
            }
        }
    }

    func cancelOvernightShrink(
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        Task { [weak self] in
            guard let self = self else { return }
            do {
                try self.overnightTaskManager.cancelOvernightShrink()
                self.deliverToMain { completion(.success(())) }
            } catch {
                self.deliverToMain { completion(.failure(error)) }
            }
        }
    }

    func startBedsideMode(
        jobId: String,
        completion: @escaping (Result<BedsideModeStatus, Error>) -> Void
    ) {
        deliverToMain { [weak self] in
            guard let self = self else { return }
            let status = self.bedsideController.start(jobId: jobId)
            if status.isActive {
                try? self.coordinator.resumeJob(jobId: jobId)
            }
            completion(.success(status))
        }
    }

    func stopBedsideMode(
        reason: String,
        completion: @escaping (Result<BedsideModeStatus, Error>) -> Void
    ) {
        deliverToMain { [weak self] in
            guard let self = self else { return }
            let status = self.bedsideController.stop(
                reason: reason.isEmpty ? "Stopped by user." : reason,
                pauseActiveJob: false
            )
            completion(.success(status))
        }
    }

    func getBedsideModeStatus(
        completion: @escaping (Result<BedsideModeStatus, Error>) -> Void
    ) {
        deliverToMain { [weak self] in
            guard let self = self else { return }
            completion(.success(self.bedsideController.currentStatus()))
        }
    }

    // MARK: - Helpers

    private func isBridgeDisposed() -> Bool {
        stateLock.lock()
        let value = isDisposed
        stateLock.unlock()
        return value
    }

    private func deliverToMain(_ block: @escaping () -> Void) {
        if dispatchToMain {
            if Thread.isMainThread {
                block()
            } else {
                DispatchQueue.main.async(execute: block)
            }
        } else {
            block()
        }
    }
}
