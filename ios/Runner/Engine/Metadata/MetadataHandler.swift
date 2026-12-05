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

        // CGImageDestinationAddImageFromSource returns Void on current SDKs — do not `guard` it as Bool.
        CGImageDestinationAddImageFromSource(dest, source, 0, destProps as CFDictionary)
        attachHdrGainMapIfEligible(
            from: source,
            to: dest,
            imageIndex: 0,
            stripPrivacyMetadata: stripPrivacyMetadata,
            didResize: false,
            sourceOrientation: sourceOrientation(from: source, imageIndex: 0)
        )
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
        if props[kCGImagePropertyGPSDictionary] != nil { return false }
        if props[kCGImagePropertyMakerAppleDictionary] != nil { return false }
        if props[kCGImagePropertyIPTCDictionary] != nil { return false }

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
}
