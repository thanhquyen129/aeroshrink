import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum EncodedImageFormatIOS {
    case heic
    case jpeg

    var utTypeIdentifier: CFString {
        switch self {
        case .heic:
            return UTType.heic.identifier as CFString
        case .jpeg:
            return UTType.jpeg.identifier as CFString
        }
    }

    var fileExtension: String {
        switch self {
        case .heic: return "heic"
        case .jpeg: return "jpg"
        }
    }

    var mimeType: String {
        switch self {
        case .heic: return "image/heic"
        case .jpeg: return "image/jpeg"
        }
    }
}

/// Zero-OOM ImageIO-backed perceptual image compressor using `CGImageSource` + `CGImageDestination`,
/// bounded 6-iteration targetSize search + 3-round downscale floor (320px), Smart Skip (<10%),
/// and `autoreleasepool` / `defer` memory & temp-file guarantees.
final class PerceptualImageCompressor {
    static let maxQualitySearchIters = 6
    static let maxDownscaleRounds = 3
    static let maxDownscalePolishIters = 4
    static let qualityFloor = 35
    static let qualityCeiling = 92
    static let minTargetDownscaleEdgePx = 320

    private let storageGuard: StorageGuard
    private let clockProvider: () -> Date
    private let fileManager: FileManager
    private let heicSupportedProvider: () -> Bool

    init(
        storageGuard: StorageGuard,
        clockProvider: @escaping () -> Date = { Date() },
        fileManager: FileManager = .default,
        heicSupportedProvider: @escaping () -> Bool = PerceptualImageCompressor.supportsHeicEncoding
    ) {
        self.storageGuard = storageGuard
        self.clockProvider = clockProvider
        self.fileManager = fileManager
        self.heicSupportedProvider = heicSupportedProvider
    }

    static func supportsHeicEncoding() -> Bool {
        let supported = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
        return supported.contains(UTType.heic.identifier)
    }

    static func shouldSmartSkip(originalSizeBytes: Int64, compressedSizeBytes: Int64) -> Bool {
        if originalSizeBytes <= 0 || compressedSizeBytes <= 0 { return false }
        if compressedSizeBytes >= originalSizeBytes { return true }
        let saved = originalSizeBytes - compressedSizeBytes
        if saved > Int64.max / 10 { return false }
        return saved * 10 < originalSizeBytes
    }

