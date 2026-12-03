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
            // Mandatory `kCFNull` deletions so ImageIO erases all GPS / Apple MakerNote / IPTC / ExifAux / camera tags.
            outputProps[kCGImagePropertyGPSDictionary] = kCFNull
            outputProps[kCGImagePropertyMakerAppleDictionary] = kCFNull
            outputProps[kCGImagePropertyIPTCDictionary] = kCFNull
            outputProps[kCGImagePropertyExifAuxDictionary] = kCFNull
            outputProps[kCGImageProperty8BIMDictionary] = kCFNull
            outputProps[kCGImagePropertyRawDictionary] = kCFNull

            var cleanedTiff = (rawProps[kCGImagePropertyTIFFDictionary] as? [CFString: Any]) ?? [:]
            for key in tiffPrivacyKeys {
                cleanedTiff.removeValue(forKey: key)
            }
            cleanedTiff[kCGImagePropertyTIFFOrientation] = normalizedOrientation
            outputProps[kCGImagePropertyTIFFDictionary] = cleanedTiff

            if var cleanedExif = rawProps[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                for key in exifPrivacyKeys {
                    cleanedExif.removeValue(forKey: key)
                }
                if !cleanedExif.isEmpty {
                    outputProps[kCGImagePropertyExifDictionary] = cleanedExif
                } else {
                    outputProps[kCGImagePropertyExifDictionary] = kCFNull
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
            .appendingPathComponent("meta_\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: tempCopy) }

        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, sourceOptions as CFDictionary),
              let sourceType = CGImageSourceGetType(source),
              let dest = CGImageDestinationCreateWithURL(tempCopy as CFURL, sourceType, 1, nil) else {
            return false
        }

        let normalizedOrientation: Int = pixelsAlreadyOriented
            ? 1
            : sourceOrientation(from: source, imageIndex: 0)

        let targetMetadata: CGMutableImageMetadata
        var copyOptions: [CFString: Any] = [
            kCGImageDestinationMergeMetadata: false,
        ]

        if stripPrivacyMetadata {
            targetMetadata = CGImageMetadataCreateMutable()
            copyOptions[kCGImageMetadataShouldExcludeGPS] = true
            copyOptions[kCGImageMetadataShouldExcludeXMP] = true
        } else if let srcMeta = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
                  let mutableCopy = CGImageMetadataCreateMutableCopy(srcMeta) {
            targetMetadata = mutableCopy
        } else {
            targetMetadata = CGImageMetadataCreateMutable()
        }

        CGImageMetadataRegisterNamespaceForPrefix(
            targetMetadata,
            kCGImageMetadataNamespaceTIFF,
            kCGImageMetadataPrefixTIFF,
            nil
        )
        CGImageMetadataSetValueWithPath(
            targetMetadata,
            nil,
            "tiff:Orientation" as CFString,
            "\(normalizedOrientation)" as CFString
        )
        copyOptions[kCGImageDestinationMetadata] = targetMetadata

        guard CGImageDestinationCopyImageSource(dest, source, copyOptions as CFDictionary, nil) else {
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
}
