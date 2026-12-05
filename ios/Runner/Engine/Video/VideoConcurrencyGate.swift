import Foundation

enum VideoGateAcquisitionResult: Equatable {
    case acquired
    case busy(activeTaskId: String)
    case thermalThrottled(EngineDeviceThermalLevel)
}

/// Thread-safe non-blocking concurrency gate enforcing `maxConcurrentVideos = 1`
/// and thermal safety gating (`ThermalMonitor` `.serious` / `.critical`).
final class VideoConcurrencyGate: @unchecked Sendable {
    static let maxConcurrentVideos = 1

    private let lock = NSLock()
    private let thermalLevelProvider: () -> EngineDeviceThermalLevel
    private var activeTaskId: String?

    init(thermalLevelProvider: @escaping () -> EngineDeviceThermalLevel) {
        self.thermalLevelProvider = thermalLevelProvider
    }

    convenience init(thermalMonitor: ThermalMonitor) {
        self.init(thermalLevelProvider: { thermalMonitor.currentThermalLevel() })
    }

    /// Non-blocking atomic lock acquisition.
    /// Returns `false` immediately (`< 1 ms`) if another video task already holds the hardware encoder.
    func tryAcquire(taskId: String) -> Bool {
        let trimmed = taskId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return false
        }
        lock.lock()
        defer { lock.unlock() }
        guard activeTaskId == nil else {
            return false
        }
        activeTaskId = trimmed
        return true
    }

    /// Atomically acquires the gate and verifies thermal safety.
    /// If the device is in `.serious` or `.critical` thermal state, immediately releases the gate.
    func acquireCheckingThermal(taskId: String) -> VideoGateAcquisitionResult {
        let trimmed = taskId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .busy(activeTaskId: "")
        }
        lock.lock()
        if let existing = activeTaskId {
            lock.unlock()
            return .busy(activeTaskId: existing)
        }
        activeTaskId = trimmed
        lock.unlock()

        let thermalLevel = thermalLevelProvider()
        if thermalLevel == .serious || thermalLevel == .critical {
            release(taskId: trimmed)
            return .thermalThrottled(thermalLevel)
        }
        return .acquired
    }

    /// Releases the hardware video slot if currently held by `taskId`. Safe to invoke repeatedly in `defer`.
    func release(taskId: String) {
        let trimmed = taskId.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.lock()
        if activeTaskId == trimmed {
            activeTaskId = nil
        }
        lock.unlock()
    }

    /// Force-clears any active video reservation when tearing down the bridge.
    func reset() {
        lock.lock()
        activeTaskId = nil
        lock.unlock()
    }

    var currentActiveTaskId: String? {
        lock.lock()
        defer { lock.unlock() }
        return activeTaskId
    }

    func currentThermalLevel() -> EngineDeviceThermalLevel {
        return thermalLevelProvider()
    }

    func isThermallyThrottled() -> Bool {
        let level = thermalLevelProvider()
        return level == .serious || level == .critical
    }
}
