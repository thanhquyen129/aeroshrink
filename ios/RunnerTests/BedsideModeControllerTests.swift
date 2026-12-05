import UIKit
import XCTest
@testable import Runner

private final class FakeBatteryProvider: BatteryStateProviding {
    var isBatteryMonitoringEnabled: Bool = false
    var batteryState: UIDevice.BatteryState = .unplugged
    var batteryLevel: Float = -1.0
}

private final class FakeScreenPowerDriver: ScreenPowerDriver {
    var brightness: CGFloat = 0.72
    var isIdleTimerDisabled: Bool = false
}

final class BedsideModeControllerTests: XCTestCase {
    func testRefusesStartWhenNotCharging() {
        let battery = FakeBatteryProvider()
        battery.batteryState = .unplugged
        battery.batteryLevel = 0.85

        let screen = FakeScreenPowerDriver()
        screen.brightness = 0.75

        let controller = BedsideModeController(
            batteryProvider: battery,
            screenDriver: screen,
            thermalLevelProvider: { .nominal },
            notificationCenter: NotificationCenter()
        )

        let status = controller.start(jobId: "job_1")
        XCTAssertFalse(status.isActive)
        XCTAssertFalse(status.isCharging)
        XCTAssertFalse(status.screenDimmed)
        XCTAssertFalse(status.idleTimerDisabled)
        XCTAssertEqual(screen.brightness, 0.75, accuracy: 0.0001)
        XCTAssertFalse(screen.isIdleTimerDisabled)
        XCTAssertTrue(battery.isBatteryMonitoringEnabled)
    }

    func testSimulatorNegativeOneBatteryLevelHandledCleanly() {
        let battery = FakeBatteryProvider()
        battery.batteryState = .charging
        battery.batteryLevel = -1.0 // Exact iOS Simulator value

        let screen = FakeScreenPowerDriver()
        screen.brightness = 0.68
        let center = NotificationCenter()

        let controller = BedsideModeController(
            batteryProvider: battery,
            screenDriver: screen,
            thermalLevelProvider: { .nominal },
            minBatteryPercentProvider: { 20 },
            notificationCenter: center
        )

        let started = controller.start(jobId: "job_sim")
        XCTAssertTrue(started.isActive)
        XCTAssertTrue(started.isCharging)
        XCTAssertEqual(started.batteryLevelPercent, -1)
        XCTAssertEqual(screen.brightness, 0.01, accuracy: 0.0001)
        XCTAssertTrue(screen.isIdleTimerDisabled)

        // Posting batteryLevelDidChange with -1.0 must NOT falsely trigger low-battery stop
        center.post(name: UIDevice.batteryLevelDidChangeNotification, object: nil)
        XCTAssertTrue(controller.currentStatus().isActive)
        XCTAssertEqual(screen.brightness, 0.01, accuracy: 0.0001)

        // Stopping restores original brightness and idle timer
        let stopped = controller.stop(reason: "Done")
        XCTAssertFalse(stopped.isActive)
        XCTAssertEqual(screen.brightness, 0.68, accuracy: 0.0001)
        XCTAssertFalse(screen.isIdleTimerDisabled)
    }

    func testAutoRestoresBrightnessAndIdleTimerOnUnplug() {
        let battery = FakeBatteryProvider()
        battery.batteryState = .charging
        battery.batteryLevel = 0.80

        let screen = FakeScreenPowerDriver()
        screen.brightness = 0.72
        let center = NotificationCenter()

        var pausedJobs: [(String, BatchJobStatus)] = []
        let controller = BedsideModeController(
            batteryProvider: battery,
            screenDriver: screen,
            thermalLevelProvider: { .nominal },
            notificationCenter: center,
            onControlledPauseRequested: { jobId, status, _ in
                pausedJobs.append((jobId, status))
            }
        )

        XCTAssertTrue(controller.start(jobId: "job_unplug").isActive)
        XCTAssertEqual(screen.brightness, 0.01, accuracy: 0.0001)
        XCTAssertTrue(screen.isIdleTimerDisabled)

        battery.batteryState = .unplugged
        center.post(name: UIDevice.batteryStateDidChangeNotification, object: nil)

        XCTAssertFalse(controller.currentStatus().isActive)
        XCTAssertEqual(screen.brightness, 0.72, accuracy: 0.0001)
        XCTAssertFalse(screen.isIdleTimerDisabled)
        XCTAssertEqual(pausedJobs.count, 1)
        XCTAssertEqual(pausedJobs[0].0, "job_unplug")
        XCTAssertEqual(pausedJobs[0].1, .paused)
    }

    func testAutoRestoresOnLowBattery() {
        let battery = FakeBatteryProvider()
        battery.batteryState = .charging
        battery.batteryLevel = 0.50

        let screen = FakeScreenPowerDriver()
        screen.brightness = 0.64
        let center = NotificationCenter()

        let controller = BedsideModeController(
            batteryProvider: battery,
            screenDriver: screen,
            thermalLevelProvider: { .nominal },
            minBatteryPercentProvider: { 20 },
            notificationCenter: center
        )

        XCTAssertTrue(controller.start(jobId: "job_low_bat").isActive)
        battery.batteryLevel = 0.15
        center.post(name: UIDevice.batteryLevelDidChangeNotification, object: nil)

        XCTAssertFalse(controller.currentStatus().isActive)
        XCTAssertEqual(screen.brightness, 0.64, accuracy: 0.0001)
        XCTAssertFalse(screen.isIdleTimerDisabled)
    }

