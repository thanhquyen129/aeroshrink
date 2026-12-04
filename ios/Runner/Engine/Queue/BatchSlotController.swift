import Foundation

enum BatchSlotError: Error, Equatable {
    case cancelled
    case thermalThrottled(String)
}

struct BatchSlotSnapshot: Equatable, Sendable {
    let activeVideos: Int
    let activeImages: Int
}

/// Mutual-exclusion concurrency controller enforcing the hard RAM invariant:
/// `(activeVideos == 1 && activeImages == 0) || (activeVideos == 0 && activeImages <= effectiveImageLimit)`.
///
/// Coordinates directly with the process-shared `VideoConcurrencyGate` and `ImageConcurrencyLimiter`
/// from `AeroShrinkEngineContainer` so single-file calls (`MediaEngineBridge`) and background batch
/// jobs never contend on hardware codecs concurrently.
final class BatchSlotController: @unchecked Sendable {
    private enum WaiterKind {
        case image(limit: Int)
        case video
    }

    private struct WaiterEntry {
        let id: UUID
        let kind: WaiterKind
        let continuation: CheckedContinuation<Void, Error>
    }

    private let imageConcurrencyLimiter: ImageConcurrencyLimiter
    private let videoConcurrencyGate: VideoConcurrencyGate
    private let sleepProvider: SleepProviding

    private let lock = NSLock()
    private var activeVideos: Int = 0
    private var activeImages: Int = 0
    private var maxObservedVideos: Int = 0
    private var maxObservedImages: Int = 0
    private var observedVideoImageOverlap: Bool = false
    private var waiters: [WaiterEntry] = []
    private var cancelledWaiterIds: Set<UUID> = []

    init(
        imageConcurrencyLimiter: ImageConcurrencyLimiter,
        videoConcurrencyGate: VideoConcurrencyGate,
        sleepProvider: SleepProviding = TaskSleepProvider()
    ) {
        self.imageConcurrencyLimiter = imageConcurrencyLimiter
        self.videoConcurrencyGate = videoConcurrencyGate
        self.sleepProvider = sleepProvider
    }

