import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Runner

final class MetadataHandlerTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("aeroshrink_meta_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root = tempRoot {
            try? FileManager.default.removeItem(at: root)
        }
    }

    func testLibraryModePreservesDateTimeOriginalAndGpsWhilePrivacyModeErasesWithCFNull() throws {
        let srcURL = tempRoot.appendingPathComponent("source_gps.jpg")
        try createJpegWithGpsAndCameraMetadata(at: srcURL)

        let libURL = tempRoot.appendingPathComponent("lib.jpg")
        XCTAssertTrue(
            MetadataHandler.rewriteImageFileWithPrivacyApplied(
                sourceURL: srcURL,
                destinationURL: libURL,
                stripPrivacyMetadata: false,
                pixelsAlreadyOriented: true
            )
        )
        let libProps = readProperties(at: libURL)
        let libExif = libProps[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let libGps = libProps[kCGImagePropertyGPSDictionary] as? [CFString: Any]
        let libTiff = libProps[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        XCTAssertEqual(libExif?[kCGImagePropertyExifDateTimeOriginal] as? String, "2025:06:15 14:30:00")
        XCTAssertNotNil(libGps?[kCGImagePropertyGPSLatitude])
        XCTAssertEqual(libTiff?[kCGImagePropertyTIFFMake] as? String, "Apple")
        XCTAssertEqual((libProps[kCGImagePropertyOrientation] as? NSNumber)?.intValue, 1)

        let privURL = tempRoot.appendingPathComponent("priv.jpg")
        XCTAssertTrue(
            MetadataHandler.rewriteImageFileWithPrivacyApplied(
                sourceURL: srcURL,
                destinationURL: privURL,
                stripPrivacyMetadata: true,
                pixelsAlreadyOriented: true
            )
        )
        let privProps = readProperties(at: privURL)
        let privTiff = privProps[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let privExif = privProps[kCGImagePropertyExifDictionary] as? [CFString: Any]
        XCTAssertFalse(dictionaryHasEntries(privProps[kCGImagePropertyGPSDictionary]))
        XCTAssertFalse(dictionaryHasEntries(privProps[kCGImagePropertyMakerAppleDictionary]))
        XCTAssertFalse(dictionaryHasEntries(privProps[kCGImagePropertyIPTCDictionary]))
        XCTAssertNil(privTiff?[kCGImagePropertyTIFFMake])
        XCTAssertNil(privTiff?[kCGImagePropertyTIFFModel])
        XCTAssertNil(privTiff?[kCGImagePropertyTIFFSoftware])
        XCTAssertNil(privExif?[kCGImagePropertyExifLensModel])
        XCTAssertEqual((privProps[kCGImagePropertyOrientation] as? NSNumber)?.intValue, 1)
        // Display P3 color profile preserved in Privacy Mode
        XCTAssertEqual(privProps[kCGImagePropertyColorModel] as? String, libProps[kCGImagePropertyColorModel] as? String)
        XCTAssertEqual(privProps[kCGImagePropertyProfileName] as? String, libProps[kCGImagePropertyProfileName] as? String)
    }

    func testHdrGainMapGuardDropsOnResizeRotationAndPrivacyStrip() throws {
        let gainSrcURL = tempRoot.appendingPathComponent("gain_src.jpg")
        try createJpegWithGpsAndCameraMetadata(at: gainSrcURL)

        let auxURL = tempRoot.appendingPathComponent("with_aux.jpg")
        guard let src = CGImageSourceCreateWithURL(gainSrcURL as CFURL, nil),
              let srcType = CGImageSourceGetType(src),
              let dest = CGImageDestinationCreateWithURL(auxURL as CFURL, srcType, 1, nil) else {
            throw NSError(domain: "Test", code: 2)
        }
        CGImageDestinationAddImageFromSource(dest, src, 0, nil)
        let auxInfo: [CFString: Any] = [
            kCGImageAuxiliaryDataInfoData: Data(repeating: 0x80, count: 16) as CFData,
            kCGImageAuxiliaryDataInfoDataDescription: [
                "Width": 4,
                "Height": 4,
                "PixelFormat": 1278226488,
                "BytesPerRow": 4,
            ] as [String: Any],
        ]
        CGImageDestinationAddAuxiliaryDataInfo(dest, kCGImageAuxiliaryDataTypeHDRGainMap, auxInfo as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        guard let auxSource = CGImageSourceCreateWithURL(auxURL as CFURL, nil) else {
            XCTFail("Unable to open aux JPEG")
            return
        }
        let sourceHasGainMap = CGImageSourceCopyAuxiliaryDataInfoAtIndex(
            auxSource,
            0,
            kCGImageAuxiliaryDataTypeHDRGainMap
        ) != nil

        // Guarded combinations MUST omit HDRGainMap even if source contained one
        let blockedCombos: [(Bool, Bool, Int, String)] = [
            (true, false, 1, "blocked_privacy.jpg"),
            (false, true, 1, "blocked_resized.jpg"),
            (false, false, 6, "blocked_rotated.jpg"),
        ]
        for (stripPrivacy, didResize, orient, name) in blockedCombos {
            let outURL = tempRoot.appendingPathComponent(name)
            guard let outDest = CGImageDestinationCreateWithURL(outURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
                XCTFail("Unable to create destination \(name)")
                continue
            }
            CGImageDestinationAddImageFromSource(outDest, auxSource, 0, nil)
            MetadataHandler.attachHdrGainMapIfEligible(
                from: auxSource,
                to: outDest,
                imageIndex: 0,
                stripPrivacyMetadata: stripPrivacy,
                didResize: didResize,
                sourceOrientation: orient
            )
            XCTAssertTrue(CGImageDestinationFinalize(outDest))
            if let verifySrc = CGImageSourceCreateWithURL(outURL as CFURL, nil) {
                XCTAssertNil(
                    CGImageSourceCopyAuxiliaryDataInfoAtIndex(verifySrc, 0, kCGImageAuxiliaryDataTypeHDRGainMap),
                    "GainMap must not be preserved for \(name)"
                )
            }
        }

        // Eligible unresized portrait library mode copies GainMap when ImageIO stored it on source
        let allowedURL = tempRoot.appendingPathComponent("allowed_gain.jpg")
        guard let allowedDest = CGImageDestinationCreateWithURL(allowedURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            XCTFail("Unable to create allowed destination")
            return
        }
        CGImageDestinationAddImageFromSource(allowedDest, auxSource, 0, nil)
        MetadataHandler.attachHdrGainMapIfEligible(
            from: auxSource,
            to: allowedDest,
            imageIndex: 0,
            stripPrivacyMetadata: false,
            didResize: false,
            sourceOrientation: 1
        )
        XCTAssertTrue(CGImageDestinationFinalize(allowedDest))
        if sourceHasGainMap, let verifyAllowed = CGImageSourceCreateWithURL(allowedURL as CFURL, nil) {
            XCTAssertNotNil(
                CGImageSourceCopyAuxiliaryDataInfoAtIndex(verifyAllowed, 0, kCGImageAuxiliaryDataTypeHDRGainMap)
            )
        }
    }

    private func createJpegWithGpsAndCameraMetadata(at url: URL) throws {
        let p3 = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        let pixels = [UInt8](repeating: 128, count: 16 * 16 * 4)
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let cgImage = CGImage(
                  width: 16,
                  height: 16,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: 16 * 4,
                  space: p3,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              ),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw NSError(domain: "Test", code: 1)
        }
        let props: [CFString: Any] = [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFMake: "Apple",
                kCGImagePropertyTIFFModel: "iPhone 15 Pro",
                kCGImagePropertyTIFFSoftware: "iOS 17.5",
                kCGImagePropertyTIFFOrientation: 6,
            ],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "2025:06:15 14:30:00",
                kCGImagePropertyExifLensModel: "iPhone 15 Pro back triple camera",
            ],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 35.6762,
                kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 139.6503,
                kCGImagePropertyGPSLongitudeRef: "E",
            ],
        ]
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func readProperties(at url: URL) -> [CFString: Any] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let dict = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return [:]
        }
        return dict
    }

    private func dictionaryHasEntries(_ value: Any?) -> Bool {
        guard let value else { return false }
        if value is NSNull { return false }
        if let dict = value as? [CFString: Any] { return !dict.isEmpty }
        if let dict = value as? [String: Any] { return !dict.isEmpty }
        if let dict = value as? NSDictionary { return dict.count > 0 }
        return true
    }
}
