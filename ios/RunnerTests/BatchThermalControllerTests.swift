import XCTest
@testable import Runner

private final class RecordingSleepProvider: SleepProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var recordedDurationsNs: [UInt64] = []
    private let onSleep: ((UInt64, Int) throws -> Void)?

    init(onSleep: ((UInt64, Int) throws -> Void)? = nil) {
        self.onSleep = onSleep
    }

    var sleeps: [UInt64] {
        lock.lock()
        defer { lock.unlock() }
        return recordedDurationsNs
    }

    func sleep(nanoseconds: UInt64) async throws {
        lock.lock()
        recordedDurationsNs.append(nanoseconds)
        let callIndex = recordedDurationsNs.count
        lock.unlock()
        if let hook = onSleep {
            try hook(nanoseconds, callIndex)
        }
    }
}

private final class AtomicThermalBox: @unchecked Sendable {
    private let lock = NSLock()
    private var level: EngineDeviceThermalLevel

    init(_ initial: EngineDeviceThermalLevel) {
        self.level = initial
    }

    func get() -> EngineDeviceThermalLevel {
        lock.lock()
        defer { lock.unlock() }
        return level
    }

    func set(_ next: EngineDeviceThermalLevel) {
        lock.lock()
        level = next
        lock.unlock()
    }
}

private final class LockedArray<Element>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Element] = []

    func append(_ element: Element) {
        lock.lock()
        storage.append(element)
        lock.unlock()
    }

    func snapshot() -> [Element] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

private final class LockedCooldownLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Int64] = []

    func append(_ value: Int64) {
        lock.lock()
        values.append(value)
        lock.unlock()
    }

    func snapshot() -> [Int64] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}

final class BatchThermalControllerTests: XCTestCase {
    func testNominalAndFairConcurrencyLimits() async {
        let thermal = AtomicThermalBox(.nominal)
        let sleep = RecordingSleepProvider()

        let ctrl6 = BatchThermalController(thermalProvider: { thermal.get() }, sleepProvider: sleep, processorCount: 6)
        let decision6 = await ctrl6.evaluateAndCooldownIfNeeded()
        XCTAssertEqual(decision6, .proceed(effectiveImageLimit: 3, thermalState: .nominal))

        let ctrl8 = BatchThermalController(thermalProvider: { thermal.get() }, sleepProvider: sleep, processorCount: 8)
        let decision8 = await ctrl8.evaluateAndCooldownIfNeeded()
        XCTAssertEqual(decision8, .proceed(effectiveImageLimit: 3, thermalState: .nominal))

        let ctrl4 = BatchThermalController(thermalProvider: { thermal.get() }, sleepProvider: sleep, processorCount: 4)
        let decision4 = await ctrl4.evaluateAndCooldownIfNeeded()
        XCTAssertEqual(decision4, .proceed(effectiveImageLimit: 2, thermalState: .nominal))

        let ctrl1 = BatchThermalController(thermalProvider: { thermal.get() }, sleepProvider: sleep, processorCount: 1)
        let decision1 = await ctrl1.evaluateAndCooldownIfNeeded()
        XCTAssertEqual(decision1, .proceed(effectiveImageLimit: 1, thermalState: .nominal))

        // Fair must throttle to 1 regardless of cores
        thermal.set(.fair)
        let decisionFair = await ctrl6.evaluateAndCooldownIfNeeded()
        XCTAssertEqual(decisionFair, .proceed(effectiveImageLimit: 1, thermalState: .fair))
        XCTAssertTrue(sleep.sleeps.isEmpty)
    }

    func testSeriousCooldown5sThen15sThenThermalPaused() async {
        let thermal = AtomicThermalBox(.serious)
        let sleep = RecordingSleepProvider()
        let ctrl = BatchThermalController(thermalProvider: { thermal.get() }, sleepProvider: sleep, processorCount: 6)

        let reportedCooldowns = LockedCooldownLog()
        let decision = await ctrl.evaluateAndCooldownIfNeeded(
            onCooldownStateChanged: { _, sec in
                reportedCooldowns.append(sec)
            }
        )

        if case .pauseThermal(let state, _) = decision {
            XCTAssertEqual(state, .serious)
        } else {
            XCTFail("Expected .pauseThermal(.serious), got \(decision)")
        }

        XCTAssertEqual(sleep.sleeps, [5_000_000_000, 15_000_000_000])
        XCTAssertEqual(reportedCooldowns.snapshot(), [5, 15, 0])
        XCTAssertEqual(ctrl.currentCooldownSecondsRemaining(), 0)
    }

    func testSeriousRecoversAfterFirst5sCooldown() async {
        let thermal = AtomicThermalBox(.serious)
        let sleep = RecordingSleepProvider { _, callIndex in
            if callIndex == 1 {
                thermal.set(.nominal)
            }
        }
        let ctrl = BatchThermalController(thermalProvider: { thermal.get() }, sleepProvider: sleep, processorCount: 6)

        let decision = await ctrl.evaluateAndCooldownIfNeeded()
        XCTAssertEqual(decision, .proceed(effectiveImageLimit: 3, thermalState: .nominal))
        XCTAssertEqual(sleep.sleeps, [5_000_000_000])
    }

    func testSeriousRecoversToFairAfterSecond15sCooldown() async {
        let thermal = AtomicThermalBox(.serious)
        let sleep = RecordingSleepProvider { _, callIndex in
            if callIndex == 2 {
                thermal.set(.fair)
            }
        }
        let ctrl = BatchThermalController(thermalProvider: { thermal.get() }, sleepProvider: sleep, processorCount: 6)

        let decision = await ctrl.evaluateAndCooldownIfNeeded()
        XCTAssertEqual(decision, .proceed(effectiveImageLimit: 1, thermalState: .fair))
        XCTAssertEqual(sleep.sleeps, [5_000_000_000, 15_000_000_000])
    }

    func testCriticalPausesImmediatelyWithZeroSleep() async {
        let thermal = AtomicThermalBox(.critical)
        let sleep = RecordingSleepProvider()
        let ctrl = BatchThermalController(thermalProvider: { thermal.get() }, sleepProvider: sleep, processorCount: 6)

        let decision = await ctrl.evaluateAndCooldownIfNeeded()
        if case .pauseThermal(let state, _) = decision {
            XCTAssertEqual(state, .critical)
        } else {
            XCTFail("Expected immediate .pauseThermal(.critical), got \(decision)")
        }
        XCTAssertTrue(sleep.sleeps.isEmpty)
    }

    func testCancelMidCooldownReturnsCancelledImmediately() async {
        let thermal = AtomicThermalBox(.serious)
        let sleep = RecordingSleepProvider { _, _ in
            throw CancellationError()
        }
        let ctrl = BatchThermalController(thermalProvider: { thermal.get() }, sleepProvider: sleep, processorCount: 6)

        let decision = await ctrl.evaluateAndCooldownIfNeeded()
        XCTAssertEqual(decision, .cancelled)
        XCTAssertEqual(sleep.sleeps, [5_000_000_000])
        XCTAssertEqual(ctrl.currentCooldownSecondsRemaining(), 0)
    }
}
