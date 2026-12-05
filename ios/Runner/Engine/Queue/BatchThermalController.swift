import Foundation

protocol SleepProviding: Sendable {
    func sleep(nanoseconds: UInt64) async throws
}

struct TaskSleepProvider: SleepProviding {
    func sleep(nanoseconds: UInt64) async throws {
        try await Task.sleep(nanoseconds: nanoseconds)
    }
}

enum BatchThermalDecision: Equatable, Sendable {
    case proceed(effectiveImageLimit: Int, thermalState: BatchThermalState)
    case pauseThermal(thermalState: BatchThermalState, reason: String)
    case cancelled
}

/// Progressive thermal throttling state machine for batch compression:
/// - `.nominal`  -> image limit `min(3, max(1, cores / 2))`, resets cooldown stage
/// - `.fair`     -> image limit `1`, resets cooldown stage
/// - `.serious`  -> cancellable 5s cooldown -> 15s cooldown -> `.pauseThermal`
/// - `.critical` -> immediate `.pauseThermal` (zero sleep)
///
/// Uses cancellable async `SleepProviding` (`Task.sleep`), NEVER `Thread.sleep`.
final class BatchThermalController: @unchecked Sendable {
    static let maxImageConcurrency = 3
    static let firstCooldownSeconds: Int64 = 5
    static let secondCooldownSeconds: Int64 = 15
    private static let nanosecondsPerSecond: UInt64 = 1_000_000_000

    private let thermalProvider: @Sendable () -> EngineDeviceThermalLevel
    private let sleepProvider: SleepProviding
    private let processorCount: Int
    private let lock = NSLock()
    private var cooldownSecondsRemaining: Int64 = 0

    init(
        thermalProvider: @escaping @Sendable () -> EngineDeviceThermalLevel,
        sleepProvider: SleepProviding = TaskSleepProvider(),
        processorCount: Int = ProcessInfo.processInfo.processorCount
    ) {
        self.thermalProvider = thermalProvider
        self.sleepProvider = sleepProvider
        self.processorCount = max(1, processorCount)
    }

    var nominalImageLimit: Int {
        return min(Self.maxImageConcurrency, max(1, processorCount / 2))
    }

    func currentThermalState() -> BatchThermalState {
        return BatchContractMapper.toBatchThermalState(thermalProvider())
    }

    func currentEffectiveImageLimit() -> Int {
        switch thermalProvider() {
        case .nominal:
            return nominalImageLimit
        case .fair:
            return 1
        case .serious, .critical:
            return 0
        }
    }

    func currentCooldownSecondsRemaining() -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return cooldownSecondsRemaining
    }

    func reset() {
        setCooldownRemaining(0)
    }

    /// Evaluates current thermal state and executes cancellable progressive cooldowns (`5s -> 15s -> thermalPaused`)
    /// when `.serious` is detected. Returns immediately on `.nominal`, `.fair`, `.critical`, or cancellation.
    func evaluateAndCooldownIfNeeded(
        isCancelled: @Sendable () -> Bool = { false },
        onCooldownStateChanged: (@Sendable (BatchThermalState, Int64) -> Void)? = nil
    ) async -> BatchThermalDecision {
        if isCancelled() || Task.isCancelled {
            setCooldownRemaining(0)
            return .cancelled
        }

        let initial = thermalProvider()
        switch initial {
        case .nominal:
            setCooldownRemaining(0)
            return .proceed(effectiveImageLimit: nominalImageLimit, thermalState: .nominal)

        case .fair:
            setCooldownRemaining(0)
            return .proceed(effectiveImageLimit: 1, thermalState: .fair)

        case .critical:
            setCooldownRemaining(0)
            return .pauseThermal(
                thermalState: .critical,
                reason: "Device reached critical thermal state; batch paused immediately."
            )

        case .serious:
            break
        }

        // Stage 1: 5-second cancellable cooldown
        let stage1Ok = await runCancellableCooldown(
            seconds: Self.firstCooldownSeconds,
            isCancelled: isCancelled,
            onCooldownStateChanged: onCooldownStateChanged
        )
        if !stage1Ok {
            setCooldownRemaining(0)
            return .cancelled
        }

        switch thermalProvider() {
        case .nominal:
            setCooldownRemaining(0)
            onCooldownStateChanged?(.nominal, 0)
            return .proceed(effectiveImageLimit: nominalImageLimit, thermalState: .nominal)
        case .fair:
            setCooldownRemaining(0)
            onCooldownStateChanged?(.fair, 0)
            return .proceed(effectiveImageLimit: 1, thermalState: .fair)
        case .critical:
            setCooldownRemaining(0)
            onCooldownStateChanged?(.critical, 0)
            return .pauseThermal(
                thermalState: .critical,
                reason: "Device escalated to critical thermal state during 5s cooldown."
            )
        case .serious:
            break
        }

        // Stage 2: 15-second cancellable cooldown
        let stage2Ok = await runCancellableCooldown(
            seconds: Self.secondCooldownSeconds,
            isCancelled: isCancelled,
            onCooldownStateChanged: onCooldownStateChanged
        )
        if !stage2Ok {
            setCooldownRemaining(0)
            return .cancelled
        }

        switch thermalProvider() {
        case .nominal:
            setCooldownRemaining(0)
            onCooldownStateChanged?(.nominal, 0)
            return .proceed(effectiveImageLimit: nominalImageLimit, thermalState: .nominal)
        case .fair:
            setCooldownRemaining(0)
            onCooldownStateChanged?(.fair, 0)
            return .proceed(effectiveImageLimit: 1, thermalState: .fair)
        case .serious:
            setCooldownRemaining(0)
            onCooldownStateChanged?(.serious, 0)
            return .pauseThermal(
                thermalState: .serious,
                reason: "Device remained at serious thermal state after 5s + 15s cooldowns."
            )
        case .critical:
            setCooldownRemaining(0)
            onCooldownStateChanged?(.critical, 0)
            return .pauseThermal(
                thermalState: .critical,
                reason: "Device escalated to critical thermal state during 15s cooldown."
            )
        }
    }

    private func runCancellableCooldown(
        seconds: Int64,
        isCancelled: @Sendable () -> Bool,
        onCooldownStateChanged: (@Sendable (BatchThermalState, Int64) -> Void)?
    ) async -> Bool {
        setCooldownRemaining(seconds)
        onCooldownStateChanged?(.serious, seconds)

        let totalNs = UInt64(max(0, seconds)) * Self.nanosecondsPerSecond
        do {
            try await sleepProvider.sleep(nanoseconds: totalNs)
        } catch {
            return false
        }

        if isCancelled() || Task.isCancelled {
            return false
        }
        return true
    }

    private func setCooldownRemaining(_ seconds: Int64) {
        lock.lock()
        cooldownSecondsRemaining = max(0, seconds)
        lock.unlock()
    }
}
