import Foundation
import ImageIO
import UniformTypeIdentifiers

struct StillExtractionInspection {
    let hasEmbeddedMotionOrMultiFrame: Bool
    let isAndroidMotionPhoto: Bool
    let primaryJpegEndOffset: Int64
    let primaryImageIndex: Int
    let outputExtension: String
    let outputMimeType: String
}

/// Phase 1 file-path-based still extractor (NO `Photos` framework import inside `Engine/`).
/// Handles multi-image ImageIO containers as well as Android Motion Photo JPEGs
/// (`GCamera:MotionPhoto` / `GCamera:MicroVideoOffset` / `MotionPhoto_Data` trailers).
enum LivePhotoExtractor {
    private static let xmpPrefix = Data("http://ns.adobe.com/xap/1.0/\0".utf8)
    private static let samsungMarker = Data("MotionPhoto_Data".utf8)
    private static let mp4Ftyp = Data("ftyp".utf8)
    private static let streamBufferSize = 8192

    static func inspect(url: URL) -> StillExtractionInspection {
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0

        if let motionEnd = inspectAndroidMotionPhotoEndOffset(url: url, fileSize: fileSize) {
            return StillExtractionInspection(
                hasEmbeddedMotionOrMultiFrame: true,
                isAndroidMotionPhoto: true,
                primaryJpegEndOffset: motionEnd,
                primaryImageIndex: 0,
                outputExtension: "jpg",
                outputMimeType: "image/jpeg"
            )
        }

        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        if let source = CGImageSourceCreateWithURL(url as CFURL, options as CFDictionary) {
            let count = CGImageSourceGetCount(source)
            if count > 1 {
                let primaryIdx = CGImageSourceGetPrimaryImageIndex(source)
                let (ext, mime) = formatInfo(for: CGImageSourceGetType(source) as String?)
                return StillExtractionInspection(
                    hasEmbeddedMotionOrMultiFrame: true,
                    isAndroidMotionPhoto: false,
                    primaryJpegEndOffset: fileSize,
                    primaryImageIndex: primaryIdx,
                    outputExtension: ext,
                    outputMimeType: mime
                )
            }
        }

        return StillExtractionInspection(
            hasEmbeddedMotionOrMultiFrame: false,
            isAndroidMotionPhoto: false,
            primaryJpegEndOffset: fileSize,
            primaryImageIndex: 0,
            outputExtension: "jpg",
            outputMimeType: "image/jpeg"
        )
    }

    private static func formatInfo(for uti: String?) -> (ext: String, mime: String) {
        switch uti {
        case UTType.heic.identifier:
            return ("heic", "image/heic")
        case UTType.heif.identifier:
            return ("heif", "image/heif")
        case UTType.png.identifier:
            return ("png", "image/png")
        case UTType.tiff.identifier:
            return ("tiff", "image/tiff")
        default:
            return ("jpg", "image/jpeg")
        }
    }

