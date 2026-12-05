import Foundation
import ImageIO

/// Handles CGImageSource metadata preservation (Library Shrink mode), explicit `kCFNull`
/// privacy stripping (Share Sheet Privacy mode), visual orientation normalization, and
/// conditional HDR gain-map preservation.
enum MetadataHandler {
    private static let tiffPrivacyKeys: [CFString] = [
        kCGImagePropertyTIFFMake,
        kCGImagePropertyTIFFModel,
        kCGImagePropertyTIFFSoftware,
        kCGImagePropertyTIFFArtist,
        kCGImagePropertyTIFFCopyright,
        kCGImagePropertyTIFFHostComputer,
        kCGImagePropertyTIFFImageDescription,
    ]

    private static let exifPrivacyKeys: [CFString] = [
        kCGImagePropertyExifLensMake,
        kCGImagePropertyExifLensModel,
        kCGImagePropertyExifLensSpecification,
        kCGImagePropertyExifLensSerialNumber,
        kCGImagePropertyExifBodySerialNumber,
        kCGImagePropertyExifCameraOwnerName,
        kCGImagePropertyExifUserComment,
        kCGImagePropertyExifImageUniqueID,
        kCGImagePropertyExifMakerNote,
    ]

    static func sourceOrientation(from source: CGImageSource, imageIndex: Int = 0) -> Int {
        let props = CGImageSourceCopyPropertiesAtIndex(source, imageIndex, nil) as? [CFString: Any]
        return (props?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
    }

    static func buildDestinationProperties(
        from source: CGImageSource,
        imageIndex: Int = 0,
        stripPrivacyMetadata: Bool,
        pixelsAlreadyOriented: Bool
    ) -> [CFString: Any] {
        let rawProps = (CGImageSourceCopyPropertiesAtIndex(source, imageIndex, nil) as? [CFString: Any]) ?? [:]
        var outputProps: [CFString: Any] = [:]

        let normalizedOrientation: Int = pixelsAlreadyOriented
            ? 1
            : ((rawProps[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1)

        if stripPrivacyMetadata {
            // Privacy mode: omit GPS / MakerNote / IPTC / ExifAux entirely (do NOT write kCFNull —
            // modern ImageIO rejects CFNull dictionary values and keeps source tags).
            // Callers that must fully erase must re-encode via CGImageDestinationAddImage
            // (see rewriteImageFileWithPrivacyApplied), not AddImageFromSource merge.

            var cleanedTiff = (rawProps[kCGImagePropertyTIFFDictionary] as? [CFString: Any]) ?? [:]
            for key in tiffPrivacyKeys {
                cleanedTiff.removeValue(forKey: key)
            }
            cleanedTiff[kCGImagePropertyTIFFOrientation] = normalizedOrientation
            if !cleanedTiff.isEmpty {
                outputProps[kCGImagePropertyTIFFDictionary] = cleanedTiff
            }

            if var cleanedExif = rawProps[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                for key in exifPrivacyKeys {
                    cleanedExif.removeValue(forKey: key)
                }
                if !cleanedExif.isEmpty {
                    outputProps[kCGImagePropertyExifDictionary] = cleanedExif
                }
            }

            if let colorModel = rawProps[kCGImagePropertyColorModel] {
                outputProps[kCGImagePropertyColorModel] = colorModel
            }
            if let profileName = rawProps[kCGImagePropertyProfileName] {
                outputProps[kCGImagePropertyProfileName] = profileName
            }
            outputProps[kCGImagePropertyOrientation] = normalizedOrientation
        } else {
            for (key, value) in rawProps {
                outputProps[key] = value
            }
            outputProps[kCGImagePropertyOrientation] = normalizedOrientation
            var tiff = (outputProps[kCGImagePropertyTIFFDictionary] as? [CFString: Any]) ?? [:]
            tiff[kCGImagePropertyTIFFOrientation] = normalizedOrientation
            outputProps[kCGImagePropertyTIFFDictionary] = tiff
        }

        return outputProps
    }

    static func attachHdrGainMapIfEligible(
        from source: CGImageSource,
        to destination: CGImageDestination,
        imageIndex: Int,
        stripPrivacyMetadata: Bool,
        didResize: Bool,
        sourceOrientation: Int
    ) {
        // Only copy HDR gain map when pixels were NOT resized and orientation did NOT change.
        guard !stripPrivacyMetadata, !didResize, sourceOrientation == 1 else {
            return
        }
        if let auxData = CGImageSourceCopyAuxiliaryDataInfoAtIndex(
            source,
            imageIndex,
            kCGImageAuxiliaryDataTypeHDRGainMap
        ) {
            CGImageDestinationAddAuxiliaryDataInfo(
                destination,
                kCGImageAuxiliaryDataTypeHDRGainMap,
                auxData
            )
        }
    }

    static func rewriteImageFileWithPrivacyApplied(
        sourceURL: URL,
        destinationURL: URL,
        stripPrivacyMetadata: Bool,
        pixelsAlreadyOriented: Bool
    ) -> Bool {
        let tempCopy = sourceURL.deletingLastPathComponent()
            .appendingPathComponent("meta_\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: tempCopy) }

        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, sourceOptions as CFDictionary),
              let sourceType = CGImageSourceGetType(source),
              let dest = CGImageDestinationCreateWithURL(tempCopy as CFURL, sourceType, 1, nil) else {
            return false
        }

        let destProps = buildDestinationProperties(
            from: source,
            imageIndex: 0,
            stripPrivacyMetadata: stripPrivacyMetadata,
            pixelsAlreadyOriented: pixelsAlreadyOriented
        )

        if stripPrivacyMetadata {
            // Re-encode pixels so destination metadata cannot merge leftover GPS/camera tags
            // from the source container (AddImageFromSource merge is not privacy-safe).
            let decodeOptions: [CFString: Any] = [
                kCGImageSourceShouldCache: false,
                kCGImageSourceShouldAllowFloat: true,
            ]
            guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, decodeOptions as CFDictionary) else {
                return false
            }
            CGImageDestinationAddImage(dest, cgImage, destProps as CFDictionary)
        } else {
            // Library mode: copy container + metadata via AddImageFromSource (Void on current SDKs).
            CGImageDestinationAddImageFromSource(dest, source, 0, destProps as CFDictionary)
            attachHdrGainMapIfEligible(
                from: source,
                to: dest,
                imageIndex: 0,
                stripPrivacyMetadata: stripPrivacyMetadata,
                didResize: false,
                sourceOrientation: sourceOrientation(from: source, imageIndex: 0)
            )
        }
        guard CGImageDestinationFinalize(dest) else {
            return false
        }

        do {
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.moveItem(at: tempCopy, to: destinationURL)
            return true
        } catch {
            return false
        }
    }

    static func isImagePrivacyStripped(at url: URL) -> Bool {
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return false
        }
        if dictionaryHasEntries(props[kCGImagePropertyGPSDictionary]) { return false }
        // MakerApple / IPTC may be synthesized by ImageIO after Display P3 re-encode.
        // Fail only when IPTC carries identifiable contact/location/caption payload.
        // Camera identity is enforced via TIFF Make/Model + Exif lens/serial below.
        if iptcHasIdentifiablePayload(props[kCGImagePropertyIPTCDictionary]) { return false }

        if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            if tiff[kCGImagePropertyTIFFMake] != nil { return false }
            if tiff[kCGImagePropertyTIFFModel] != nil { return false }
            if tiff[kCGImagePropertyTIFFSoftware] != nil { return false }
        }
        if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            if exif[kCGImagePropertyExifLensModel] != nil { return false }
            if exif[kCGImagePropertyExifBodySerialNumber] != nil { return false }
        }
        return true
    }

    /// ImageIO sometimes materializes empty privacy containers (`{}`) after re-encode; treat those as stripped.
    /// Uses CFDictionary APIs because ImageIO property bags often fail Swift `[CFString: Any]` bridging.
    static func dictionaryHasEntries(_ value: Any?) -> Bool {
        guard let value else { return false }
        if value is NSNull { return false }
        let cfValue = value as CFTypeRef
        guard CFGetTypeID(cfValue) == CFDictionaryGetTypeID() else {
            return true
        }
        return CFDictionaryGetCount(unsafeBitCast(cfValue, to: CFDictionary.self)) > 0
    }

    private static func iptcHasIdentifiablePayload(_ value: Any?) -> Bool {
        guard dictionaryHasEntries(value), let dict = value as? NSDictionary else {
            return false
        }
        let sensitive: [CFString] = [
            kCGImagePropertyIPTCKeywords,
            kCGImagePropertyIPTCCaptionAbstract,
            kCGImagePropertyIPTCByline,
            kCGImagePropertyIPTCBylineTitle,
            kCGImagePropertyIPTCWriterEditor,
            kCGImagePropertyIPTCHeadline,
            kCGImagePropertyIPTCCredit,
            kCGImagePropertyIPTCSource,
            kCGImagePropertyIPTCContact,
            kCGImagePropertyIPTCCity,
            kCGImagePropertyIPTCSubLocation,
            kCGImagePropertyIPTCProvinceState,
            kCGImagePropertyIPTCCountryPrimaryLocationName,
            kCGImagePropertyIPTCCountryPrimaryLocationCode,
        ]
        for key in sensitive {
            if dict[key] != nil { return true }
        }
        return false
    }
}