    func compress(
        request: EngineCompressionRequest,
        originalSizeBytes: Int64,
        isCancelled: () -> Bool,
        onProgress: UnitClosure
    ) -> EngineCompressionResult {
        let startedAt = clockProvider()
        var winningOutput: URL?
        var scratchURLs: [URL] = []

        defer {
            for url in scratchURLs {
                if winningOutput == nil || url.path != winningOutput?.path {
                    try? fileManager.removeItem(at: url)
                }
            }
            if winningOutput == nil {
                _ = try? storageGuard.cleanupTaskFiles(taskId: request.taskId)
            }
        }

        return autoreleasepool {
            if isCancelled() {
                return cancelledResult(request.taskId, originalSizeBytes, elapsedMs(since: startedAt))
            }

            if request.preset == .targetSize, (request.targetSizeBytes ?? 0) <= 0 {
                return failedResult(
                    taskId: request.taskId,
                    originalSizeBytes: originalSizeBytes,
                    durationMs: elapsedMs(since: startedAt),
                    errorCode: .corruptedInput,
                    errorMessage: "targetSizeBytes must be > 0 for targetSize preset."
                )
            }

            guard let targetFormat = resolveOutputFormat(request.outputFormat) else {
                return failedResult(
                    taskId: request.taskId,
                    originalSizeBytes: originalSizeBytes,
                    durationMs: elapsedMs(since: startedAt),
                    errorCode: .unsupportedCodec,
                    errorMessage: "EngineOutputFormat \(request.outputFormat) is not supported for iOS images."
                )
            }

            let sourceURL = URL(fileURLWithPath: request.inputPath)
            onProgress(0.1)

            let inspection = LivePhotoExtractor.inspect(url: sourceURL)
            var workingURL = sourceURL

            if request.preset == .extractStillOnly {
                if !inspection.hasEmbeddedMotionOrMultiFrame && !request.stripPrivacyMetadata {
                    return skippedNoGainResult(request.taskId, originalSizeBytes, elapsedMs(since: startedAt))
                }
                if inspection.hasEmbeddedMotionOrMultiFrame {
                    guard let extracted = try? storageGuard.createTempOutputFile(
                        taskId: request.taskId,
                        extension: inspection.outputExtension
                    ) else {
                        return failedResult(
                            taskId: request.taskId,
                            originalSizeBytes: originalSizeBytes,
                            durationMs: elapsedMs(since: startedAt),
                            errorCode: .unknown,
                            errorMessage: "Failed to allocate scratch file for still extraction."
                        )
                    }
                    scratchURLs.append(extracted)
                    guard LivePhotoExtractor.extractPrimaryStill(
                        from: sourceURL,
                        to: extracted,
                        inspection: inspection,
                        stripPrivacyMetadata: request.stripPrivacyMetadata
                    ) else {
                        return failedResult(
                            taskId: request.taskId,
                            originalSizeBytes: originalSizeBytes,
                            durationMs: elapsedMs(since: startedAt),
                            errorCode: .corruptedInput,
                            errorMessage: "Unable to extract primary still from media container."
                        )
                    }
                    guard validateOutputImage(at: extracted),
                          let outSize = fileSize(at: extracted) else {
                        return failedResult(
                            taskId: request.taskId,
                            originalSizeBytes: originalSizeBytes,
                            durationMs: elapsedMs(since: startedAt),
                            errorCode: .outputValidationFailed,
                            errorMessage: "Extracted still failed image header validation."
                        )
                    }
                    if PerceptualImageCompressor.shouldSmartSkip(
                        originalSizeBytes: originalSizeBytes,
                        compressedSizeBytes: outSize
                    ) {
                        if let passthrough = tryPrivacyPassthroughOnNoGain(
                            request: request,
                            originalSizeBytes: originalSizeBytes,
                            encodedURL: extracted,
                            workingSourceURL: workingURL,
                            startedAt: startedAt,
                            outputExtension: inspection.outputExtension,
                            mimeType: inspection.outputMimeType,
                            scratchURLs: &scratchURLs,
                            winningOutput: &winningOutput
                        ) {
                            return passthrough
                        }
                        return skippedNoGainResult(request.taskId, originalSizeBytes, elapsedMs(since: startedAt))
                    }
                    if isCancelled() {
                        return cancelledResult(request.taskId, originalSizeBytes, elapsedMs(since: startedAt))
                    }
                    winningOutput = extracted
                    onProgress(1.0)
                    return successResult(
                        taskId: request.taskId,
                        originalSizeBytes: originalSizeBytes,
                        compressedSizeBytes: outSize,
                        durationMs: elapsedMs(since: startedAt),
                        outputURL: extracted,
                        mimeType: inspection.outputMimeType
                    )
                }
            } else if request.mediaType == .motionPhoto && inspection.hasEmbeddedMotionOrMultiFrame {
                if let extracted = try? storageGuard.createTempOutputFile(taskId: request.taskId, extension: inspection.outputExtension),
                   LivePhotoExtractor.extractPrimaryStill(
                       from: sourceURL,
                       to: extracted,
                       inspection: inspection,
                       stripPrivacyMetadata: false
                   ) {
                    scratchURLs.append(extracted)
                    workingURL = extracted
                }
            }

            if isCancelled() {
                return cancelledResult(request.taskId, originalSizeBytes, elapsedMs(since: startedAt))
            }

            guard let dimensions = probeImageDimensions(at: workingURL) else {
                return failedResult(
                    taskId: request.taskId,
                    originalSizeBytes: originalSizeBytes,
                    durationMs: elapsedMs(since: startedAt),
                    errorCode: .corruptedInput,
                    errorMessage: "Unable to decode input image header."
                )
            }

            onProgress(0.25)

            if request.preset == .targetSize {
                let targetBytes = request.targetSizeBytes!
                if originalSizeBytes <= targetBytes && !request.stripPrivacyMetadata {
                    return skippedNoGainResult(request.taskId, originalSizeBytes, elapsedMs(since: startedAt))
                }
                let outcome = runTargetSizeSearch(
                    request: request,
                    workingURL: workingURL,
                    sourceWidth: dimensions.width,
                    sourceHeight: dimensions.height,
                    targetFormat: targetFormat,
                    targetBytes: targetBytes,
                    originalSizeBytes: originalSizeBytes,
                    startedAt: startedAt,
                    scratchURLs: &scratchURLs,
                    isCancelled: isCancelled,
                    onProgress: onProgress
                )
                winningOutput = outcome.winningURL
                return outcome.result
            }

            let (quality, maxEdge) = presetProfile(
                preset: request.preset,
                requestMaxDimension: request.maxDimensionPx
            )
            guard let destURL = try? storageGuard.createTempOutputFile(
                taskId: request.taskId,
                extension: targetFormat.fileExtension
            ) else {
                return failedResult(
                    taskId: request.taskId,
                    originalSizeBytes: originalSizeBytes,
                    durationMs: elapsedMs(since: startedAt),
                    errorCode: .unknown,
                    errorMessage: "Unable to create scratch output file."
                )
            }
            scratchURLs.append(destURL)

            if isCancelled() {
                return cancelledResult(request.taskId, originalSizeBytes, elapsedMs(since: startedAt))
            }

            let encodedOk = encodeImage(
                from: workingURL,
                to: destURL,
                sourceWidth: dimensions.width,
                sourceHeight: dimensions.height,
                targetFormat: targetFormat,
                maxLongEdgePx: maxEdge,
                qualityPercent: quality,
                stripPrivacyMetadata: request.stripPrivacyMetadata
            )
            onProgress(0.85)

            guard encodedOk,
                  validateOutputImage(at: destURL),
                  let outputSize = fileSize(at: destURL) else {
                return failedResult(
                    taskId: request.taskId,
                    originalSizeBytes: originalSizeBytes,
                    durationMs: elapsedMs(since: startedAt),
                    errorCode: .outputValidationFailed,
                    errorMessage: "Compressed iOS image output failed integrity validation."
                )
            }

            if PerceptualImageCompressor.shouldSmartSkip(
                originalSizeBytes: originalSizeBytes,
                compressedSizeBytes: outputSize
            ) {
                if let passthrough = tryPrivacyPassthroughOnNoGain(
                    request: request,
                    originalSizeBytes: originalSizeBytes,
                    encodedURL: destURL,
                    workingSourceURL: workingURL,
                    startedAt: startedAt,
                    outputExtension: targetFormat.fileExtension,
                    mimeType: targetFormat.mimeType,
                    scratchURLs: &scratchURLs,
                    winningOutput: &winningOutput
                ) {
                    onProgress(1.0)
                    return passthrough
                }
                return skippedNoGainResult(request.taskId, originalSizeBytes, elapsedMs(since: startedAt))
            }

            if isCancelled() {
                return cancelledResult(request.taskId, originalSizeBytes, elapsedMs(since: startedAt))
            }

            winningOutput = destURL
            onProgress(1.0)
            return successResult(
                taskId: request.taskId,
                originalSizeBytes: originalSizeBytes,
                compressedSizeBytes: outputSize,
                durationMs: elapsedMs(since: startedAt),
                outputURL: destURL,
                mimeType: targetFormat.mimeType
            )
        }
    }

