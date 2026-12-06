import Foundation
import UIKit

protocol BatteryStateProviding: AnyObject {
    var isBatteryMonitoringEnabled: Bool { get set }
    var batteryState: UIDevice.BatteryState { get }
    var batteryLevel: Float { get }
}

protocol ScreenPowerDriver: AnyObject {
    var brightness: CGFloat { get set }
    var isIdleTimerDisabled: Bool { get set }
}

private func runOnMainActorSync<T>(_ operation: @MainActor () -> T) -> T {
    typealias YesActor = @MainActor () -> T
    typealias NoActor = () -> T
    return withoutActuallyEscaping(operation) { (_ fn: @escaping YesActor) -> T in
        let rawFn = unsafeBitCast(fn, to: NoActor.self)
        if Thread.isMainThread {
            return rawFn()
        }
        return DispatchQueue.main.sync {
            rawFn()
        }
    }
}

final class UIDeviceBatteryStateProvider: BatteryStateProviding {
    var isBatteryMonitoringEnabled: Bool {
        get {
            runOnMainActorSync { UIDevice.current.isBatteryMonitoringEnabled }
        }
        set {
            runOnMainActorSync { UIDevice.current.isBatteryMonitoringEnabled = newValue }
        }
    }

    var batteryState: UIDevice.BatteryState {
        runOnMainActorSync { UIDevice.current.batteryState }
    }

    var batteryLevel: Float {
        runOnMainActorSync { UIDevice.current.batteryLevel }
    }
}

final class UIKitScreenPowerDriver: ScreenPowerDriver {
    var brightness: CGFloat {
        get {
            runOnMainActorSync { UIScreen.main.brightness }
        }
        set {
            runOnMainActorSync { UIScreen.main.brightness = newValue }
        }
    }

    var isIdleTimerDisabled: Bool {
        get {
            runOnMainActorSync { UIApplication.shared.isIdleTimerDisabled }
        }
        set {
            runOnMainActorSync { UIApplication.shared.isIdleTimerDisabled = newValue }
        }
    }
}

/// Manages iOS Bedside Mode exclusively inside `ios/Runner/Bridge/` (never imported by `Engine/`).
///
/// Enforces commercial-grade OLED / battery / thermal safety:
/// - Refuses activation unless externally powered (`batteryState == .charging || .full`).
/// - Handles iOS Simulator `batteryLevel == -1.0` cleanly without false low-battery triggers.
/// - Saves original brightness, dims to `0.01`, and sets `isIdleTimerDisabled = true`.
/// - Immediately restores original brightness and `isIdleTimerDisabled = false` on:
///   unplug, low battery, thermal `.critical` / `thermalPaused`, `willResignActive`,
///   `didEnterBackground`, job completion, explicit stop, or `applicationWillTerminate` / `deinit`.
final class BedsideModeController: @unchecked Sendable {
    static let dimmedBrightness: CGFloat = 0.01
    static let defaultMinBatteryPercent: Int64 = 20

    private let batteryProvider: BatteryStateProviding
    private let screenDriver: ScreenPowerDriver
    private let thermalLevelProvider: () -> EngineDeviceThermalLevel
    private let minBatteryPercentProvider: () -> Int64
    private let notificationCenter: NotificationCenter
    private let onStatusChanged: (BedsideModeStatus) -> Void
    private let onControlledPauseRequested: (String, BatchJobStatus, String) -> Void
    private let lifetimeUnlockedProvider: () -> Bool

    private let lock = NSLock()
    private var isActive = false
    private var activeJobId: String?
    private var savedBrightness: CGFloat?
    private var lastStopReason: String?
    private var observerTokens: [NSObjectProtocol] = []

    init(
        batteryProvider: BatteryStateProviding = UIDeviceBatteryStateProvider(),
        screenDriver: ScreenPowerDriver = UIKitScreenPowerDriver(),
        thermalLevelProvider: @escaping () -> EngineDeviceThermalLevel = {
            ThermalMonitor.mapThermalState(ProcessInfo.processInfo.thermalState)
        },
        minBatteryPercentProvider: @escaping () -> Int64 = { BedsideModeController.defaultMinBatteryPercent },
        notificationCenter: NotificationCenter = .default,
        onStatusChanged: @escaping (BedsideModeStatus) -> Void = { _ in },
        onControlledPauseRequested: @escaping (String, BatchJobStatus, String) -> Void = { _, _, _ in },
        lifetimeUnlockedProvider: @escaping () -> Bool = { true }
    ) {
        self.batteryProvider = batteryProvider
        self.screenDriver = screenDriver
        self.thermalLevelProvider = thermalLevelProvider
        self.minBatteryPercentProvider = minBatteryPercentProvider
        self.notificationCenter = notificationCenter
        self.onStatusChanged = onStatusChanged
        self.onControlledPauseRequested = onControlledPauseRequested
        self.lifetimeUnlockedProvider = lifetimeUnlockedProvider
    }

    deinit {
        _ = stop(reason: "deinit", pauseActiveJob: false)
    }