    func snapshotCounts() -> BatchSlotSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return BatchSlotSnapshot(activeVideos: activeVideos, activeImages: activeImages)
    }

    func invariantMetrics() -> (maxVideos: Int, maxImages: Int, hadOverlap: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (maxObservedVideos, maxObservedImages, observedVideoImageOverlap)
    }

    func withImageSlot<T>(
        effectiveLimit: Int,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        operation: @Sendable () async throws -> T
    ) async throws -> T {
        let clampedLimit = max(1, min(BatchThermalController.maxImageConcurrency, effectiveLimit))
        try await acquireLocalImageSlot(limit: clampedLimit, isCancelled: isCancelled)
        var acquiredLimiter = false
        defer {
            if acquiredLimiter {
                let limiter = imageConcurrencyLimiter
                Task {
                    await limiter.release()
                }
            }
            releaseLocalImageSlot()
        }

        do {
            try await imageConcurrencyLimiter.acquire(isCancelled: isCancelled)
            acquiredLimiter = true
        } catch ImageConcurrencyError.cancelled {
            throw BatchSlotError.cancelled
        } catch ImageConcurrencyError.thermalThrottled(let msg) {
            throw BatchSlotError.thermalThrottled(msg)
        }

        if isCancelled() || Task.isCancelled {
            throw BatchSlotError.cancelled
        }

        let result = try await operation()
        await imageConcurrencyLimiter.release()
        acquiredLimiter = false
        return result
    }

    func withVideoSlot<T>(
        taskId: String,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        operation: @Sendable () async throws -> T
    ) async throws -> T {
        try await acquireLocalVideoSlot(isCancelled: isCancelled)
        var acquiredGate = false
        defer {
            if acquiredGate {
                videoConcurrencyGate.release(taskId: taskId)
            }
            releaseLocalVideoSlot()
        }

        // Wait politely if a single-file MediaEngineBridge call currently holds VideoConcurrencyGate
        while !videoConcurrencyGate.tryAcquire(taskId: taskId) {
            if isCancelled() || Task.isCancelled {
                throw BatchSlotError.cancelled
            }
            do {
                try await sleepProvider.sleep(nanoseconds: 50_000_000) // 50 ms
            } catch {
                throw BatchSlotError.cancelled
            }
        }
        acquiredGate = true

        if isCancelled() || Task.isCancelled {
            throw BatchSlotError.cancelled
        }

        return try await operation()
    }

    // MARK: - Local Mutual-Exclusion Slot Queue

    private func acquireLocalImageSlot(
        limit: Int,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws {
        if isCancelled() || Task.isCancelled {
            throw BatchSlotError.cancelled
        }

        if tryAcquireImageImmediate(limit: limit) {
            return
        }

        let waiterId = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                enqueueOrClaim(
                    id: waiterId,
                    kind: .image(limit: limit),
                    continuation: continuation,
                    isCancelled: isCancelled
                )
            }
        } onCancel: { [weak self] in
            self?.cancelWaiter(id: waiterId)
        }

        if isCancelled() || Task.isCancelled {
            releaseLocalImageSlot()
            throw BatchSlotError.cancelled
        }
    }

    private func acquireLocalVideoSlot(
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws {
        if isCancelled() || Task.isCancelled {
            throw BatchSlotError.cancelled
        }

        if tryAcquireVideoImmediate() {
            return
        }

        let waiterId = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                enqueueOrClaim(
                    id: waiterId,
                    kind: .video,
                    continuation: continuation,
                    isCancelled: isCancelled
                )
            }
        } onCancel: { [weak self] in
            self?.cancelWaiter(id: waiterId)
        }

        if isCancelled() || Task.isCancelled {
            releaseLocalVideoSlot()
            throw BatchSlotError.cancelled
        }
    }

    private func tryAcquireImageImmediate(limit: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        // Anti-starvation: do not jump ahead of a waiting video
        let hasWaitingVideo = waiters.contains {
            if case .video = $0.kind { return true }
            return false
        }
        if activeVideos == 0 && activeImages < limit && !hasWaitingVideo {
            activeImages += 1
            recordInvariantLocked()
            return true
        }
        return false
    }

    private func tryAcquireVideoImmediate() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if activeVideos == 0 && activeImages == 0 && waiters.isEmpty {
            activeVideos = 1
            recordInvariantLocked()
            return true
        }
        return false
    }

    private func enqueueOrClaim(
        id: UUID,
        kind: WaiterKind,
        continuation: CheckedContinuation<Void, Error>,
        isCancelled: () -> Bool
    ) {
        lock.lock()
        if cancelledWaiterIds.remove(id) != nil || isCancelled() || Task.isCancelled {
            lock.unlock()
            continuation.resume(throwing: BatchSlotError.cancelled)
            return
        }

        switch kind {
        case .image(let limit):
            let hasWaitingVideo = waiters.contains {
                if case .video = $0.kind { return true }
                return false
            }
            if activeVideos == 0 && activeImages < limit && !hasWaitingVideo {
                activeImages += 1
                recordInvariantLocked()
                lock.unlock()
                continuation.resume(returning: ())
                return
            }
        case .video:
            if activeVideos == 0 && activeImages == 0 {
                activeVideos = 1
                recordInvariantLocked()
                lock.unlock()
                continuation.resume(returning: ())
                return
            }
        }

        waiters.append(WaiterEntry(id: id, kind: kind, continuation: continuation))
        lock.unlock()
    }

    private func cancelWaiter(id: UUID) {
        lock.lock()
        if let idx = waiters.firstIndex(where: { $0.id == id }) {
            let entry = waiters.remove(at: idx)
            let toWake = drainReadyWaitersLocked()
            lock.unlock()
            entry.continuation.resume(throwing: BatchSlotError.cancelled)
            for cont in toWake {
                cont.resume(returning: ())
            }
            return
        }
        cancelledWaiterIds.insert(id)
        lock.unlock()
    }

    private func releaseLocalImageSlot() {
        lock.lock()
        activeImages = max(0, activeImages - 1)
        let toWake = drainReadyWaitersLocked()
        lock.unlock()
        for cont in toWake {
            cont.resume(returning: ())
        }
    }

    private func releaseLocalVideoSlot() {
        lock.lock()
        activeVideos = max(0, activeVideos - 1)
        let toWake = drainReadyWaitersLocked()
        lock.unlock()
        for cont in toWake {
            cont.resume(returning: ())
        }
    }

    private func drainReadyWaitersLocked() -> [CheckedContinuation<Void, Error>] {
        var ready: [CheckedContinuation<Void, Error>] = []
        while let head = waiters.first {
            switch head.kind {
            case .video:
                if activeVideos == 0 && activeImages == 0 {
                    waiters.removeFirst()
                    activeVideos = 1
                    recordInvariantLocked()
                    ready.append(head.continuation)
                }
                // Video is exclusive; stop scanning waiters behind it.
                return ready
            case .image(let limit):
                if activeVideos == 0 && activeImages < limit {
                    waiters.removeFirst()
                    activeImages += 1
                    recordInvariantLocked()
                    ready.append(head.continuation)
                } else {
                    return ready
                }
            }
        }
        return ready
    }

    private func recordInvariantLocked() {
        if activeVideos > maxObservedVideos {
            maxObservedVideos = activeVideos
        }
        if activeImages > maxObservedImages {
            maxObservedImages = activeImages
        }
        if activeVideos > 0 && activeImages > 0 {
            observedVideoImageOverlap = true
        }
    }
}