    typealias UnitClosure = (Double) -> Void

    private func runTargetSizeSearch(
        request: EngineCompressionRequest,
        workingURL: URL,
        sourceWidth: Int,
        sourceHeight: Int,
        targetFormat: EncodedImageFormatIOS,
        targetBytes: Int64,
        originalSizeBytes: Int64,
        startedAt: Date,
        scratchURLs: inout [URL],
        isCancelled: () -> Bool,
        onProgress: UnitClosure
    ) -> (result: EngineCompressionResult, winningURL: URL?) {
        let originalLongEdge = max(sourceWidth, sourceHeight)
        let currentLongEdge: Int? = {
            if let reqMax = request.maxDimensionPx, reqMax > 0 {
                return min(Int(reqMax), originalLongEdge)
            }
            return nil
        }()
        let floorTargetBytes = (targetBytes * 85) / 100

        var bestUnderCapURL: URL?
        var bestUnderCapSize: Int64 = -1
        var lastMeasuredSize = originalSizeBytes

        var lowQ = PerceptualImageCompressor.qualityFloor
        var highQ = PerceptualImageCompressor.qualityCeiling

        for iter in 0..<PerceptualImageCompressor.maxQualitySearchIters {
            if isCancelled() {
                return (cancelledResult(request.taskId, originalSizeBytes, elapsedMs(since: startedAt)), nil)
            }
            let midQ = (lowQ + highQ) / 2
            guard let candidateURL = try? storageGuard.createTempOutputFile(
                taskId: request.taskId,
                extension: targetFormat.fileExtension
            ) else {
                break
            }
            scratchURLs.append(candidateURL)

            let encoded = autoreleasepool {
                encodeImage(
                    from: workingURL,
                    to: candidateURL,
                    sourceWidth: sourceWidth,
                    sourceHeight: sourceHeight,
                    targetFormat: targetFormat,
                    maxLongEdgePx: currentLongEdge,
                    qualityPercent: midQ,
                    stripPrivacyMetadata: request.stripPrivacyMetadata
                )
            }
            onProgress(0.30 + Double(iter + 1) * 0.08)

            guard encoded, validateOutputImage(at: candidateURL), let size = fileSize(at: candidateURL) else {
                try? fileManager.removeItem(at: candidateURL)
                break
            }
            lastMeasuredSize = size

            if size <= targetBytes {
                if size > bestUnderCapSize {
                    if let prev = bestUnderCapURL {
                        try? fileManager.removeItem(at: prev)
                    }
                    bestUnderCapURL = candidateURL
                    bestUnderCapSize = size
                } else {
                    try? fileManager.removeItem(at: candidateURL)
                }
                if size >= floorTargetBytes {
                    if isCancelled() {
                        return (cancelledResult(request.taskId, originalSizeBytes, elapsedMs(since: startedAt)), nil)
                    }
                    onProgress(1.0)
                    return (
                        successResult(
                            taskId: request.taskId,
                            originalSizeBytes: originalSizeBytes,
                            compressedSizeBytes: size,
                            durationMs: elapsedMs(since: startedAt),
                            outputURL: candidateURL,
                            mimeType: targetFormat.mimeType
                        ),
                        candidateURL
                    )
                }
                lowQ = midQ + 1
            } else {
                try? fileManager.removeItem(at: candidateURL)
                highQ = midQ - 1
            }
            if lowQ > highQ { break }
        }

        if bestUnderCapURL == nil {
            let minEdge = min(PerceptualImageCompressor.minTargetDownscaleEdgePx, originalLongEdge)
            var edge = currentLongEdge ?? originalLongEdge
            var exhaustedAtFloor = false
            for round in 0..<PerceptualImageCompressor.maxDownscaleRounds {
                if isCancelled() {
                    return (cancelledResult(request.taskId, originalSizeBytes, elapsedMs(since: startedAt)), nil)
                }
                if exhaustedAtFloor { break }

                if edge > minEdge {
                    let ratio = sqrt(Double(targetBytes) / Double(max(1, lastMeasuredSize))) * 0.90
                    let clampedRatio = min(0.85, max(0.35, ratio))
                    let nextEdge = max(minEdge, Int((Double(edge) * clampedRatio).rounded()))
                    edge = nextEdge >= edge ? max(minEdge, Int((Double(edge) * 0.75).rounded())) : nextEdge
                }

                let roundQuality = round == 0 ? 72 : (round == 1 ? 55 : PerceptualImageCompressor.qualityFloor)
                if edge <= minEdge && roundQuality <= PerceptualImageCompressor.qualityFloor {
                    exhaustedAtFloor = true
                }
                guard let candidateURL = try? storageGuard.createTempOutputFile(
                    taskId: request.taskId,
                    extension: targetFormat.fileExtension
                ) else {
                    break
                }
                scratchURLs.append(candidateURL)

                let encoded = autoreleasepool {
                    encodeImage(
                        from: workingURL,
                        to: candidateURL,
                        sourceWidth: sourceWidth,
                        sourceHeight: sourceHeight,
                        targetFormat: targetFormat,
                        maxLongEdgePx: edge,
                        qualityPercent: roundQuality,
                        stripPrivacyMetadata: request.stripPrivacyMetadata
                    )
                }
                onProgress(0.78 + Double(round + 1) * 0.06)

                guard encoded, validateOutputImage(at: candidateURL), let size = fileSize(at: candidateURL) else {
                    try? fileManager.removeItem(at: candidateURL)
                    continue
                }
                lastMeasuredSize = size

                if size <= targetBytes {
                    bestUnderCapURL = candidateURL
                    bestUnderCapSize = size
                    if size < floorTargetBytes && !isCancelled() {
                        var pLow = roundQuality + 1
                        var pHigh = PerceptualImageCompressor.qualityCeiling
                        var polishIter = 0
                        while pLow <= pHigh && polishIter < PerceptualImageCompressor.maxDownscalePolishIters && !isCancelled() {
                            polishIter += 1
                            let pMid = (pLow + pHigh) / 2
                            guard let polishURL = try? storageGuard.createTempOutputFile(
                                taskId: request.taskId,
                                extension: targetFormat.fileExtension
                            ) else {
                                break
                            }
                            scratchURLs.append(polishURL)
                            let polished = autoreleasepool {
                                encodeImage(
                                    from: workingURL,
                                    to: polishURL,
                                    sourceWidth: sourceWidth,
                                    sourceHeight: sourceHeight,
                                    targetFormat: targetFormat,
                                    maxLongEdgePx: edge,
                                    qualityPercent: pMid,
                                    stripPrivacyMetadata: request.stripPrivacyMetadata
                                )
                            }
                            guard polished,
                                  validateOutputImage(at: polishURL),
                                  let polishSize = fileSize(at: polishURL) else {
                                try? fileManager.removeItem(at: polishURL)
                                break
                            }
                            if polishSize <= targetBytes {
                                if polishSize > bestUnderCapSize {
                                    if let prev = bestUnderCapURL {
                                        try? fileManager.removeItem(at: prev)
                                    }
                                    bestUnderCapURL = polishURL
                                    bestUnderCapSize = polishSize
                                } else {
                                    try? fileManager.removeItem(at: polishURL)
                                }
                                if bestUnderCapSize >= floorTargetBytes {
                                    break
                                }
                                pLow = pMid + 1
                            } else {
                                try? fileManager.removeItem(at: polishURL)
                                pHigh = pMid - 1
                            }
                        }
                    }
                    break
                } else {
                    try? fileManager.removeItem(at: candidateURL)
                }
            }
        }

        guard let winner = bestUnderCapURL, validateOutputImage(at: winner) else {
            return (
                failedResult(
                    taskId: request.taskId,
                    originalSizeBytes: originalSizeBytes,
                    durationMs: elapsedMs(since: startedAt),
                    errorCode: .outputValidationFailed,
                    errorMessage: "Unable to fit image under targetSizeBytes=\(targetBytes) within quality/scale floor."
                ),
                nil
            )
        }

        if isCancelled() {
            return (cancelledResult(request.taskId, originalSizeBytes, elapsedMs(since: startedAt)), nil)
        }

        onProgress(1.0)
        return (
            successResult(
                taskId: request.taskId,
                originalSizeBytes: originalSizeBytes,
                compressedSizeBytes: bestUnderCapSize,
                durationMs: elapsedMs(since: startedAt),
                outputURL: winner,
                mimeType: targetFormat.mimeType
            ),
            winner
        )
    }

