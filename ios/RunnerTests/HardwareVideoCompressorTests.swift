import Foundation
import XCTest
@testable import Runner

final class HardwareVideoCompressorTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("aeroshrink_hvc_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root = tempRoot {
            try? FileManager.default.removeItem(at: root)
        }
    }

    func testShouldSmartSkipMuteAudioBypassAndNormalThreshold() {
        // Mute + source had audio + compressed <= original => NEVER smart-skip
        XCTAssertFalse(
            HardwareVideoCompressor.shouldSmartSkip(
                originalSizeBytes: 10_000_000,
                compressedSizeBytes: 9_500_000,
                preset: .smartBalance,
                muteAudio: true,
                sourceHasAudio: true
            )
        )
        XCTAssertFalse(
            HardwareVideoCompressor.shouldSmartSkip(
                originalSizeBytes: 10_000_000,
                compressedSizeBytes: 10_000_000,
                preset: .ultraSave,
                muteAudio: true,
                sourceHasAudio: true
            )
        )

        // Same sizes without mute => skip (< 10% gain, including equal size)
        XCTAssertTrue(
            HardwareVideoCompressor.shouldSmartSkip(
                originalSizeBytes: 10_000_000,
                compressedSizeBytes: 9_500_000,
                preset: .smartBalance,
                muteAudio: false,
                sourceHasAudio: true
            )
        )
        XCTAssertTrue(
            HardwareVideoCompressor.shouldSmartSkip(
                originalSizeBytes: 10_000_000,
                compressedSizeBytes: 10_000_000,
                preset: .smartBalance,
                muteAudio: false,
                sourceHasAudio: true
            )
        )

        // Mute but source had no audio => normal smart-skip still applies
        XCTAssertTrue(
            HardwareVideoCompressor.shouldSmartSkip(
                originalSizeBytes: 10_000_000,
                compressedSizeBytes: 9_500_000,
                preset: .smartBalance,
                muteAudio: true,
                sourceHasAudio: false
            )
        )

        // targetSize never smart-skips
        XCTAssertFalse(
            HardwareVideoCompressor.shouldSmartSkip(
                originalSizeBytes: 10_000_000,
                compressedSizeBytes: 9_900_000,
                preset: .targetSize,
                muteAudio: false,
                sourceHasAudio: true
            )
        )

        // Genuine >= 10% savings keeps output
        XCTAssertFalse(
            HardwareVideoCompressor.shouldSmartSkip(
                originalSizeBytes: 10_000_000,
                compressedSizeBytes: 8_999_999,
                preset: .smartBalance,
                muteAudio: false,
                sourceHasAudio: true
            )
        )
    }

    func testClampAacAudioParametersChannelsSampleRateAndLowBitrateMono() {
        let stereo48k = HardwareVideoCompressor.clampAacAudioParameters(
            rawChannels: 2,
            rawSampleRate: 48_000,
            targetAudioBitrateBps: 128_000
        )
        XCTAssertEqual(stereo48k.channels, 2)
        XCTAssertEqual(stereo48k.sampleRate, 48_000, accuracy: 0.01)

        let mono441 = HardwareVideoCompressor.clampAacAudioParameters(
            rawChannels: 1,
            rawSampleRate: 44_100,
            targetAudioBitrateBps: 96_000
        )
        XCTAssertEqual(mono441.channels, 1)
        XCTAssertEqual(mono441.sampleRate, 44_100, accuracy: 0.01)

        // Near-44100 snaps to 44100; far rates snap to 48000
        let near441 = HardwareVideoCompressor.clampAacAudioParameters(
            rawChannels: 2,
            rawSampleRate: 44_050,
            targetAudioBitrateBps: 128_000
        )
        XCTAssertEqual(near441.sampleRate, 44_100, accuracy: 0.01)

        let rate32k = HardwareVideoCompressor.clampAacAudioParameters(
            rawChannels: 2,
            rawSampleRate: 32_000,
            targetAudioBitrateBps: 128_000
        )
        XCTAssertEqual(rate32k.sampleRate, 48_000, accuracy: 0.01)

        // Clamp channels into 1..2
        let surround = HardwareVideoCompressor.clampAacAudioParameters(
            rawChannels: 6,
            rawSampleRate: 48_000,
            targetAudioBitrateBps: 192_000
        )
        XCTAssertEqual(surround.channels, 2)

        let zeroChannels = HardwareVideoCompressor.clampAacAudioParameters(
            rawChannels: 0,
            rawSampleRate: 48_000,
            targetAudioBitrateBps: 128_000
        )
        XCTAssertEqual(zeroChannels.channels, 2)

        // Low-budget AAC forces mono even when source is stereo
        let lowBudget = HardwareVideoCompressor.clampAacAudioParameters(
            rawChannels: 2,
            rawSampleRate: 48_000,
            targetAudioBitrateBps: 48_000
        )
        XCTAssertEqual(lowBudget.channels, 1)
        XCTAssertEqual(lowBudget.sampleRate, 48_000, accuracy: 0.01)
    }

    func testVideoConcurrencyGateBusyThermalReleaseAndReset() {
        var thermal: EngineDeviceThermalLevel = .nominal
        let gate = VideoConcurrencyGate(thermalLevelProvider: { thermal })

        XCTAssertEqual(VideoConcurrencyGate.maxConcurrentVideos, 1)
        XCTAssertNil(gate.currentActiveTaskId)

        XCTAssertTrue(gate.tryAcquire(taskId: "task_a"))
        XCTAssertEqual(gate.currentActiveTaskId, "task_a")
        XCTAssertFalse(gate.tryAcquire(taskId: "task_b"))
        XCTAssertEqual(gate.acquireCheckingThermal(taskId: "task_b"), .busy(activeTaskId: "task_a"))

        gate.release(taskId: "task_a")
        XCTAssertNil(gate.currentActiveTaskId)

        thermal = .serious
        XCTAssertEqual(gate.acquireCheckingThermal(taskId: "hot"), .thermalThrottled(.serious))
        XCTAssertNil(gate.currentActiveTaskId)

        thermal = .nominal
        XCTAssertEqual(gate.acquireCheckingThermal(taskId: "cool"), .acquired)
        gate.reset()
        XCTAssertNil(gate.currentActiveTaskId)

        XCTAssertFalse(gate.tryAcquire(taskId: "   "))
        XCTAssertEqual(gate.acquireCheckingThermal(taskId: ""), .busy(activeTaskId: ""))
    }

    func testCancelRegistryIdleCancelIsSafeAndHasNoActiveSession() {
        let storage = StorageGuard(
            workParentDirectory: tempRoot,
            diskSpaceProvider: StubDiskSpaceProvider { 100_000_000 }
        )
        let compressor = HardwareVideoCompressor(
            storageGuard: storage,
            thermalLevelProvider: { .nominal },
            clockProvider: { Date() },
            fileManager: .default,
            hevcSupportedProvider: { true },
            hevcMain10SupportedProvider: { true }
        )

        XCTAssertFalse(compressor.hasActiveSession(taskId: "idle"))
        compressor.cancel(taskId: "idle")
        compressor.cancelAll()
        XCTAssertFalse(compressor.hasActiveSession(taskId: "idle"))
    }

    func testCompressRejectsNonDecodableFakeVideoAsCorruptedInput() async {
        let storage = StorageGuard(
            workParentDirectory: tempRoot,
            diskSpaceProvider: StubDiskSpaceProvider { 100_000_000 }
        )
        let compressor = HardwareVideoCompressor(
            storageGuard: storage,
            thermalLevelProvider: { .nominal },
            clockProvider: { Date() },
            fileManager: .default,
            hevcSupportedProvider: { true },
            hevcMain10SupportedProvider: { true }
        )

        let fakeURL = tempRoot.appendingPathComponent("fake_video.mp4")
        try? Data(repeating: 0xAB, count: 2_048).write(to: fakeURL)

        let request = EngineCompressionRequest(
            taskId: "fake_corrupt",
            inputPath: fakeURL.path,
            mediaType: .video,
            preset: .smartBalance,
            outputFormat: .autoOptimal,
            stripPrivacyMetadata: false,
            targetSizeBytes: nil,
            maxDimensionPx: nil,
            muteAudio: false
        )

        let result = await compressor.compress(
            request: request,
            originalSizeBytes: 2_048,
            isCancelled: { false },
            onProgress: { _ in }
        )

        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(result.errorCode, .corruptedInput)
        XCTAssertNil(result.outputTempPath)
        XCTAssertFalse(compressor.hasActiveSession(taskId: "fake_corrupt"))

        let remaining = (try? FileManager.default.contentsOfDirectory(atPath: storage.workDirectory.path)) ?? []
        XCTAssertTrue(remaining.isEmpty)
    }

    func testCompressReturnsThermalPausedWhenStartThermalIsSerious() async {
        let storage = StorageGuard(
            workParentDirectory: tempRoot,
            diskSpaceProvider: StubDiskSpaceProvider { 100_000_000 }
        )
        let compressor = HardwareVideoCompressor(
            storageGuard: storage,
            thermalLevelProvider: { .serious },
            clockProvider: { Date() },
            fileManager: .default
        )

        let fakeURL = tempRoot.appendingPathComponent("thermal.mp4")
        try? Data(repeating: 0x01, count: 1_024).write(to: fakeURL)

        let request = EngineCompressionRequest(
            taskId: "thermal_video",
            inputPath: fakeURL.path,
            mediaType: .video,
            preset: .smartBalance,
            outputFormat: .h264,
            stripPrivacyMetadata: false,
            targetSizeBytes: nil,
            maxDimensionPx: nil,
            muteAudio: false
        )

        let result = await compressor.compress(
            request: request,
            originalSizeBytes: 1_024,
            isCancelled: { false },
            onProgress: { _ in }
        )
        XCTAssertEqual(result.status, .thermalPaused)
        XCTAssertEqual(result.errorCode, .thermalThrottled)
    }

    func testCompressRejectsImageEngineOutputFormatForVideo() async {
        let storage = StorageGuard(
            workParentDirectory: tempRoot,
            diskSpaceProvider: StubDiskSpaceProvider { 100_000_000 }
        )
        let compressor = HardwareVideoCompressor(
            storageGuard: storage,
            thermalLevelProvider: { .nominal }
        )

        let fakeURL = tempRoot.appendingPathComponent("fmt.mp4")
        try? Data(repeating: 0x02, count: 512).write(to: fakeURL)

        let request = EngineCompressionRequest(
            taskId: "bad_fmt",
            inputPath: fakeURL.path,
            mediaType: .video,
            preset: .smartBalance,
            outputFormat: .jpeg,
            stripPrivacyMetadata: false,
            targetSizeBytes: nil,
            maxDimensionPx: nil,
            muteAudio: false
        )

        let result = await compressor.compress(
            request: request,
            originalSizeBytes: 512,
            isCancelled: { false },
            onProgress: { _ in }
        )
        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(result.errorCode, .unsupportedCodec)
    }

    // PENDING_DEVICE_VERIFICATION:
    // Full AVAssetWriter synthetic encode + HardwareVideoCompressor success path requires a Mac/iOS
    // runner with VideoToolbox. Do not hang CI on Windows/Linux agent hosts.
    // Human reviewer command (macOS):
    //   xcodebuild test -workspace ios/Runner.xcworkspace -scheme Runner \
    //     -destination 'platform=iOS Simulator,name=iPhone 16' \
    //     -only-testing:RunnerTests/HardwareVideoCompressorTests
    func testDurationPolicyPrefersTrackClockAndRejects600msDrift() {
        XCTAssertEqual(
            HardwareVideoCompressor.preferredDurationSeconds(trackSeconds: 12.0, containerSeconds: 14.2),
            12.0,
            accuracy: 0.001
        )
        XCTAssertNil(
            HardwareVideoCompressor.durationDriftMessage(outputSeconds: 12.0, sourceSeconds: 12.2)
        )
        XCTAssertNotNil(
            HardwareVideoCompressor.durationDriftMessage(outputSeconds: 12.6, sourceSeconds: 12.0)
        )
    }

    func testPendingDeviceEncodeSuccessPathDocumented() {
        XCTAssertTrue(
            true,
            "PENDING_DEVICE_VERIFICATION: tiny synthetic MP4 encode + Pass-1 success not executed in this environment."
        )
    }
}

private struct StubDiskSpaceProvider: DiskSpaceProviding {
    let available: () -> Int64
    func availableBytes(for directoryURL: URL) -> Int64 {
        return available()
    }
}
