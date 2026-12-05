import BackgroundTasks
import Foundation
import Photos
import UserNotifications

/// Manages iOS `BGProcessingTask` registration, scheduling, opportunistic overnight execution,
/// expiration handling, PhotoKit exclusion scanning, and morning summary local notifications.
final class OvernightBackgroundTaskManager: @unchecked Sendable {
    static let taskIdentifier = "com.tbapp.aeroshrink.overnight"
    static let morningNotificationIdentifierPrefix = "com.tbapp.aeroshrink.overnight.summary."

    private let database: BatchQueueDatabase
    private let coordinator: BatchQueueCoordinator
    private let storageGuard: StorageGuard
    private let lifetimeUnlock: LifetimeUnlockGate
    private let clockProvider: @Sendable () -> Date
    private let calendarProvider: @Sendable () -> Calendar

    private let registrationLock = NSLock()
    private var isRegistered = false

    init(
        database: BatchQueueDatabase,
        coordinator: BatchQueueCoordinator,
        storageGuard: StorageGuard,
        lifetimeUnlock: LifetimeUnlockGate = LifetimeUnlockGate(),
        clockProvider: @escaping @Sendable () -> Date = { Date() },
        calendarProvider: @escaping @Sendable () -> Calendar = { .current }
    ) {
        self.database = database
        self.coordinator = coordinator
        self.storageGuard = storageGuard
        self.lifetimeUnlock = lifetimeUnlock
        self.clockProvider = clockProvider
        self.calendarProvider = calendarProvider
    }

