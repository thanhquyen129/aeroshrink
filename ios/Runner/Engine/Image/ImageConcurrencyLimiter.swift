import Foundation

enum ImageConcurrencyError: Error {
    case thermalThrottled(String)
    case cancelled
}

/// Dynamic actor-based concurrency gate for iOS image compression.
/// Delegates queue/continuation synchronization to a lock-protected state box so
/// `withCheckedThrowingContinuation` + `withTaskCancellationHandler` compile cleanly
/// under both Swift 5.9 (Xcode 15) and Swift 6 without `DispatchSemaphore.wait()`.
actor ImageConcurrencyLimiter {
    static let maxImageConcurrency = 3

    private final class WaiterState: @unchecked Sendable {
        struct Entry {
            let id: UUID
            let continuation: CheckedContinuation<Void, Error>
        }

        private let lock = NSLock()
        private var activeCount: Int = 0
        private var waiters: [Entry] = []
        private var cancelledWaiterIds: Set<UUID> = []

        func tryAcquireImmediate(limit: Int) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if limit > 0 && activeCount < limit && waiters.isEmpty {
                activeCount += 1
                return true
            }
            return false
        }

        func enqueueOrClaim(
            id: UUID,
            continuation: CheckedContinuation<Void, Error>,
            limitProvider: () -> Int,
            isCancelled: () -> Bool
        ) {
            lock.lock()
            if cancelledWaiterIds.remove(id) != nil || isCancelled() || Task.isCancelled {
                lock.unlock()
                continuation.resume(throwing: ImageConcurrencyError.cancelled)
                return
            }
            let limit = limitProvider()
            if limit <= 0 {
                lock.unlock()
                continuation.resume(
                    throwing: ImageConcurrencyError.thermalThrottled("Device entered thermal throttling.")
                )
                return
            }
            if activeCount < limit && waiters.isEmpty {
                activeCount += 1
                lock.unlock()
                continuation.resume(returning: ())
                return
            }
            waiters.append(Entry(id: id, continuation: continuation))
            lock.unlock()
        }

        func cancelWaiter(id: UUID) {
            lock.lock()
            if let idx = waiters.firstIndex(where: { $0.id == id }) {
                let entry = waiters.remove(at: idx)
                lock.unlock()
                entry.continuation.resume(throwing: ImageConcurrencyError.cancelled)
                return
            }
            cancelledWaiterIds.insert(id)
            lock.unlock()
        }

        func releaseAndCollectReady(limit: Int) -> (toResume: [CheckedContinuation<Void, Error>], toThrottle: [CheckedContinuation<Void, Error>]) {
            lock.lock()
            activeCount = max(0, activeCount - 1)
            let result = collectDispatchLocked(limit: limit)
            lock.unlock()
            return result
        }

        func collectDispatch(limit: Int) -> (toResume: [CheckedContinuation<Void, Error>], toThrottle: [CheckedContinuation<Void, Error>]) {
            lock.lock()
            let result = collectDispatchLocked(limit: limit)
            lock.unlock()
            return result
        }

        private func collectDispatchLocked(limit: Int) -> (toResume: [CheckedContinuation<Void, Error>], toThrottle: [CheckedContinuation<Void, Error>]) {
            if limit <= 0 {
                let throttled = waiters.map(\.continuation)
                waiters.removeAll()
                return ([], throttled)
            }
            var ready: [CheckedContinuation<Void, Error>] = []
            while activeCount < limit && !waiters.isEmpty {
                let entry = waiters.removeFirst()
                activeCount += 1
                ready.append(entry.continuation)
            }
            return (ready, [])
        }
    }

    private let thermalLevelProvider: @Sendable () -> EngineDeviceThermalLevel
    private let maxNominalPermits: Int
    private let state = WaiterState()

    init(
        thermalLevelProvider: @escaping @Sendable () -> EngineDeviceThermalLevel,
        maxNominalPermits: Int = ImageConcurrencyLimiter.defaultNominalConcurrency()
    ) {
        self.thermalLevelProvider = thermalLevelProvider
        self.maxNominalPermits = max(1, min(ImageConcurrencyLimiter.maxImageConcurrency, maxNominalPermits))
    }

    static func defaultNominalConcurrency(
        processorCount: Int = ProcessInfo.processInfo.processorCount
    ) -> Int {
        return min(maxImageConcurrency, max(1, processorCount / 2))
    }

    func currentMaxPermits() -> Int {
        return effectiveLimit()
    }

    func withPermit<T>(
        isCancelled: @Sendable () -> Bool = { false },
        operation: @Sendable () async throws -> T
    ) async throws -> T {
        try await acquire(isCancelled: isCancelled)
        defer { release() }
        return try await operation()
    }

    func acquire(isCancelled: @Sendable () -> Bool = { false }) async throws {
        if isCancelled() || Task.isCancelled {
            throw ImageConcurrencyError.cancelled
        }

        let limit = effectiveLimit()
        if limit <= 0 {
            throw ImageConcurrencyError.thermalThrottled("Device thermal state is too high for image processing.")
        }

        if state.tryAcquireImmediate(limit: limit) {
            return
        }

        let waiterId = UUID()
        let waiterState = state
        let thermalProvider = thermalLevelProvider
        let maxNominal = maxNominalPermits

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                waiterState.enqueueOrClaim(
                    id: waiterId,
                    continuation: continuation,
                    limitProvider: {
                        Self.limit(for: thermalProvider(), maxNominal: maxNominal)
                    },
                    isCancelled: isCancelled
                )
            }
        } onCancel: {
            waiterState.cancelWaiter(id: waiterId)
        }

        if isCancelled() || Task.isCancelled {
            release()
            throw ImageConcurrencyError.cancelled
        }
        if effectiveLimit() <= 0 {
            release()
            throw ImageConcurrencyError.thermalThrottled("Device entered thermal throttling while task was queued.")
        }
    }

    func release() {
        let dispatched = state.releaseAndCollectReady(limit: effectiveLimit())
        resumeContinuations(dispatched)
    }

    func refreshThermalPolicy() {
        let dispatched = state.collectDispatch(limit: effectiveLimit())
        resumeContinuations(dispatched)
    }

    private func resumeContinuations(
        _ dispatched: (toResume: [CheckedContinuation<Void, Error>], toThrottle: [CheckedContinuation<Void, Error>])
    ) {
        for continuation in dispatched.toResume {
            continuation.resume(returning: ())
        }
        for continuation in dispatched.toThrottle {
            continuation.resume(
                throwing: ImageConcurrencyError.thermalThrottled("Device entered thermal throttling while queued.")
            )
        }
    }

    private func effectiveLimit() -> Int {
        return Self.limit(for: thermalLevelProvider(), maxNominal: maxNominalPermits)
    }

    private static func limit(for level: EngineDeviceThermalLevel, maxNominal: Int) -> Int {
        switch level {
        case .nominal:
            return maxNominal
        case .fair:
            return 1
        case .serious, .critical:
            return 0
        }
    }
}
