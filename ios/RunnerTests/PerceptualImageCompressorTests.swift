import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Runner

private struct MockImageDiskProvider: DiskSpaceProviding {
    let available: () -> Int64
    func availableBytes(for directoryURL: URL) -> Int64 { available() }
}

final class PerceptualImageCompressorTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("aeroshrink_img_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root = tempRoot {
            try? FileManager.default.removeItem(at: root)
        }
    }

    func testTargetSize100KBLandsWithinWindowAndCleansTrialFiles() throws {
        let guardUtil = StorageGuard(
            workParentDirectory: tempRoot,
            diskSpaceProvider: MockImageDiskProvider { 200_000_000 }
        )
        let compressor = PerceptualImageCompressor(storageGuard: guardUtil)
        let sourceURL = tempRoot.appendingPathComponent("high_res.jpg")
        try createSyntheticNoiseJpeg(at: sourceURL, width: 2000, height: 1500, quality: 0.98)

        let origSize = try fileSize(at: sourceURL)
        let req = EngineCompressionRequest(
            taskId: "ios_100kb",
            inputPath: sourceURL.path,
            mediaType: .image,
            preset: .targetSize,
            outputFormat: .jpeg,
            stripPrivacyMetadata: false,
            targetSizeBytes: 100 * 1024,
            maxDimensionPx: nil,
            muteAudio: false
        )

        let res = compressor.compress(
            request: req,
            originalSizeBytes: origSize,
            isCancelled: { false },
            onProgress: { _ in }
        )

        XCTAssertEqual(res.status, .success)
        XCTAssertEqual(res.errorCode, .none)
        XCTAssertGreaterThanOrEqual(res.compressedSizeBytes, 85 * 1024)
        XCTAssertLessThanOrEqual(res.compressedSizeBytes, 100 * 1024)

        let taskDir = guardUtil.workDirectory.appendingPathComponent("ios_100kb")
        let files = try FileManager.default.contentsOfDirectory(atPath: taskDir.path)
        XCTAssertEqual(files.count, 1)
    }

    func testSmartSkipAndCorruptedInputAndUnsupportedFormatsLeaveZeroTempFiles() throws {
        let guardUtil = StorageGuard(
            workParentDirectory: tempRoot,
            diskSpaceProvider: MockImageDiskProvider { 50_000_000 }
        )
        let compressor = PerceptualImageCompressor(storageGuard: guardUtil)

        // Tiny already-compressed image triggers Smart Skip
        let tinyURL = tempRoot.appendingPathComponent("tiny.jpg")
        try createSyntheticNoiseJpeg(at: tinyURL, width: 64, height: 64, quality: 0.45)
        let tinySize = try fileSize(at: tinyURL)

        let skipRes = compressor.compress(
            request: EngineCompressionRequest(
                taskId: "ios_skip",
                inputPath: tinyURL.path,
                mediaType: .image,
                preset: .maxClarity,
                outputFormat: .jpeg,
                stripPrivacyMetadata: false,
                targetSizeBytes: nil,
                maxDimensionPx: nil,
                muteAudio: false
            ),
            originalSizeBytes: tinySize,
            isCancelled: { false },
            onProgress: { _ in }
        )
        XCTAssertEqual(skipRes.status, .skippedNoGain)
        XCTAssertNil(skipRes.outputTempPath)
        XCTAssertFalse(FileManager.default.fileExists(atPath: guardUtil.workDirectory.appendingPathComponent("ios_skip").path))

        // Corrupted input -> .corruptedInput and 0 leftover files
        let corruptURL = tempRoot.appendingPathComponent("corrupt.jpg")
        try Data([0x00, 0x11, 0x22, 0x33]).write(to: corruptURL)
        let corruptRes = compressor.compress(
            request: EngineCompressionRequest(
                taskId: "ios_corrupt",
                inputPath: corruptURL.path,
                mediaType: .image,
                preset: .smartBalance,
                outputFormat: .autoOptimal,
                stripPrivacyMetadata: false,
                targetSizeBytes: nil,
                maxDimensionPx: nil,
                muteAudio: false
            ),
            originalSizeBytes: 4,
            isCancelled: { false },
            onProgress: { _ in }
        )
        XCTAssertEqual(corruptRes.status, .failed)
        XCTAssertEqual(corruptRes.errorCode, .corruptedInput)
        XCTAssertFalse(FileManager.default.fileExists(atPath: guardUtil.workDirectory.appendingPathComponent("ios_corrupt").path))

        // Video/WebP output formats rejected cleanly for images
        for fmt in [EngineOutputFormat.hevc, .h264, .webp] {
            let fmtRes = compressor.compress(
                request: EngineCompressionRequest(
                    taskId: "ios_fmt_\(fmt)",
                    inputPath: tinyURL.path,
                    mediaType: .image,
                    preset: .smartBalance,
                    outputFormat: fmt,
                    stripPrivacyMetadata: false,
                    targetSizeBytes: nil,
                    maxDimensionPx: nil,
                    muteAudio: false
                ),
                originalSizeBytes: tinySize,
                isCancelled: { false },
                onProgress: { _ in }
            )
            XCTAssertEqual(fmtRes.status, .failed)
            XCTAssertEqual(fmtRes.errorCode, .unsupportedCodec)
        }
    }

    func testDynamicImageConcurrencyLimiterAdaptsToThermalLevel() async throws {
        var thermal: EngineDeviceThermalLevel = .nominal
        let limiter = ImageConcurrencyLimiter(
            thermalLevelProvider: { thermal },
            maxNominalPermits: 3
        )
        let nominalMax = await limiter.currentMaxPermits()
        XCTAssertEqual(nominalMax, 3)

        thermal = .fair
        let fairMax = await limiter.currentMaxPermits()
        XCTAssertEqual(fairMax, 1)

        thermal = .serious
        do {
            try await limiter.acquire()
            XCTFail("Expected thermalThrottled error")
        } catch ImageConcurrencyError.thermalThrottled {
            // Expected
        }
    }

    func testTargetSizeInvalidInputsAndAlreadySmallerBehavior() throws {
        let guardUtil = StorageGuard(
            workParentDirectory: tempRoot,
            diskSpaceProvider: MockImageDiskProvider { 50_000_000 }
        )
        let compressor = PerceptualImageCompressor(storageGuard: guardUtil)
        let sourceURL = tempRoot.appendingPathComponent("valid.jpg")
        try createSyntheticNoiseJpeg(at: sourceURL, width: 400, height: 300, quality: 0.90)
        let origSize = try fileSize(at: sourceURL)

        for badTarget in [nil as Int64?, 0, -1024] {
            let res = compressor.compress(
                request: EngineCompressionRequest(
                    taskId: "ios_bad_target_\(badTarget ?? -1)",
                    inputPath: sourceURL.path,
                    mediaType: .image,
                    preset: .targetSize,
                    outputFormat: .jpeg,
                    stripPrivacyMetadata: false,
                    targetSizeBytes: badTarget,
                    maxDimensionPx: nil,
                    muteAudio: false
                ),
                originalSizeBytes: origSize,
                isCancelled: { false },
                onProgress: { _ in }
            )
            XCTAssertEqual(res.status, .failed)
            XCTAssertEqual(res.errorCode, .corruptedInput)
        }

        // Original already <= targetBytes and stripPrivacyMetadata == false -> .skippedNoGain
        let alreadySmall = compressor.compress(
            request: EngineCompressionRequest(
                taskId: "ios_already_small",
                inputPath: sourceURL.path,
                mediaType: .image,
                preset: .targetSize,
                outputFormat: .jpeg,
                stripPrivacyMetadata: false,
                targetSizeBytes: origSize + 10_000,
                maxDimensionPx: nil,
                muteAudio: false
            ),
            originalSizeBytes: origSize,
            isCancelled: { false },
            onProgress: { _ in }
        )
        XCTAssertEqual(alreadySmall.status, .skippedNoGain)
        XCTAssertNil(alreadySmall.outputTempPath)
    }

    func testTargetSizeMidLoopCancellationReturnsCancelledWithZeroLeaks() throws {
        let guardUtil = StorageGuard(
            workParentDirectory: tempRoot,
            diskSpaceProvider: MockImageDiskProvider { 200_000_000 }
        )
        let compressor = PerceptualImageCompressor(storageGuard: guardUtil)
        let sourceURL = tempRoot.appendingPathComponent("cancel_mid.jpg")
        try createSyntheticNoiseJpeg(at: sourceURL, width: 1600, height: 1200, quality: 0.98)
        let origSize = try fileSize(at: sourceURL)

        let lock = NSLock()
        var progressCount = 0

        let res = compressor.compress(
            request: EngineCompressionRequest(
                taskId: "ios_cancel_mid",
                inputPath: sourceURL.path,
                mediaType: .image,
                preset: .targetSize,
                outputFormat: .jpeg,
                stripPrivacyMetadata: true,
                targetSizeBytes: 80 * 1024,
                maxDimensionPx: nil,
                muteAudio: false
            ),
            originalSizeBytes: origSize,
            isCancelled: {
                lock.lock()
                defer { lock.unlock() }
                return progressCount >= 2
            },
            onProgress: { _ in
                lock.lock()
                progressCount += 1
                lock.unlock()
            }
        )

        XCTAssertEqual(res.status, .cancelled)
        XCTAssertNil(res.outputTempPath)
        XCTAssertFalse(FileManager.default.fileExists(atPath: guardUtil.workDirectory.appendingPathComponent("ios_cancel_mid").path))
    }

    func testDynamicImageConcurrencyLimiterCapsFairAtOneAndWakesQueuedWaitersOnNominal() async throws {
        final class StateBox: @unchecked Sendable {
            private let lock = NSLock()
            var thermal: EngineDeviceThermalLevel = .fair
            var active = 0
            var maxSeenAtFair = 0
            var queuedStarted = 0

            func getThermal() -> EngineDeviceThermalLevel {
                lock.lock()
                defer { lock.unlock() }
                return thermal
            }

            func setThermal(_ next: EngineDeviceThermalLevel) {
                lock.lock()
                thermal = next
                lock.unlock()
            }

            func enter() {
                lock.lock()
                active += 1
                maxSeenAtFair = max(maxSeenAtFair, active)
                lock.unlock()
            }

            func leave() {
                lock.lock()
                active -= 1
                lock.unlock()
            }

            func incrementQueuedStarted() -> Int {
                lock.lock()
                queuedStarted += 1
                let v = queuedStarted
                lock.unlock()
                return v
            }
        }

        let box = StateBox()
        let limiter = ImageConcurrencyLimiter(
            thermalLevelProvider: { box.getThermal() },
            maxNominalPermits: 3
        )

        // Part A: under .fair, concurrency never exceeds 1
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<3 {
                group.addTask {
                    try await limiter.withPermit {
                        box.enter()
                        try await Task.sleep(nanoseconds: 20_000_000)
                        box.leave()
                    }
                }
            }
            try await group.waitForAll()
        }
        XCTAssertEqual(box.maxSeenAtFair, 1)

        // Part B: acquire 1 permit at .fair while holding it, enqueue 2 waiters, switch .fair -> .nominal
        try await limiter.acquire()
        let t2 = Task {
            try await limiter.withPermit {
                _ = box.incrementQueuedStarted()
            }
        }
        let t3 = Task {
            try await limiter.withPermit {
                _ = box.incrementQueuedStarted()
            }
        }
        try await Task.sleep(nanoseconds: 30_000_000)
        box.setThermal(.nominal)
        await limiter.refreshThermalPolicy()
        try await t2.value
        try await t3.value
        await limiter.release()
        XCTAssertEqual(box.incrementQueuedStarted() - 1, 2)
    }

    private func createSyntheticNoiseJpeg(at url: URL, width: Int, height: Int, quality: Double) throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let idx = (y * width + x) * 4
                pixels[idx] = UInt8((x * 7 + y * 3) & 0xFF)
                pixels[idx + 1] = UInt8((x * 11 + y * 5) & 0xFF)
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
            throw NSError(domain: "Test", code: 1)
        }
        CGImageDestinationAddImage(dest, cgImage, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func fileSize(at url: URL) throws -> Int64 {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs[.size] as? NSNumber)?.int64Value ?? 0
    }
}