    func testAutoRestoresImmediatelyOnWillResignActiveAndDidEnterBackground() {
        let battery = FakeBatteryProvider()
        battery.batteryState = .full
        battery.batteryLevel = 1.0

        let screen = FakeScreenPowerDriver()
        screen.brightness = 0.88
        let center = NotificationCenter()

        let controller = BedsideModeController(
            batteryProvider: battery,
            screenDriver: screen,
            thermalLevelProvider: { .nominal },
            notificationCenter: center
        )

        // Case 1: UIApplication.willResignActiveNotification
        XCTAssertTrue(controller.start(jobId: "job_resign").isActive)
        XCTAssertEqual(screen.brightness, 0.01, accuracy: 0.0001)
        XCTAssertTrue(screen.isIdleTimerDisabled)

        center.post(name: UIApplication.willResignActiveNotification, object: nil)
        XCTAssertFalse(controller.currentStatus().isActive)
        XCTAssertEqual(screen.brightness, 0.88, accuracy: 0.0001)
        XCTAssertFalse(screen.isIdleTimerDisabled)

        // Case 2: UIApplication.didEnterBackgroundNotification
        screen.brightness = 0.55
        XCTAssertTrue(controller.start(jobId: "job_bg").isActive)
        XCTAssertEqual(screen.brightness, 0.01, accuracy: 0.0001)
        XCTAssertTrue(screen.isIdleTimerDisabled)

        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        XCTAssertFalse(controller.currentStatus().isActive)
        XCTAssertEqual(screen.brightness, 0.55, accuracy: 0.0001)
        XCTAssertFalse(screen.isIdleTimerDisabled)
    }

    func testAutoRestoresOnThermalCriticalAndJobCompletion() {
        let battery = FakeBatteryProvider()
        battery.batteryState = .charging
        battery.batteryLevel = 0.90

        let screen = FakeScreenPowerDriver()
        screen.brightness = 0.60
        let center = NotificationCenter()

        var currentThermal: EngineDeviceThermalLevel = .nominal
        var pausedReasons: [BatchJobStatus] = []

        let controller = BedsideModeController(
            batteryProvider: battery,
            screenDriver: screen,
            thermalLevelProvider: { currentThermal },
            notificationCenter: center,
            onControlledPauseRequested: { _, status, _ in
                pausedReasons.append(status)
            }
        )

        // Thermal critical triggers immediate stop + thermalPaused callback
        XCTAssertTrue(controller.start(jobId: "job_heat").isActive)
        currentThermal = .critical
        center.post(name: ProcessInfo.thermalStateDidChangeNotification, object: nil)
        XCTAssertFalse(controller.currentStatus().isActive)
        XCTAssertEqual(screen.brightness, 0.60, accuracy: 0.0001)
        XCTAssertFalse(screen.isIdleTimerDisabled)
        XCTAssertEqual(pausedReasons, [.thermalPaused])

        // Job completion triggers restore
        currentThermal = .nominal
        screen.brightness = 0.45
        XCTAssertTrue(controller.start(jobId: "job_done").isActive)
        let doneSnapshot = BatchJobSnapshot(
            jobId: "job_done",
            trigger: .bedside,
            status: .awaitingTrash,
            createdAtEpochMs: 1,
            updatedAtEpochMs: 2,
            totalCount: 5,
            queuedCount: 0,
            runningCount: 0,
            committedCount: 5,
            skippedNoGainCount: 0,
            failedCount: 0,
            cancelledCount: 0,
            totalOriginalBytes: 1000,
            totalCompressedBytes: 400,
            totalBytesSaved: 600,
            overallProgress: 1.0,
            currentThermalState: .nominal,
            thermalCooldownSecondsRemaining: 0,
            pendingTrashCount: 5,
            trashCompleted: false,
            lastErrorMessage: nil
        )
        controller.handleJobSnapshotUpdated(doneSnapshot)
        XCTAssertFalse(controller.currentStatus().isActive)
        XCTAssertEqual(screen.brightness, 0.45, accuracy: 0.0001)
        XCTAssertFalse(screen.isIdleTimerDisabled)
    }

    func testStartRefusesWhenLifetimeLocked() {
        let battery = FakeBatteryProvider()
        battery.batteryState = .charging
        battery.batteryLevel = 0.8
        let controller = BedsideModeController(
            batteryProvider: battery,
            screenDriver: FakeScreenPowerDriver(),
            lifetimeUnlockedProvider: { false }
        )
        let status = controller.start(jobId: "locked")
        XCTAssertFalse(status.isActive)
        XCTAssertEqual(status.stopReason, "Lifetime unlock required for Bedside Mode.")
        XCTAssertFalse(battery.isBatteryMonitoringEnabled)
    }
}