    /// MUST be invoked during `AppDelegate.application(_:didFinishLaunchingWithOptions:)` BEFORE returning `true`.
    func registerBackgroundTask() {
        registrationLock.lock()
        if isRegistered {
            registrationLock.unlock()
            return
        }
        isRegistered = true
        registrationLock.unlock()

        _ = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: Self.taskIdentifier,
            using: nil
        ) { [weak self] task in
            guard let self = self, let processingTask = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            self.handleProcessingTask(processingTask)
        }
    }

    func configureOvernightShrink(_ config: OvernightScheduleConfig) throws {
        let nowMs = Int64((clockProvider().timeIntervalSince1970 * 1000.0).rounded())
        try database.saveOvernightConfig(config, nowMs: nowMs)

        if config.enabled {
            requestNotificationAuthorizationIfNeeded()
            scheduleProcessingTask(config: config, forceNextNight: false)
        } else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.taskIdentifier)
        }
    }

    func getOvernightConfig() throws -> OvernightScheduleConfig {
        return try database.loadOvernightConfig()
    }

    func cancelOvernightShrink() throws {
        var config = try database.loadOvernightConfig()
        config.enabled = false
        let nowMs = Int64((clockProvider().timeIntervalSince1970 * 1000.0).rounded())
        try database.saveOvernightConfig(config, nowMs: nowMs)
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.taskIdentifier)
    }

    @discardableResult
    func scheduleProcessingTask(config: OvernightScheduleConfig, forceNextNight: Bool) -> Bool {
        guard config.enabled, lifetimeUnlock.isUnlocked() else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.taskIdentifier)
            return false
        }

        let now = clockProvider()
        let calendar = calendarProvider()
        let beginDate: Date = forceNextNight
            ? OvernightWindowEvaluator.nextWindowStartDate(after: now, config: config, calendar: calendar)
            : OvernightWindowEvaluator.nextEarliestBeginDate(from: now, config: config, calendar: calendar)

        let request = BGProcessingTaskRequest(identifier: Self.taskIdentifier)
        request.requiresExternalPower = true
        request.requiresNetworkConnectivity = false
        request.earliestBeginDate = beginDate

        do {
            try BGTaskScheduler.shared.submit(request)
            return true
        } catch {
            // BGTaskScheduler.submit fails cleanly on iOS Simulator with .unavailable; do not crash.
            return false
        }
    }

    // MARK: - BGProcessingTask Execution

    private func handleProcessingTask(_ task: BGProcessingTask) {
        let completionGuard = BackgroundCompletionGuard(task: task)
        let expiredFlag = AtomicBoolBox()
        let activeJobIdBox = AtomicOptionalStringBox()

        let config: OvernightScheduleConfig
        do {
            config = try database.loadOvernightConfig()
        } catch {
            completionGuard.complete(success: false)
            return
        }

        guard config.enabled, lifetimeUnlock.isUnlocked() else {
            completionGuard.complete(success: true)
            return
        }

        // Reschedule cleanly for the next night right away or on exit
        task.expirationHandler = { [weak self] in
            expiredFlag.set(true)
            guard let self = self else {
                completionGuard.complete(success: true)
                return
            }
            Task {
                // Controlled stop: returns RUNNING -> QUEUED WITHOUT incrementing attempt_count
                // and cleans only the paused overnight job's scratch files cleanly.
                await self.coordinator.pauseForControlledStop(
                    jobId: activeJobIdBox.get(),
                    targetJobStatus: .queued,
                    reason: "iOS BGProcessingTask execution window expired."
                )
                self.scheduleProcessingTask(config: config, forceNextNight: true)
                completionGuard.complete(success: true)
            }
        }

        Task { [weak self] in
            guard let self = self else {
                completionGuard.complete(success: true)
                return
            }

            defer {
                if !expiredFlag.get() {
                    self.scheduleProcessingTask(config: config, forceNextNight: true)
                    completionGuard.complete(success: true)
                }
            }

            let now = self.clockProvider()
            let calendar = self.calendarProvider()
            guard OvernightWindowEvaluator.isWithinWindow(date: now, config: config, calendar: calendar) else {
                return
            }

            // Recover any previously interrupted overnight work cleanly first
            _ = try? self.coordinator.recoverOnStartup()

            let jobId: String
            if let existingOvernightJobId = self.findResumableOvernightJobId() {
                jobId = existingOvernightJobId
            } else {
                let candidateItems = self.scanEligibleOvernightAssets(config: config, isCancelled: { expiredFlag.get() })
                guard !candidateItems.isEmpty, !expiredFlag.get() else {
                    return
                }

                let newJobId = "overnight_\(Int64(now.timeIntervalSince1970))_\(UUID().uuidString.prefix(8))"
                let request = EnqueueBatchRequest(
                    jobId: newJobId,
                    trigger: .overnight,
                    preset: config.preset,
                    outputFormat: config.outputFormat,
                    stripPrivacyMetadata: false,
                    autoCommitToGallery: true,
                    items: candidateItems
                )
                do {
                    _ = try self.coordinator.enqueueBatch(request, startImmediately: false)
                    jobId = newJobId
                } catch {
                    return
                }
            }

            activeJobIdBox.set(jobId)

            let finalSnapshot = await self.coordinator.runJobToCompletionOrPause(
                jobId: jobId,
                shouldStop: { [weak self] in
                    if expiredFlag.get() { return true }
                    guard let self = self else { return true }
                    return !OvernightWindowEvaluator.isWithinWindow(
                        date: self.clockProvider(),
                        config: config,
                        calendar: self.calendarProvider()
                    )
                }
            )

            // Overnight MUST stop at AWAITING_TRASH (never auto-trash) and post morning summary notification
            if let snap = finalSnapshot, snap.committedCount > 0 {
                self.postMorningSummaryNotification(
                    jobId: snap.jobId,
                    bytesSaved: snap.totalBytesSaved,
                    filesCommitted: snap.committedCount
                )
            }
        }
    }

    // MARK: - PhotoKit Overnight Scanner (Strict Exclusion Lock)

    private func findResumableOvernightJobId() -> String? {
        guard let jobs = try? database.listActiveAndRecentJobs(limit: 20, thermalState: .nominal) else {
            return nil
        }
        return jobs.first(where: {
            $0.trigger == .overnight && ($0.status == .queued || $0.status == .paused || $0.status == .thermalPaused)
        })?.jobId
    }

    private func scanEligibleOvernightAssets(
        config: OvernightScheduleConfig,
        isCancelled: @escaping () -> Bool
    ) -> [BatchItemInput] {
        let authStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard authStatus == .authorized || authStatus == .limited else {
            return []
        }

        let excludedUris: Set<String>
        do {
            excludedUris = try database.loadExcludedOvernightUris()
        } catch {
            return []
        }

        let now = clockProvider()
        let calendar = calendarProvider()
        let ageMonths = Int(max(0, config.minMediaAgeMonths))
        let cutoffDate = calendar.date(byAdding: .month, value: -ageMonths, to: now) ?? now
        let maxFiles = Int(max(1, min(1000, config.maxFilesPerNight)))

        let fetchOptions = PHFetchOptions()
        fetchOptions.predicate = NSPredicate(
            format: "(mediaType == %d OR mediaType == %d) AND creationDate < %@",
            PHAssetMediaType.image.rawValue,
            PHAssetMediaType.video.rawValue,
            cutoffDate as NSDate
        )
        fetchOptions.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]

        let fetchResult = PHAsset.fetchAssets(with: fetchOptions)
        var candidates: [BatchItemInput] = []
        candidates.reserveCapacity(min(maxFiles, fetchResult.count))

        fetchResult.enumerateObjects { asset, _, stop in
            autoreleasepool {
                if isCancelled() || candidates.count >= maxFiles {
                    stop.pointee = true
                    return
                }
                let localId = asset.localIdentifier
                if excludedUris.contains(localId) {
                    return
                }

                let mediaType: BatchMediaType
                switch asset.mediaType {
                case .video:
                    mediaType = .video
                case .image:
                    mediaType = asset.mediaSubtypes.contains(.photoLive) ? .motionPhoto : .image
                default:
                    return
                }

                let resources = PHAssetResource.assetResources(for: asset)
                guard let preferred = IOSGalleryCommitter.selectPreferredResource(from: resources, mediaType: mediaType) else {
                    return
                }
                let fileSize = (preferred.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0
                guard fileSize > 0 else { return }

                let creationMs = asset.creationDate.map { Int64(($0.timeIntervalSince1970 * 1000.0).rounded()) }
                let itemId = "ov_\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16))"

                candidates.append(
                    BatchItemInput(
                        itemId: itemId,
                        sourceUri: localId,
                        displayName: preferred.originalFilename.isEmpty ? "Media_\(candidates.count + 1)" : preferred.originalFilename,
                        mediaType: mediaType,
                        originalSizeBytes: fileSize,
                        albumName: nil,
                        creationTimeEpochMs: creationMs,
                        targetSizeBytes: nil,
                        maxDimensionPx: nil,
                        muteAudio: false
                    )
                )
            }
        }

        return candidates
    }

    // MARK: - Morning Summary Notification

    static func formatMorningSummaryBody(bytesSaved: Int64, filesCommitted: Int64) -> String {
        let clampedBytes = max(0, bytesSaved)
        let gb = Double(clampedBytes) / 1_000_000_000.0
        let formattedGb = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), gb)
        let noun = filesCommitted == 1 ? "file" : "files"
        return "Overnight Shrink freed \(formattedGb) GB across \(filesCommitted) \(noun) — quality preserved."
    }

    private func requestNotificationAuthorizationIfNeeded() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    private func postMorningSummaryNotification(jobId: String, bytesSaved: Int64, filesCommitted: Int64) {
        let content = UNMutableNotificationContent()
        content.title = "AeroShrink Overnight Shrink"
        content.body = Self.formatMorningSummaryBody(bytesSaved: bytesSaved, filesCommitted: filesCommitted)
        content.sound = .default
        content.userInfo = ["jobId": jobId, "action": "awaiting_trash"]

        let request = UNNotificationRequest(
            identifier: "\(Self.morningNotificationIdentifierPrefix)\(jobId)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }
}

private final class BackgroundCompletionGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false
    private let task: BGProcessingTask

    init(task: BGProcessingTask) {
        self.task = task
    }

    func complete(success: Bool) {
        lock.lock()
        if completed {
            lock.unlock()
            return
        }
        completed = true
        lock.unlock()
        task.setTaskCompleted(success: success)
    }
}

private final class AtomicBoolBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func set(_ newValue: Bool) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func get() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private final class AtomicOptionalStringBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?

    func set(_ newValue: String?) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func get() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}