    /// Extracts primary still cleanly to `destinationURL`, stripping embedded video or secondary frames.
    static func extractPrimaryStill(
        from sourceURL: URL,
        to destinationURL: URL,
        inspection: StillExtractionInspection,
        stripPrivacyMetadata: Bool
    ) -> Bool {
        guard inspection.hasEmbeddedMotionOrMultiFrame else {
            return false
        }

        return autoreleasepool {
            if inspection.isAndroidMotionPhoto {
                let extracted = extractMotionPhotoJpeg(
                    sourceURL: sourceURL,
                    destinationURL: destinationURL,
                    endOffset: inspection.primaryJpegEndOffset
                )
                guard extracted else { return false }
                if stripPrivacyMetadata {
                    // Re-write through ImageIO with kCFNull privacy stripping and keep visual orientation/color profile.
                    return MetadataHandler.rewriteImageFileWithPrivacyApplied(
                        sourceURL: destinationURL,
                        destinationURL: destinationURL,
                        stripPrivacyMetadata: true,
                        pixelsAlreadyOriented: false
                    )
                }
                return true
            }

            // Multi-frame ImageIO container: extract primary image index cleanly via CGImageSource -> CGImageDestination
            let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, sourceOptions as CFDictionary) else {
                return false
            }
            let destType = CGImageSourceGetType(source) ?? (UTType.jpeg.identifier as CFString)
            guard let destination = CGImageDestinationCreateWithURL(
                destinationURL as CFURL,
                destType,
                1,
                nil
            ) else {
                return false
            }

            let props = MetadataHandler.buildDestinationProperties(
                from: source,
                imageIndex: inspection.primaryImageIndex,
                stripPrivacyMetadata: stripPrivacyMetadata,
                pixelsAlreadyOriented: false
            )
            CGImageDestinationAddImageFromSource(
                destination,
                source,
                inspection.primaryImageIndex,
                props as CFDictionary
            )
            return CGImageDestinationFinalize(destination)
        }
    }

    static func stripMotionPhotoXmp(_ xmpText: String) -> String {
        let patterns = [
            #"\s+(?:GCamera|Camera):MotionPhoto\s*=\s*"[^"]*""#,
            #"\s+(?:GCamera|Camera):MotionPhotoVersion\s*=\s*"[^"]*""#,
            #"\s+(?:GCamera|Camera):MotionPhotoPresentationTimestampUs\s*=\s*"[^"]*""#,
            #"\s+(?:GCamera|Camera):MicroVideo\s*=\s*"[^"]*""#,
            #"\s+(?:GCamera|Camera):MicroVideoVersion\s*=\s*"[^"]*""#,
            #"\s+(?:GCamera|Camera):MicroVideoOffset\s*=\s*"[^"]*""#,
            #"\s+(?:GCamera|Camera):MicroVideoPresentationTimestampUs\s*=\s*"[^"]*""#,
            #"<(?:GCamera|Camera):MotionPhoto>.*?</(?:GCamera|Camera):MotionPhoto>"#,
            #"<(?:GCamera|Camera):MicroVideo>.*?</(?:GCamera|Camera):MicroVideo>"#,
            #"<(?:GCamera|Camera):MicroVideoOffset>.*?</(?:GCamera|Camera):MicroVideoOffset>"#,
            #"<Container:Directory\b[^>]*>.*?</Container:Directory>"#,
        ]
        var result = xmpText
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) {
                let range = NSRange(result.startIndex..<result.endIndex, in: result)
                result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "")
            }
        }
        return result
    }

    private static func inspectAndroidMotionPhotoEndOffset(url: URL, fileSize: Int64) -> Int64? {
        guard fileSize > 4, let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer { try? handle.close() }

        guard let soi = try? handle.read(upToCount: 2), soi.count == 2, soi[0] == 0xFF, soi[1] == 0xD8 else {
            return nil
        }

        var hasMotionFlag = false
        var xmpVideoLength: Int64?
        var sosOffset: Int64 = -1

        var offset: Int64 = 2
        var segmentsVisited = 0
        while offset < fileSize && segmentsVisited < 512 {
            segmentsVisited += 1
            try? handle.seek(toOffset: UInt64(offset))
            guard let byteData = try? handle.read(upToCount: 1), let first = byteData.first else { break }
            offset += 1
            if first != 0xFF { continue }

            var marker: UInt8 = 0xFF
            while marker == 0xFF {
                guard let mData = try? handle.read(upToCount: 1), let m = mData.first else {
                    marker = 0
                    break
                }
                offset += 1
                marker = m
            }
            if marker == 0 { break }
            if marker == 0xDA {
                sosOffset = offset - 2
                break
            }
            if marker == 0xD9 {
                return nil
            }
            if marker == 0x00 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7) {
                continue
            }

            guard let lenData = try? handle.read(upToCount: 2), lenData.count == 2 else { break }
            offset += 2
            let segLen = (Int(lenData[0]) << 8) | Int(lenData[1])
            if segLen < 2 { break }
            let payloadLen = segLen - 2
            if offset + Int64(payloadLen) > fileSize { break }

            if marker == 0xE1 && payloadLen >= xmpPrefix.count && payloadLen <= 512 * 1024 {
                if let payload = try? handle.read(upToCount: payloadLen),
                   payload.count == payloadLen,
                   payload.prefix(xmpPrefix.count) == xmpPrefix,
                   let xmpString = String(data: payload.dropFirst(xmpPrefix.count), encoding: .utf8) {
                    if let parsed = parseMotionXmp(xmpString) {
                        if parsed.hasFlag { hasMotionFlag = true }
                        if let vidLen = parsed.videoLength, vidLen > 0 {
                            xmpVideoLength = vidLen
                        }
                    }
                }
            }
            offset += Int64(payloadLen)
        }

        if hasMotionFlag, let videoLength = xmpVideoLength, videoLength > 0, videoLength < fileSize {
            let candidateEnd = fileSize - videoLength
            if let aligned = alignEoiBeforeTrailer(handle: handle, candidateEnd: candidateEnd, minPos: max(2, sosOffset + 2), fileSize: fileSize) {
                return aligned
            }
        }

        if sosOffset > 0 {
            return findEoiFollowedByVideoTrailer(handle: handle, sosOffset: sosOffset, fileSize: fileSize)
        }
        return nil
    }

    private static func extractMotionPhotoJpeg(sourceURL: URL, destinationURL: URL, endOffset: Int64) -> Bool {
        guard endOffset > 4,
              let handle = try? FileHandle(forReadingFrom: sourceURL),
              FileManager.default.createFile(atPath: destinationURL.path, contents: nil),
              let outHandle = try? FileHandle(forWritingTo: destinationURL) else {
            return false
        }
        defer {
            try? handle.close()
            try? outHandle.close()
        }

        do {
            guard let soi = try handle.read(upToCount: 2), soi.count == 2, soi[0] == 0xFF, soi[1] == 0xD8 else {
                return false
            }
            try outHandle.write(contentsOf: soi)

            var pos: Int64 = 2
            var segmentsVisited = 0
            while pos < endOffset && segmentsVisited < 512 {
                segmentsVisited += 1
                try handle.seek(toOffset: UInt64(pos))
                guard let byteData = try handle.read(upToCount: 1), let first = byteData.first else { break }
                pos += 1
                if first != 0xFF {
                    try outHandle.write(contentsOf: Data([first]))
                    continue
                }

                var ffCount = 1
                var marker: UInt8 = 0xFF
                while marker == 0xFF {
                    guard let mData = try handle.read(upToCount: 1), let m = mData.first else {
                        marker = 0
                        break
                    }
                    pos += 1
                    if m == 0xFF {
                        ffCount += 1
                    } else {
                        marker = m
                    }
                }
                if marker == 0 { break }

                if marker == 0xDA {
                    try outHandle.write(contentsOf: Data(repeating: 0xFF, count: ffCount))
                    try outHandle.write(contentsOf: Data([marker]))
                    try streamRange(from: handle, to: outHandle, start: pos, end: endOffset)
                    return true
                }

                if marker == 0x00 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7) || marker == 0xD9 {
                    try outHandle.write(contentsOf: Data(repeating: 0xFF, count: ffCount))
                    try outHandle.write(contentsOf: Data([marker]))
                    if marker == 0xD9 { return true }
                    continue
                }

                guard let lenData = try handle.read(upToCount: 2), lenData.count == 2 else { break }
                pos += 2
                let segLen = (Int(lenData[0]) << 8) | Int(lenData[1])
                if segLen < 2 { break }
                let payloadLen = segLen - 2
                if pos + Int64(payloadLen) > endOffset { break }

                if marker == 0xE1 && payloadLen >= xmpPrefix.count && payloadLen <= 512 * 1024 {
                    if let payload = try handle.read(upToCount: payloadLen),
                       payload.count == payloadLen {
                        if payload.prefix(xmpPrefix.count) == xmpPrefix,
                           let xmpString = String(data: payload.dropFirst(xmpPrefix.count), encoding: .utf8) {
                            let cleaned = stripMotionPhotoXmp(xmpString)
                            let cleanedBytes = Data(cleaned.utf8)
                            let newLen = 2 + xmpPrefix.count + cleanedBytes.count
                            if newLen <= 65535 {
                                try outHandle.write(contentsOf: Data([0xFF, 0xE1, UInt8((newLen >> 8) & 0xFF), UInt8(newLen & 0xFF)]))
                                try outHandle.write(contentsOf: xmpPrefix)
                                try outHandle.write(contentsOf: cleanedBytes)
                            }
                        } else {
                            try outHandle.write(contentsOf: Data([0xFF, 0xE1, lenData[0], lenData[1]]))
                            try outHandle.write(contentsOf: payload)
                        }
                        pos += Int64(payloadLen)
                        continue
                    }
                }

                try outHandle.write(contentsOf: Data([0xFF, marker, lenData[0], lenData[1]]))
                try streamRange(from: handle, to: outHandle, start: pos, end: pos + Int64(payloadLen))
                pos += Int64(payloadLen)
            }
            return true
        } catch {
            return false
        }
    }

    private static func parseMotionXmp(_ xmp: String) -> (hasFlag: Bool, videoLength: Int64?)? {
        let motionVal = regexFirstGroup(xmp, pattern: #"(?:GCamera|Camera):MotionPhoto\s*=\s*"([^"]+)""#)
            ?? regexFirstGroup(xmp, pattern: #"<(?:GCamera|Camera):MotionPhoto>([^<]+)</(?:GCamera|Camera):MotionPhoto>"#)
        let microVal = regexFirstGroup(xmp, pattern: #"(?:GCamera|Camera):MicroVideo\s*=\s*"([^"]+)""#)
            ?? regexFirstGroup(xmp, pattern: #"<(?:GCamera|Camera):MicroVideo>([^<]+)</(?:GCamera|Camera):MicroVideo>"#)
        let hasFlag = motionVal == "1" || motionVal?.lowercased() == "true" || microVal == "1" || microVal?.lowercased() == "true"
        guard hasFlag else { return nil }

        let microOffset = (regexFirstGroup(xmp, pattern: #"(?:GCamera|Camera):MicroVideoOffset\s*=\s*"(\d+)""#)
            ?? regexFirstGroup(xmp, pattern: #"<(?:GCamera|Camera):MicroVideoOffset>(\d+)</(?:GCamera|Camera):MicroVideoOffset>"#))
            .flatMap { Int64($0) }

        var containerVideoLen: Int64?
        if let itemRegex = try? NSRegularExpression(pattern: #"<Container:Item\b([^>]*)/?>|<Container:Item\b[^>]*>(.*?)</Container:Item>"#, options: [.dotMatchesLineSeparators]) {
            let range = NSRange(xmp.startIndex..<xmp.endIndex, in: xmp)
            for match in itemRegex.matches(in: xmp, range: range) {
                if let swiftRange = Range(match.range, in: xmp) {
                    let block = String(xmp[swiftRange])
                    if block.lowercased().contains("video/") {
                        let lenStr = regexFirstGroup(block, pattern: #"Item:Length\s*=\s*"(\d+)""#)
                            ?? regexFirstGroup(block, pattern: #"<Item:Length>(\d+)</Item:Length>"#)
                        if let parsed = lenStr.flatMap({ Int64($0) }) {
                            containerVideoLen = parsed
                            break
                        }
                    }
                }
            }
        }
        return (hasFlag, containerVideoLen ?? microOffset)
    }

    private static func regexFirstGroup(_ input: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        guard let match = regex.firstMatch(in: input, range: range),
              match.numberOfRanges > 1,
              let groupRange = Range(match.range(at: 1), in: input) else {
            return nil
        }
        return String(input[groupRange])
    }

    private static func alignEoiBeforeTrailer(
        handle: FileHandle,
        candidateEnd: Int64,
        minPos: Int64,
        fileSize: Int64
    ) -> Int64? {
        guard candidateEnd > minPos, candidateEnd <= fileSize else { return nil }
        let probeStart = max(minPos - 2, candidateEnd - 128)
        let probeLen = Int(candidateEnd - probeStart)
        guard probeLen >= 2 else { return nil }
        try? handle.seek(toOffset: UInt64(probeStart))
        guard let data = try? handle.read(upToCount: probeLen), data.count >= 2 else { return nil }
        let bytes = [UInt8](data)
        if bytes.count >= 2 && bytes[bytes.count - 2] == 0xFF && bytes[bytes.count - 1] == 0xD9 {
            return candidateEnd
        }
        for i in stride(from: bytes.count - 2, through: 0, by: -1) {
            if bytes[i] == 0xFF && bytes[i + 1] == 0xD9 {
                return probeStart + Int64(i + 2)
            }
        }
        return nil
    }

    private static func findEoiFollowedByVideoTrailer(handle: FileHandle, sosOffset: Int64, fileSize: Int64) -> Int64? {
        var pos = sosOffset + 2
        let chunkSize = 65536
        let overlap = 32
        while pos < fileSize {
            try? handle.seek(toOffset: UInt64(pos))
            let toRead = Int(min(Int64(chunkSize), fileSize - pos))
            guard toRead > 2, let data = try? handle.read(upToCount: toRead), data.count > 2 else { break }
            let bytes = [UInt8](data)
            for i in 0..<(bytes.count - 1) {
                if bytes[i] == 0xFF && bytes[i + 1] == 0xD9 {
                    let afterEoi = pos + Int64(i + 2)
                    if afterEoi + 8 <= fileSize && matchesVideoTrailerAt(handle: handle, offset: afterEoi) {
                        return afterEoi
                    }
                }
            }
            if pos + Int64(data.count) >= fileSize { break }
            pos += Int64(max(1, data.count - overlap))
        }
        return nil
    }

    private static func matchesVideoTrailerAt(handle: FileHandle, offset: Int64) -> Bool {
        try? handle.seek(toOffset: UInt64(offset))
        guard let probe = try? handle.read(upToCount: 32), probe.count >= 8 else { return false }
        if probe.count >= samsungMarker.count && probe.prefix(samsungMarker.count) == samsungMarker {
            return true
        }
        return probe.subdata(in: 4..<8) == mp4Ftyp
    }

    private static func streamRange(from inHandle: FileHandle, to outHandle: FileHandle, start: Int64, end: Int64) throws {
        try inHandle.seek(toOffset: UInt64(start))
        var remaining = end - start
        while remaining > 0 {
            let chunk = Int(min(Int64(streamBufferSize), remaining))
            guard let data = try inHandle.read(upToCount: chunk), !data.isEmpty else { break }
            try outHandle.write(contentsOf: data)
            remaining -= Int64(data.count)
        }
    }
}
