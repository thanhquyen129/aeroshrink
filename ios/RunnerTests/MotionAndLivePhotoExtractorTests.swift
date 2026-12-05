import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Runner

private struct StaticDiskProvider: DiskSpaceProviding {
    func availableBytes(for directoryURL: URL) -> Int64 { 50_000_000 }
}

final class MotionAndLivePhotoExtractorTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("aeroshrink_motion_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root = tempRoot {
            try? FileManager.default.removeItem(at: root)
        }
    }

    func testExtractStillOnlyOnStaticImageWithoutPrivacyStripReturnsSkippedNoGain() throws {
        let guardUtil = StorageGuard(
            workParentDirectory: tempRoot,
            diskSpaceProvider: StaticDiskProvider()
        )
        let compressor = PerceptualImageCompressor(storageGuard: guardUtil)
        let staticURL = tempRoot.appendingPathComponent("static.jpg")
        try createMinimalJpeg(at: staticURL)

        let attrs = try FileManager.default.attributesOfItem(atPath: staticURL.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0

        let res = compressor.compress(
            request: EngineCompressionRequest(
                taskId: "ios_static_extract",
                inputPath: staticURL.path,
                mediaType: .motionPhoto,
                preset: .extractStillOnly,
                outputFormat: .autoOptimal,
                stripPrivacyMetadata: false,
                targetSizeBytes: nil,
                maxDimensionPx: nil,
                muteAudio: false
            ),
            originalSizeBytes: size,
            isCancelled: { false },
            onProgress: { _ in }
        )

        XCTAssertEqual(res.status, .skippedNoGain)
        XCTAssertNil(res.outputTempPath)
    }

    func testAndroidMotionPhotoExtractionStripsMp4TrailerAndXmpTags() throws {
        let fakeMp4 = Data([0x00, 0x00, 0x00, 0x10]) + Data("ftyp".utf8) + Data(repeating: 0x33, count: 160)
        let xmp = "<x:xmpmeta><rdf:RDF><rdf:Description GCamera:MotionPhoto=\"1\" GCamera:MicroVideoOffset=\"\(fakeMp4.count)\"/></rdf:RDF></x:xmpmeta>"
        let jpegData = buildSyntheticMotionJpeg(xmp: xmp)
        let combinedURL = tempRoot.appendingPathComponent("PXL_motion.jpg")
        try (jpegData + fakeMp4).write(to: combinedURL)

        let inspection = LivePhotoExtractor.inspect(url: combinedURL)
        XCTAssertTrue(inspection.hasEmbeddedMotionOrMultiFrame)
        XCTAssertTrue(inspection.isAndroidMotionPhoto)

        let outURL = tempRoot.appendingPathComponent("still_out.jpg")
        XCTAssertTrue(
            LivePhotoExtractor.extractPrimaryStill(
                from: combinedURL,
                to: outURL,
                inspection: inspection,
                stripPrivacyMetadata: false
            )
        )
        let outData = try Data(contentsOf: outURL)
        let outStr = String(data: outData, encoding: .isoLatin1) ?? ""
        XCTAssertFalse(outStr.contains("GCamera:MotionPhoto"))
        XCTAssertFalse(outStr.contains("ftyp"))
        XCTAssertTrue(outStr.contains("Exif"))
    }

    private func createMinimalJpeg(at url: URL) throws {
        let cs = CGColorSpaceCreateDeviceRGB()
        let pixels = [UInt8](repeating: 180, count: 16 * 16 * 4)
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let img = CGImage(
                  width: 16,
                  height: 16,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: 16 * 4,
                  space: cs,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              ),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw NSError(domain: "Test", code: 1)
        }
        CGImageDestinationAddImage(dest, img, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func buildSyntheticMotionJpeg(xmp: String) -> Data {
        var out = Data([0xFF, 0xD8])
        func appendSegment(_ marker: UInt8, _ payload: Data) {
            let len = UInt16(payload.count + 2)
            out.append(0xFF)
            out.append(marker)
            out.append(UInt8((len >> 8) & 0xFF))
            out.append(UInt8(len & 0xFF))
            out.append(payload)
        }
        appendSegment(0xE1, Data("Exif\0\0FAKE".utf8))
        appendSegment(0xE1, Data("http://ns.adobe.com/xap/1.0/\0".utf8) + Data(xmp.utf8))
        appendSegment(0xDA, Data([0x01, 0x01, 0x00, 0x00, 0x3F, 0x00]))
        out.append(Data([0x12, 0x34, 0xFF, 0xD9]))
        return out
    }
}