    // MARK: - Public Controls

    @discardableResult
    func start(jobId: String) -> BedsideModeStatus {
        guard lifetimeUnlockedProvider() else {
            let status = makeStatusLockedOut(
                isActive: false,
                isCharging: isCurrentlyCharging(),
                batteryPercent: currentBatteryLevelPercent(),
                thermal: thermalLevelProvider(),
                screenDimmed: false,
                idleTimerDisabled: false,
                activeJobId: nil,
                stopReason: AeroShrinkL10n.string("ios.bedside.lifetime")
            )
            onStatusChanged(status)
            return status
        }
        batteryProvider.isBatteryMonitoringEnabled = true

        let charging = isCurrentlyCharging()
        let percent = currentBatteryLevelPercent()
        let thermal = thermalLevelProvider()
        let minPercent = max(5, min(95, minBatteryPercentProvider()))

        guard charging else {
            let status = makeStatusLockedOut(
                isActive: false,
                isCharging: false,
                batteryPercent: percent,
                thermal: thermal,
                screenDimmed: false,
                idleTimerDisabled: false,
                activeJobId: nil,
                stopReason: AeroShrinkL10n.string("ios.bedside.charger")
            )
            onStatusChanged(status)
            return status
        }

        if percent >= 0 && percent < minPercent {
            let status = makeStatusLockedOut(
                isActive: false,
                isCharging: charging,
                batteryPercent: percent,
                thermal: thermal,
                screenDimmed: false,
                idleTimerDisabled: false,
                activeJobId: nil,
                stopReason: AeroShrinkL10n.string("ios.bedside.batteryLow", percent, minPercent)
            )
            onStatusChanged(status)
            return status
        }

        if thermal == .critical {
            let status = makeStatusLockedOut(
                isActive: false,
                isCharging: charging,
                batteryPercent: percent,
                thermal: thermal,
                screenDimmed: false,
                idleTimerDisabled: false,
                activeJobId: nil,
                stopReason: AeroShrinkL10n.string("ios.bedside.thermal")
            )
            onStatusChanged(status)
            return status
        }

        // Read initial brightness BEFORE taking lock so background callers never invert
        // lock order against Main-thread lifecycle notifications (`willResignActive` / `stop`).
        let initialBrightness = screenDriver.brightness

        lock.lock()
        let alreadyActive = isActive
        if !alreadyActive {
            savedBrightness = initialBrightness
        }
        isActive = true
        activeJobId = jobId
        lastStopReason = nil
        installObserversLocked()
        lock.unlock()

        screenDriver.brightness = Self.dimmedBrightness
        screenDriver.isIdleTimerDisabled = true

        let status = currentStatus()
        onStatusChanged(status)
        return status
    }

    @discardableResult
    func stop(
        reason: String,
        pauseActiveJob: Bool = false,
        pauseStatus: BatchJobStatus = .paused
    ) -> BedsideModeStatus {
        var restoreBrightness: CGFloat?
        var jobToPause: String?
        var wasActive = false

        lock.lock()
        wasActive = isActive
        restoreBrightness = savedBrightness
        jobToPause = activeJobId
        isActive = false
        activeJobId = nil
        savedBrightness = nil
        lastStopReason = reason
        removeObserversLocked()
        lock.unlock()

        if wasActive {
            if let originalBrightness = restoreBrightness {
                screenDriver.brightness = originalBrightness
            }
            screenDriver.isIdleTimerDisabled = false
        } else {
            // Defensive guarantee: ensure idle timer is never left disabled
            if screenDriver.isIdleTimerDisabled {
                screenDriver.isIdleTimerDisabled = false
            }
        }

        if wasActive && pauseActiveJob, let jobId = jobToPause {
            let targetStatus: BatchJobStatus
            if pauseStatus == .thermalPaused || reason.lowercased().contains("thermal") {
                targetStatus = .thermalPaused
            } else {
                targetStatus = .paused
            }
            onControlledPauseRequested(jobId, targetStatus, reason)
        }

        let status = currentStatus()
        if wasActive {
            onStatusChanged(status)
        }
        return status
    }

    func currentStatus() -> BedsideModeStatus {
        batteryProvider.isBatteryMonitoringEnabled = true
        lock.lock()
        let active = isActive
        let jobId = activeJobId
        let reason = lastStopReason
        lock.unlock()

        let charging = isCurrentlyCharging()
        let percent = currentBatteryLevelPercent()
        let thermal = BatchContractMapper.toBatchThermalState(thermalLevelProvider())

        return BedsideModeStatus(
            isActive: active,
            isCharging: charging,
            batteryLevelPercent: percent,
            thermalState: thermal,
            screenDimmed: active,
            idleTimerDisabled: active && screenDriver.isIdleTimerDisabled,
            activeJobId: jobId,
            stopReason: reason
        )
    }

    // MARK: - Coordinator Event Hooks

