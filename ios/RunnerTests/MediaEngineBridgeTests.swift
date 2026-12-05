import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Runner

private struct StubDiskSpaceProvider: DiskSpaceProviding {
    let available: () -> Int64
    func availableBytes(for directoryURL: URL) -> Int64 {
        return available()
    }
}

private final class MutableThermalProvider: ThermalStateProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var state: ProcessInfo.ThermalState

    init(_ initial: ProcessInfo.ThermalState = .fair) {
        self.state = initial
    }

    var currentThermalState: ProcessInfo.ThermalState {
        lock.lock()
        defer { lock.unlock() }
        return state
    }

    func set(_ next: ProcessInfo.ThermalState) {
        lock.lock()
        state = next
        lock.unlock()
    }
}

private typealias StubThermalProvider = MutableThermalProvider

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

    func testCompressMediaValidatesMissingEmptyPreflightAndCorruptedVideoInOrder() throws {
        var available: Int64 = 10_000
        let guardUtil = StorageGuard(
            workParentDirectory: tempRoot,
            diskSpaceProvider: StubDiskSpaceProvider { available },
            minimumFloorBytes: 0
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

        // 3. Non-empty file + insufficient storage -> .insufficientStorage (preflight before decode)
        let realFile = tempRoot.appendingPathComponent("video.mp4")
        try Data(repeating: 1, count: 1000).write(to: realFile)
        available = 1500
        let lowSpace = runCompress(bridge: bridge, taskId: "t_low", inputPath: realFile.path, mediaType: .video)
        XCTAssertEqual(lowSpace.status, .failed)
        XCTAssertEqual(lowSpace.errorCode, .insufficientStorage)
        XCTAssertEqual(lowSpace.originalSizeBytes, 1000)

        // 4. Non-decodable fake video bytes + sufficient storage -> real engine .corruptedInput (not stub unsupportedCodec)
        available = 1501
        let corrupt = runCompress(
            bridge: bridge,
            taskId: "t_ok",
            inputPath: realFile.path,
            mediaType: .video,
            timeout: 15.0
        )
        XCTAssertEqual(corrupt.status, .failed)
        XCTAssertEqual(corrupt.errorCode, .corruptedInput)
        XCTAssertEqual(corrupt.originalSizeBytes, 1000)
        XCTAssertNil(corrupt.outputTempPath)

        let remaining = (try? FileManager.default.contentsOfDirectory(atPath: guardUtil.workDirectory.path)) ?? []
        XCTAssertTrue(remaining.isEmpty)
    }

    func testVideoHardwareEncoderBusyWhenConcurrencyGateHeld() throws {
        let guardUtil = StorageGuard(
            workParentDirectory: tempRoot,
            diskSpaceProvider: StubDiskSpaceProvider { 100_000_000 },
            minimumFloorBytes: 0
        )
        let monitor = ThermalMonitor(stateProvider: StubThermalProvider())
        let gate = VideoConcurrencyGate(thermalLevelProvider: { .nominal })
        XCTAssertTrue(gate.tryAcquire(taskId: "holder_task"))
        defer { gate.release(taskId: "holder_task") }

        let bridge = MediaEngineBridge(
            storageGuard: guardUtil,
            thermalMonitor: monitor,
            onThermalLevelChanged: { _ in },
            videoConcurrencyGate: gate
        )

        let fakeVideo = tempRoot.appendingPathComponent("busy.mp4")
        try Data(repeating: 0xCD, count: 2_048).write(to: fakeVideo)

        let busy = runCompress(
            bridge: bridge,
            taskId: "challenger_task",
            inputPath: fakeVideo.path,
            mediaType: .video
        )
        XCTAssertEqual(busy.status, .failed)
        XCTAssertEqual(busy.errorCode, .hardwareEncoderBusy)
        XCTAssertEqual(busy.originalSizeBytes, 2_048)
        XCTAssertNil(busy.outputTempPath)
        XCTAssertEqual(gate.currentActiveTaskId, "holder_task")
    }

    func testCancelTaskCleanupAndDisposeStopsThermalUpdates() throws {
        let guardUtil = StorageGuard(
            workParentDirectory: tempRoot,
            diskSpaceProvider: StubDiskSpaceProvider { 100_000 },
            minimumFloorBytes: 0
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

    func testSeriousThermalStateReturnsThermalPausedAndThrottled() throws {
        let guardUtil = StorageGuard(
            workParentDirectory: tempRoot,
            diskSpaceProvider: StubDiskSpaceProvider { 100_000_000 },
            minimumFloorBytes: 0
        )
        let monitor = ThermalMonitor(stateProvider: MutableThermalProvider(.serious))
        let bridge = MediaEngineBridge(
            storageGuard: guardUtil,
            thermalMonitor: monitor,
            onThermalLevelChanged: { _ in }
        )

        let srcURL = tempRoot.appendingPathComponent("thermal_src.jpg")
        try createTestJpeg(at: srcURL, width: 640, height: 480)

        let result = runCompress(
            bridge: bridge,
            taskId: "t_serious_thermal",
            inputPath: srcURL.path,
            mediaType: .image,
            preset: .smartBalance
        )
        XCTAssertEqual(result.status, .thermalPaused)
        XCTAssertEqual(result.errorCode, .thermalThrottled)
        XCTAssertNil(result.outputTempPath)
    }

    func testActiveCompressionCancelTaskTriggersRaceGuardAndLeavesZeroTempFiles() throws {
        let guardUtil = StorageGuard(
            workParentDirectory: tempRoot,
            diskSpaceProvider: StubDiskSpaceProvider { 100_000_000 },
            minimumFloorBytes: 0
        )
        let monitor = ThermalMonitor(stateProvider: MutableThermalProvider(.nominal))
        final class BridgeRef: @unchecked Sendable {
            weak var bridge: MediaEngineBridge?
        }
        let bridgeRef = BridgeRef()
        let bridge = MediaEngineBridge(
            storageGuard: guardUtil,
            thermalMonitor: monitor,
            onThermalLevelChanged: { _ in },
            onProgressChanged: { taskId, _ in
                try? bridgeRef.bridge?.cancelTask(taskId: taskId)
            }
        )
        bridgeRef.bridge = bridge
        bridge.start()
        defer { bridge.dispose() }

        let srcURL = tempRoot.appendingPathComponent("active_cancel.jpg")
        try createTestJpeg(at: srcURL, width: 1600, height: 1200)

        let result = runCompress(
            bridge: bridge,
            taskId: "t_active_cancel",
            inputPath: srcURL.path,
            mediaType: .image,
            preset: .targetSize,
            targetSizeBytes: 80 * 1024
        )
        XCTAssertEqual(result.status, .cancelled)
        XCTAssertEqual(result.errorCode, .none)
        XCTAssertNil(result.outputTempPath)
        let remaining = (try? FileManager.default.contentsOfDirectory(atPath: guardUtil.workDirectory.path)) ?? []
        XCTAssertTrue(remaining.isEmpty)
    }

    private func runCompress(
        bridge: MediaEngineBridge,
        taskId: String,
        inputPath: String,
        mediaType: MediaType = .image,
        preset: CompressionPreset = .smartBalance,
        targetSizeBytes: Int64? = nil,
        timeout: TimeInterval = 5.0
    ) -> CompressionResult {
        let exp = expectation(description: "compress")
        var output: CompressionResult?
        let req = CompressionRequest(
            taskId: taskId,
            inputPath: inputPath,
            mediaType: mediaType,
            preset: preset,
            outputFormat: .autoOptimal,
            stripPrivacyMetadata: false,
            targetSizeBytes: targetSizeBytes,
            maxDimensionPx: nil,
            muteAudio: false
        )
        bridge.compressMedia(request: req) { result in
            output = try? result.get()
            exp.fulfill()
        }
        wait(for: [exp], timeout: timeout)
        return output!
    }

    private func createTestJpeg(at url: URL, width: Int, height: Int) throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let idx = (y * width + x) * 4
                pixels[idx] = UInt8((x * 5 + y * 3) & 0xFF)
                pixels[idx + 1] = UInt8((x * 7 + y * 11) & 0xFF)
                pixels[idx + 2] = UInt8((x ^ y) & 0xFF)
                pixels[idx + 3] = 255
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let cgImage = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: width * 4,
                  space: colorSpace,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              ),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw NSError(domain: "MediaEngineBridgeTests", code: 1)
        }
        CGImageDestinationAddImage(dest, cgImage, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }
}
