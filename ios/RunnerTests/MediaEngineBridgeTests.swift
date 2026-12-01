import XCTest
@testable import Runner

private struct StubDiskSpaceProvider: DiskSpaceProviding {
    let available: () -> Int64
    func availableBytes(for directoryURL: URL) -> Int64 {
        return available()
    }
}

private struct StubThermalProvider: ThermalStateProviding {
    var currentThermalState: ProcessInfo.ThermalState = .fair
}

final class MediaEngineBridgeTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("aeroshrink_bridge_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root = tempRoot {
            try? FileManager.default.removeItem(at: root)
        }
    }

    func testCompressMediaValidatesMissingEmptyPreflightAndUnsupportedInOrder() throws {
        var available: Int64 = 10_000
        let guardUtil = StorageGuard(
            workParentDirectory: tempRoot,
            diskSpaceProvider: StubDiskSpaceProvider { available }
        )
        let monitor = ThermalMonitor(stateProvider: StubThermalProvider())
        let bridge = MediaEngineBridge(
            storageGuard: guardUtil,
            thermalMonitor: monitor,
            onThermalLevelChanged: { _ in }
        )

        XCTAssertEqual(try bridge.getThermalLevel(), .fair)

        // 1. Missing file -> .corruptedInput
        let missing = runCompress(
            bridge: bridge,
            taskId: "t_missing",
            inputPath: tempRoot.appendingPathComponent("missing.jpg").path
        )
        XCTAssertEqual(missing.status, .failed)
        XCTAssertEqual(missing.errorCode, .corruptedInput)

        // 2. 0-byte file -> .corruptedInput even with 0 available bytes
        available = 0
        let zeroFile = tempRoot.appendingPathComponent("zero.jpg")
        try Data().write(to: zeroFile)
        let zero = runCompress(bridge: bridge, taskId: "t_zero", inputPath: zeroFile.path)
        XCTAssertEqual(zero.status, .failed)
        XCTAssertEqual(zero.errorCode, .corruptedInput)

        // 3. Non-empty file + insufficient storage -> .insufficientStorage
        let realFile = tempRoot.appendingPathComponent("photo.jpg")
        try Data(repeating: 1, count: 1000).write(to: realFile)
        available = 1500
        let lowSpace = runCompress(bridge: bridge, taskId: "t_low", inputPath: realFile.path)
        XCTAssertEqual(lowSpace.status, .failed)
        XCTAssertEqual(lowSpace.errorCode, .insufficientStorage)
        XCTAssertEqual(lowSpace.originalSizeBytes, 1000)

        // 4. Non-empty file + sufficient storage -> .unsupportedCodec
        available = 1501
        let stub = runCompress(bridge: bridge, taskId: "t_ok", inputPath: realFile.path)
        XCTAssertEqual(stub.status, .failed)
        XCTAssertEqual(stub.errorCode, .unsupportedCodec)
        XCTAssertEqual(stub.originalSizeBytes, 1000)

        let remaining = (try? FileManager.default.contentsOfDirectory(atPath: guardUtil.workDirectory.path)) ?? []
        XCTAssertTrue(remaining.isEmpty)
    }

    func testCancelTaskCleanupAndDisposeStopsThermalUpdates() throws {
        let guardUtil = StorageGuard(
            workParentDirectory: tempRoot,
            diskSpaceProvider: StubDiskSpaceProvider { 100_000 }
        )
        let center = NotificationCenter()
        let tokenObj = NSObject()
        let thermalProvider = StubThermalProvider()
        let monitor = ThermalMonitor(
            stateProvider: thermalProvider,
            notificationCenter: center,
            notificationObject: tokenObj
        )
        var thermalEvents: [DeviceThermalLevel] = []
        let bridge = MediaEngineBridge(
            storageGuard: guardUtil,
            thermalMonitor: monitor,
            onThermalLevelChanged: { level in
                thermalEvents.append(level)
            }
        )
        bridge.start()

        let tempFile = try guardUtil.createTempOutputFile(taskId: "t_cleanup", extension: "jpg")
        try Data(repeating: 0xAA, count: 64).write(to: tempFile)
        XCTAssertEqual(try bridge.cleanupAllTempFiles(), 64)

        let realFile = tempRoot.appendingPathComponent("video.mov")
        try Data(repeating: 1, count: 500).write(to: realFile)
        try bridge.cancelTask(taskId: "t_cancel")
        let cancelled = runCompress(bridge: bridge, taskId: "t_cancel", inputPath: realFile.path)
        XCTAssertEqual(cancelled.status, .cancelled)
        XCTAssertEqual(cancelled.errorCode, .none)

        bridge.dispose()
        center.post(name: ProcessInfo.thermalStateDidChangeNotification, object: tokenObj)
        XCTAssertTrue(thermalEvents.isEmpty)
    }

    private func runCompress(
        bridge: MediaEngineBridge,
        taskId: String,
        inputPath: String
    ) -> CompressionResult {
        let exp = expectation(description: "compress")
        var output: CompressionResult?
        let req = CompressionRequest(
            taskId: taskId,
            inputPath: inputPath,
            mediaType: .image,
            preset: .smartBalance,
            outputFormat: .autoOptimal,
            stripPrivacyMetadata: false,
            targetSizeBytes: nil,
            maxDimensionPx: nil,
            muteAudio: false
        )
        bridge.compressMedia(request: req) { result in
            output = try? result.get()
            exp.fulfill()
        }
        wait(for: [exp], timeout: 2.0)
        return output!
    }
}
