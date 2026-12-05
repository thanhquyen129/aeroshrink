import XCTest
@testable import Runner

private final class MockThermalStateProvider: ThermalStateProviding {
    var currentThermalState: ProcessInfo.ThermalState = .nominal
}

final class ThermalMonitorTests: XCTestCase {
    func testMapThermalStateMapsAllStatesAccurately() {
        XCTAssertEqual(ThermalMonitor.mapThermalState(.nominal), .nominal)
        XCTAssertEqual(ThermalMonitor.mapThermalState(.fair), .fair)
        XCTAssertEqual(ThermalMonitor.mapThermalState(.serious), .serious)
        XCTAssertEqual(ThermalMonitor.mapThermalState(.critical), .critical)
    }

    func testListenerDeduplicatesAndStopsCleanly() {
        let provider = MockThermalStateProvider()
        let center = NotificationCenter()
        let tokenObject = NSObject()
        let monitor = ThermalMonitor(
            stateProvider: provider,
            notificationCenter: center,
            notificationObject: tokenObject
        )

        var emitted: [EngineDeviceThermalLevel] = []
        monitor.startListening { level in
            emitted.append(level)
        }

        // Same .nominal state must deduplicate
        center.post(name: ProcessInfo.thermalStateDidChangeNotification, object: tokenObject)
        XCTAssertTrue(emitted.isEmpty)

        provider.currentThermalState = .fair
        center.post(name: ProcessInfo.thermalStateDidChangeNotification, object: tokenObject)
        center.post(name: ProcessInfo.thermalStateDidChangeNotification, object: tokenObject)

        provider.currentThermalState = .serious
        center.post(name: ProcessInfo.thermalStateDidChangeNotification, object: tokenObject)

        provider.currentThermalState = .critical
        center.post(name: ProcessInfo.thermalStateDidChangeNotification, object: tokenObject)

        XCTAssertEqual(emitted, [.fair, .serious, .critical])

        monitor.stopListening()
        provider.currentThermalState = .nominal
        center.post(name: ProcessInfo.thermalStateDidChangeNotification, object: tokenObject)
        XCTAssertEqual(emitted, [.fair, .serious, .critical])
    }
}
