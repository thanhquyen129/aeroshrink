import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import Runner

final class SharePrivacyPassthroughTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("aeroshrink_share_privacy_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    func testPrivacyRewriteStripsGpsAndPreservesOrientation() throws {
        let source = tempRoot.appendingPathComponent("gps.jpg")
        try writeSampleJpegWithGps(at: source, orientation: 6)

        let dest = tempRoot.appendingPathComponent("stripped.jpg")
        XCTAssertTrue(
            MetadataHandler.rewriteImageFileWithPrivacyApplied(
                sourceURL: source,
                destinationURL: dest,
                stripPrivacyMetadata: true,
                pixelsAlreadyOriented: false
            )
        )

        let props = readProperties(at: dest)
        XCTAssertNil(props[kCGImagePropertyGPSDictionary])
        XCTAssertEqual((props[kCGImagePropertyOrientation] as? NSNumber)?.intValue, 6)
        XCTAssertTrue(MetadataHandler.isImagePrivacyStripped(at: dest))
    }

    func testPrivacyPassthroughOnNoGainReturnsStrippedOutput() throws {
        let source = tempRoot.appendingPathComponent("already_small.jpg")
        try writeSampleJpegWithGps(at: source, orientation: 1)

        let guardInstance = StorageGuard(workParentDirectory: tempRoot)
        let compressor = PerceptualImageCompressor(storageGuard: guardInstance)
        let originalSize = try fileSize(source)
        let request = EngineCompressionRequest(
            taskId: "privacy_passthrough_test",
            inputPath: source.path,
            mediaType: .image,
            preset: .smartBalance,
            outputFormat: .jpeg,
            stripPrivacyMetadata: true,
            targetSizeBytes: nil,
            maxDimensionPx: 2560,
            muteAudio: false,
            privacyPassthroughOnNoGain: true
        )

        let result = compressor.compress(
            request: request,
            originalSizeBytes: originalSize,
            isCancelled: { false },
            onProgress: { _ in }
        )

        XCTAssertEqual(result.status, .success)
        guard let outPath = result.outputTempPath else {
            return XCTFail("Expected privacy-passthrough output path")
        }
        let outURL = URL(fileURLWithPath: outPath)
        XCTAssertTrue(MetadataHandler.isImagePrivacyStripped(at: outURL))
        let outProps = readProperties(at: outURL)
        XCTAssertNil(outProps[kCGImagePropertyGPSDictionary])
        XCTAssertEqual((outProps[kCGImagePropertyOrientation] as? NSNumber)?.intValue, 1)
    }

    private func readProperties(at url: URL) -> [CFString: Any] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return [:] }
        return (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
    }

    private func fileSize(_ url: URL) throws -> Int64 {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs[.size] as? NSNumber)?.int64Value ?? 0
    }

    private func writeSampleJpegWithGps(at url: URL, orientation: Int) throws {
        let width = 32
        let height = 24
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let image = ctx.makeImage() else {
            throw NSError(domain: "Test", code: 1)
        }
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil) else {
            throw NSError(domain: "Test", code: 2)
        }
        let props: [CFString: Any] = [
            kCGImagePropertyOrientation: orientation,
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 10.5,
                kCGImagePropertyGPSLongitude: 106.5,
            ],
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFMake: "Apple",
                kCGImagePropertyTIFFModel: "iPhone",
            ],
        ]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "Test", code: 3)
        }
    }
}