    private func encodeImage(
        from sourceURL: URL,
        to destinationURL: URL,
        sourceWidth: Int,
        sourceHeight: Int,
        targetFormat: EncodedImageFormatIOS,
        maxLongEdgePx: Int?,
        qualityPercent: Int,
        stripPrivacyMetadata: Bool
    ) -> Bool {
        return autoreleasepool {
            let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, sourceOptions as CFDictionary) else {
                return false
            }

            let sourceLongEdge = max(sourceWidth, sourceHeight)
            let effectiveMaxEdge: Int? = {
                guard let reqMax = maxLongEdgePx, reqMax > 0, reqMax < sourceLongEdge else {
                    return nil
                }
                return reqMax
            }()
            let didResize = effectiveMaxEdge != nil
            let srcOrientation = MetadataHandler.sourceOrientation(from: source, imageIndex: 0)

            let cgImage: CGImage?
            if let maxPx = effectiveMaxEdge {
                let thumbOptions: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxPx,
                    kCGImageSourceShouldCacheImmediately: false,
                ]
                cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary)
            } else if srcOrientation != 1 {
                // Bake orientation transform into full-res pixels cleanly when orientation != 1
                let thumbOptions: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: sourceLongEdge,
                    kCGImageSourceShouldCacheImmediately: false,
                ]
                cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary)
            } else {
                let decodeOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
                cgImage = CGImageSourceCreateImageAtIndex(source, 0, decodeOptions as CFDictionary)
            }

            guard let outputCGImage = cgImage else {
                return false
            }

            let destType = targetFormat.utTypeIdentifier
            guard let destination = CGImageDestinationCreateWithURL(
                destinationURL as CFURL,
                destType,
                1,
                nil
            ) else {
                return false
            }

            var props = MetadataHandler.buildDestinationProperties(
                from: source,
                imageIndex: 0,
                stripPrivacyMetadata: stripPrivacyMetadata,
                pixelsAlreadyOriented: true
            )
            props[kCGImageDestinationLossyCompressionQuality] = Double(max(1, min(100, qualityPercent))) / 100.0

            CGImageDestinationAddImage(destination, outputCGImage, props as CFDictionary)
            MetadataHandler.attachHdrGainMapIfEligible(
                from: source,
                to: destination,
                imageIndex: 0,
                stripPrivacyMetadata: stripPrivacyMetadata,
                didResize: didResize,
                sourceOrientation: srcOrientation
            )
            return CGImageDestinationFinalize(destination)
        }
    }

    private func probeImageDimensions(at url: URL) -> (width: Int, height: Int)? {
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              w > 0, h > 0 else {
            return nil
        }
        return (w, h)
    }

    private func validateOutputImage(at url: URL) -> Bool {
        guard let size = fileSize(at: url), size > 0 else { return false }
        return probeImageDimensions(at: url) != nil
    }

    private func fileSize(at url: URL) -> Int64? {
        guard let attrs = try? fileManager.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value else {
            return nil
        }
        return size
    }

    private func resolveOutputFormat(_ format: EngineOutputFormat) -> EncodedImageFormatIOS? {
        switch format {
        case .autoOptimal, .heic:
            return heicSupportedProvider() ? .heic : .jpeg
        case .jpeg:
            return .jpeg
        case .webp, .hevc, .h264:
            return nil
        }
    }

    private func presetProfile(preset: EngineCompressionPreset, requestMaxDimension: Int64?) -> (Int, Int?) {
        let customMax = requestMaxDimension.flatMap { $0 > 0 ? Int($0) : nil }
        switch preset {
        case .maxClarity:
            return (86, customMax)
        case .smartBalance:
            return (80, customMax.map { min($0, 2560) } ?? 2560)
        case .ultraSave:
            return (70, customMax.map { min($0, 1600) } ?? 1600)
        case .extractStillOnly:
            return (88, customMax)
        case .targetSize:
            return (80, customMax)
        }
    }

    private func elapsedMs(since startDate: Date) -> Int64 {
        return max(0, Int64(clockProvider().timeIntervalSince(startDate) * 1000))
    }

    private func tryPrivacyPassthroughOnNoGain(
        request: EngineCompressionRequest,
        originalSizeBytes: Int64,
        encodedURL: URL,
        workingSourceURL: URL,
        startedAt: Date,
        outputExtension: String,
        mimeType: String,
        scratchURLs: inout [URL],
        winningOutput: inout URL?
    ) -> EngineCompressionResult? {
        guard request.privacyPassthroughOnNoGain, request.stripPrivacyMetadata else {
            return nil
        }
        let durationMs = elapsedMs(since: startedAt)
        if MetadataHandler.isImagePrivacyStripped(at: encodedURL),
           let size = fileSize(at: encodedURL),
           size <= originalSizeBytes {
            winningOutput = encodedURL
            return successResult(
                taskId: request.taskId,
                originalSizeBytes: originalSizeBytes,
                compressedSizeBytes: size,
                durationMs: durationMs,
                outputURL: encodedURL,
                mimeType: mimeType
            )
        }

        guard let rewritten = try? storageGuard.createTempOutputFile(
            taskId: request.taskId,
            extension: outputExtension
        ) else {
            return nil
        }
        scratchURLs.append(rewritten)
        if encodedURL.path != rewritten.path {
            try? fileManager.removeItem(at: encodedURL)
        }
        guard MetadataHandler.rewriteImageFileWithPrivacyApplied(
            sourceURL: workingSourceURL,
            destinationURL: rewritten,
            stripPrivacyMetadata: true,
            pixelsAlreadyOriented: false
        ), validateOutputImage(at: rewritten), MetadataHandler.isImagePrivacyStripped(at: rewritten),
              let outSize = fileSize(at: rewritten) else {
            try? fileManager.removeItem(at: rewritten)
            scratchURLs.removeAll { $0.path == rewritten.path }
            return nil
        }
        winningOutput = rewritten
        return successResult(
            taskId: request.taskId,
            originalSizeBytes: originalSizeBytes,
            compressedSizeBytes: outSize,
            durationMs: durationMs,
            outputURL: rewritten,
            mimeType: mimeType
        )
    }

    private func successResult(
        taskId: String,
        originalSizeBytes: Int64,
        compressedSizeBytes: Int64,
        durationMs: Int64,
        outputURL: URL,
        mimeType: String
    ) -> EngineCompressionResult {
        return EngineCompressionResult(
            taskId: taskId,
            status: .success,
            originalSizeBytes: originalSizeBytes,
            compressedSizeBytes: compressedSizeBytes,
            durationMs: durationMs,
            errorCode: .none,
            outputTempPath: outputURL.path,
            outputMimeType: mimeType,
            errorMessage: nil
        )
    }

    private func skippedNoGainResult(
        _ taskId: String,
        _ originalSizeBytes: Int64,
        _ durationMs: Int64
    ) -> EngineCompressionResult {
        return EngineCompressionResult(
            taskId: taskId,
            status: .skippedNoGain,
            originalSizeBytes: originalSizeBytes,
            compressedSizeBytes: 0,
            durationMs: durationMs,
            errorCode: .none,
            outputTempPath: nil,
            outputMimeType: nil,
            errorMessage: "Savings below 10% threshold; keeping original untouched."
        )
    }

    private func cancelledResult(
        _ taskId: String,
        _ originalSizeBytes: Int64,
        _ durationMs: Int64
    ) -> EngineCompressionResult {
        return EngineCompressionResult(
            taskId: taskId,
            status: .cancelled,
            originalSizeBytes: originalSizeBytes,
            compressedSizeBytes: 0,
            durationMs: durationMs,
            errorCode: .none,
            outputTempPath: nil,
            outputMimeType: nil,
            errorMessage: "Task cancelled."
        )
    }

    private func failedResult(
        taskId: String,
        originalSizeBytes: Int64,
        durationMs: Int64,
        errorCode: EngineCompressionErrorCode,
        errorMessage: String
    ) -> EngineCompressionResult {
        return EngineCompressionResult(
            taskId: taskId,
            status: .failed,
            originalSizeBytes: originalSizeBytes,
            compressedSizeBytes: 0,
            durationMs: durationMs,
            errorCode: errorCode,
            outputTempPath: nil,
            outputMimeType: nil,
            errorMessage: errorMessage
        )
    }
}