    func handleThermalPaused(jobId: String, reason: String) {
        lock.lock()
        let shouldStop = isActive && (activeJobId == nil || activeJobId == jobId)
        lock.unlock()
        if shouldStop {
            _ = stop(reason: AeroShrinkL10n.string("ios.bedside.thermal"), pauseActiveJob: false)
        }
    }

    func handleJobSnapshotUpdated(_ snapshot: BatchJobSnapshot) {
        lock.lock()
        let matchesActive = isActive && activeJobId == snapshot.jobId
        lock.unlock()
        guard matchesActive else { return }

        switch snapshot.status {
        case .awaitingTrash, .completed:
            _ = stop(reason: "Batch completed.", pauseActiveJob: false)
        case .thermalPaused:
            _ = stop(reason: AeroShrinkL10n.string("ios.bedside.thermal"), pauseActiveJob: false)
        case .paused:
            _ = stop(reason: snapshot.lastErrorMessage ?? "Batch paused.", pauseActiveJob: false)
        case .cancelled:
            _ = stop(reason: "Batch cancelled.", pauseActiveJob: false)
        case .failed:
            _ = stop(reason: snapshot.lastErrorMessage ?? "Batch failed.", pauseActiveJob: false)
        case .queued, .running:
            break
        }
    }

    // MARK: - Notification Observers

    private func installObserversLocked() {
        removeObserversLocked()

        let batteryStateToken = notificationCenter.addObserver(
            forName: UIDevice.batteryStateDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.handleBatteryStateChanged()
        }

        let batteryLevelToken = notificationCenter.addObserver(
            forName: UIDevice.batteryLevelDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.handleBatteryLevelChanged()
        }

        let thermalToken = notificationCenter.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.handleThermalNotification()
        }

        let resignActiveToken = notificationCenter.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.handleAppWillResignActive()
        }

        let didEnterBackgroundToken = notificationCenter.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.handleAppDidEnterBackground()
        }

        observerTokens = [
            batteryStateToken,
            batteryLevelToken,
            thermalToken,
            resignActiveToken,
            didEnterBackgroundToken,
        ]
    }

    private func removeObserversLocked() {
        for token in observerTokens {
            notificationCenter.removeObserver(token)
        }
        observerTokens.removeAll()
    }

    private func handleBatteryStateChanged() {
        guard isModeActive() else { return }
        if !isCurrentlyCharging() {
            _ = stop(reason: AeroShrinkL10n.string("ios.bedside.unplugged"), pauseActiveJob: true)
        }
    }

    private func handleBatteryLevelChanged() {
        guard isModeActive() else { return }
        let percent = currentBatteryLevelPercent()
        // Explicitly handle iOS Simulator / unknown batteryLevel (< 0) without false stops
        guard percent >= 0 else { return }
        let minPercent = max(5, min(95, minBatteryPercentProvider()))
        if percent < minPercent {
            _ = stop(
                reason: AeroShrinkL10n.string("ios.bedside.batteryLow", percent, minPercent),
                pauseActiveJob: true
            )
        }
    }

    private func handleThermalNotification() {
        guard isModeActive() else { return }
        let level = thermalLevelProvider()
        if level == .critical {
            _ = stop(
                reason: AeroShrinkL10n.string("ios.bedside.thermal"),
                pauseActiveJob: true,
                pauseStatus: .thermalPaused
            )
        }
    }

    private func handleAppWillResignActive() {
        guard isModeActive() else { return }
        _ = stop(
            reason: "App resigned active — screen brightness and idle timer restored.",
            pauseActiveJob: false
        )
    }

    private func handleAppDidEnterBackground() {
        guard isModeActive() else { return }
        _ = stop(
            reason: "App entered background — screen brightness and idle timer restored.",
            pauseActiveJob: false
        )
    }

    // MARK: - Helpers

    private func isModeActive() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return isActive
    }

    private func isCurrentlyCharging() -> Bool {
        let state = batteryProvider.batteryState
        return state == .charging || state == .full
    }

    private func currentBatteryLevelPercent() -> Int64 {
        let raw = batteryProvider.batteryLevel
        // iOS Simulator & unknown states report -1.0
        if !raw.isFinite || raw < 0.0 {
            return -1
        }
        let clamped = min(1.0, max(0.0, raw))
        return Int64((clamped * 100.0).rounded())
    }

    private func makeStatusLockedOut(
        isActive: Bool,
        isCharging: Bool,
        batteryPercent: Int64,
        thermal: EngineDeviceThermalLevel,
        screenDimmed: Bool,
        idleTimerDisabled: Bool,
        activeJobId: String?,
        stopReason: String?
    ) -> BedsideModeStatus {
        return BedsideModeStatus(
            isActive: isActive,
            isCharging: isCharging,
            batteryLevelPercent: batteryPercent,
            thermalState: BatchContractMapper.toBatchThermalState(thermal),
            screenDimmed: screenDimmed,
            idleTimerDisabled: idleTimerDisabled,
            activeJobId: activeJobId,
            stopReason: stopReason
        )
    }
}
