import Foundation

/// Process-scoped dependency container holding the single shared instances of AeroShrink's
/// hardware media compression engines, concurrency gates, persistent SQLite queue,
/// PhotoKit gallery committer, and overnight background task manager.
///
/// Ensures single-file calls (`MediaEngineBridge`) and background/batch execution
/// (`BatchQueueBridge` / `OvernightBackgroundTaskManager`) strictly share the exact same
/// `VideoConcurrencyGate`, `ImageConcurrencyLimiter`, `StorageGuard`, and `ThermalMonitor`.
final class AeroShrinkEngineContainer: @unchecked Sendable {
    static let shared = AeroShrinkEngineContainer()

    let storageGuard: StorageGuard
    let thermalMonitor: ThermalMonitor
    let imageCompressor: PerceptualImageCompressor
    let imageConcurrencyLimiter: ImageConcurrencyLimiter
    let videoCompressor: HardwareVideoCompressor
    let videoConcurrencyGate: VideoConcurrencyGate
    let batchDatabase: BatchQueueDatabase
    let galleryCommitter: IOSGalleryCommitter
    let thermalController: BatchThermalController
    let slotController: BatchSlotController
    let batchCoordinator: BatchQueueCoordinator
    let overnightTaskManager: OvernightBackgroundTaskManager
    let lifetimeUnlock: LifetimeUnlockGate

    init(
        storageGuard: StorageGuard = StorageGuard(),
        thermalMonitor: ThermalMonitor = ThermalMonitor(),
        databaseURL: URL = BatchQueueDatabase.defaultDatabaseURL()
    ) {
        self.storageGuard = storageGuard
        self.thermalMonitor = thermalMonitor

        let imageCompressor = PerceptualImageCompressor(storageGuard: storageGuard)
        self.imageCompressor = imageCompressor

        let imageLimiter = ImageConcurrencyLimiter(
            thermalLevelProvider: { thermalMonitor.currentThermalLevel() }
        )
        self.imageConcurrencyLimiter = imageLimiter

        let videoGate = VideoConcurrencyGate(
            thermalLevelProvider: { thermalMonitor.currentThermalLevel() }
        )
        self.videoConcurrencyGate = videoGate

        let videoCompressor = HardwareVideoCompressor(
            storageGuard: storageGuard,
            thermalLevelProvider: { thermalMonitor.currentThermalLevel() }
        )
        self.videoCompressor = videoCompressor

        let resolvedDatabase: BatchQueueDatabase
        if let primaryDb = try? BatchQueueDatabase(databaseURL: databaseURL) {
            resolvedDatabase = primaryDb
        } else {
            let fallbackURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("AeroShrinkFallback", isDirectory: true)
                .appendingPathComponent(BatchQueueDatabase.databaseFileName, isDirectory: false)
            // Fallback path inside temporaryDirectory is always writable inside the iOS app sandbox.
            resolvedDatabase = try! BatchQueueDatabase(databaseURL: fallbackURL)
        }
        self.batchDatabase = resolvedDatabase

        let committer = IOSGalleryCommitter(storageGuard: storageGuard)
        self.galleryCommitter = committer

        let thermalCtrl = BatchThermalController(
            thermalProvider: { thermalMonitor.currentThermalLevel() }
        )
        self.thermalController = thermalCtrl

        let slotCtrl = BatchSlotController(
            imageConcurrencyLimiter: imageLimiter,
            videoConcurrencyGate: videoGate
        )
        self.slotController = slotCtrl

        let mediaAdapter = NativeBatchMediaCompressor(
            imageCompressor: imageCompressor,
            videoCompressor: videoCompressor
        )

        let coordinator = BatchQueueCoordinator(
            database: resolvedDatabase,
            storageGuard: storageGuard,
            thermalController: thermalCtrl,
            slotController: slotCtrl,
            galleryCommitter: committer,
            mediaCompressor: mediaAdapter
        )
        self.batchCoordinator = coordinator

        let unlockGate = LifetimeUnlockGate()
        self.lifetimeUnlock = unlockGate
        self.overnightTaskManager = OvernightBackgroundTaskManager(
            database: resolvedDatabase,
            coordinator: coordinator,
            storageGuard: storageGuard,
            lifetimeUnlock: unlockGate
        )
    }
}
