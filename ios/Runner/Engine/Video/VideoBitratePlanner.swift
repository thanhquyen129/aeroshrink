import AVFoundation
import CoreGraphics
import Foundation

enum EncodedVideoCodecIOS: Equatable {
    case hevc
    case h264

    var avCodecType: AVVideoCodecType {
        switch self {
        case .hevc:
            return .hevc
        case .h264:
            return .h264
        }
    }

    var mimeType: String {
        return "video/mp4"
    }

    var fileExtension: String {
        return "mp4"
    }
}

struct VideoSourceDescriptor: Equatable {
    let naturalSize: CGSize
    let preferredTransform: CGAffineTransform
    let durationSeconds: Double
    let nominalFrameRate: Double
    let sourceVideoBitrateBps: Int64
    let hasAudio: Bool
    let originalSizeBytes: Int64
}

struct VideoEncodingPlan: Equatable {
    let codec: EncodedVideoCodecIOS
    let sourceDisplayWidth: CGFloat
    let sourceDisplayHeight: CGFloat
    let targetDisplayWidth: Int
    let targetDisplayHeight: Int
    let dstEncodedWidth: Int
    let dstEncodedHeight: Int
    let normalizedPreferredTransform: CGAffineTransform
    let normalizedSourceTransform: CGAffineTransform
    let sourceFps: Double
    let effectiveFps: Double
    let shouldDropFrames: Bool
    let videoBitrateBps: Int64
    let audioBitrateBps: Int64
    let includeAudio: Bool

    var bitsPerPixel: Double {
        let denom = Double(targetDisplayWidth * targetDisplayHeight) * max(1.0, effectiveFps)
        guard denom > 0 else { return 0 }
        return Double(videoBitrateBps) / denom
    }
}

enum VideoPlanOutcome: Equatable {
    case ready(VideoEncodingPlan)
    case skippedNoGain(String)
    case failed(EngineCompressionErrorCode, String)
}

/// Deterministic bitrate, resolution, frame-rate, and transform-normalization planner
/// mirroring the cross-platform AeroShrink video compression math.
enum VideoBitratePlanner {
    static let targetSizeContainerMargin = 0.92
    static let minViableVideoBitrateBps: Int64 = 64_000
    static let bppVisualFloor = 0.05
    static let highFpsBppThreshold = 0.08
    static let frameDropToleranceFps = 3.0
    static let hevcCodecMultiplier = 1.0
    static let h264CodecMultiplier = 1.55
    static let downscaleShortSideTiers: [Int] = [1440, 1080, 720, 540, 480, 360]

    static func plan(
        request: EngineCompressionRequest,
        source: VideoSourceDescriptor,
        supportsHardwareHevc: Bool,
        supportsHardwareH264: Bool = true
    ) -> VideoPlanOutcome {
        guard request.mediaType == .video else {
            return .failed(.unsupportedCodec, "VideoBitratePlanner requires EngineMediaType.video.")
        }

        if request.preset == .extractStillOnly {
            return .failed(.unsupportedCodec, "Preset extractStillOnly is not supported for EngineMediaType.video.")
        }

        let codec: EncodedVideoCodecIOS
        switch request.outputFormat {
        case .autoOptimal:
            if supportsHardwareHevc {
                codec = .hevc
            } else if supportsHardwareH264 {
                codec = .h264
            } else {
                return .failed(.unsupportedCodec, "No hardware video encoder (HEVC/H.264) is available on this device.")
            }
        case .hevc:
            guard supportsHardwareHevc else {
                return .failed(.unsupportedCodec, "Explicit EngineOutputFormat.hevc requested, but hardware HEVC encoding is unsupported.")
            }
            codec = .hevc
        case .h264:
            guard supportsHardwareH264 else {
                return .failed(.unsupportedCodec, "Hardware H.264 encoding is unsupported on this device.")
            }
            codec = .h264
        case .heic, .webp, .jpeg:
            return .failed(.unsupportedCodec, "Image EngineOutputFormat \(request.outputFormat) is invalid for EngineMediaType.video.")
        }

        guard source.naturalSize.width.isFinite,
              source.naturalSize.height.isFinite,
              source.naturalSize.width > 0,
              source.naturalSize.height > 0 else {
            return .failed(.corruptedInput, "Video track naturalSize is invalid: \(source.naturalSize).")
        }

        guard source.durationSeconds.isFinite, source.durationSeconds > 0 else {
            return .failed(.corruptedInput, "Video duration must be finite and > 0s.")
        }

        guard source.originalSizeBytes > 0 else {
            return .failed(.corruptedInput, "Original video file size must be > 0 bytes.")
        }

        let transformedSize = source.naturalSize.applying(source.preferredTransform)
        let srcDisplayW = max(2.0, abs(transformedSize.width))
        let srcDisplayH = max(2.0, abs(transformedSize.height))
        let isQuarterTurnSwap = isAxesSwapped(source.preferredTransform)

        let cleanSourceFps: Double = {
            if source.nominalFrameRate.isFinite && source.nominalFrameRate > 0.0 {
                return min(240.0, max(1.0, source.nominalFrameRate))
            }
            return 30.0
        }()

        let customMaxLongSide: Int? = {
            if let reqMax = request.maxDimensionPx, reqMax > 0 {
                return Int(min(Int64(Int.max), reqMax))
            }
            return nil
        }()

        let includeAudio = source.hasAudio && !request.muteAudio
        let normalizedSrcTransform = normalizeTransform(
            source.preferredTransform,
            width: source.naturalSize.width,
            height: source.naturalSize.height
        )

        if request.preset == .targetSize {
            return planTargetSize(
                request: request,
                source: source,
                codec: codec,
                srcDisplayW: srcDisplayW,
                srcDisplayH: srcDisplayH,
                isQuarterTurnSwap: isQuarterTurnSwap,
                cleanSourceFps: cleanSourceFps,
                customMaxLongSide: customMaxLongSide,
                includeAudio: includeAudio,
                normalizedSrcTransform: normalizedSrcTransform
            )
        }

        let maxShortSide: Int?
        let effectiveFps: Double
        let bppFactor: Double
        let hevcCapRatio: Double
        let h264CapRatio: Double
        let floorBpp: Double
        let audioBps: Int64

        switch request.preset {
        case .maxClarity:
            maxShortSide = nil
            effectiveFps = cleanSourceFps
            bppFactor = 0.085
            hevcCapRatio = 0.60
            h264CapRatio = 0.80
            floorBpp = 0.05
            audioBps = includeAudio ? 128_000 : 0
        case .smartBalance:
            maxShortSide = 1080
            effectiveFps = min(cleanSourceFps, 30.0)
            bppFactor = 0.068
            hevcCapRatio = 0.55
            h264CapRatio = 0.72
            floorBpp = 0.05
            audioBps = includeAudio ? 128_000 : 0
        case .ultraSave:
            maxShortSide = 720
            effectiveFps = min(cleanSourceFps, 30.0)
            bppFactor = 0.052
            hevcCapRatio = 0.45
            h264CapRatio = 0.60
            floorBpp = 0.045
            audioBps = includeAudio ? 96_000 : 0
        case .targetSize, .extractStillOnly:
            return .failed(.unsupportedCodec, "Unexpected preset state.")
        }

        let (targetDisplayW, targetDisplayH) = scaleDisplayDimensions(
            srcDisplayW: srcDisplayW,
            srcDisplayH: srcDisplayH,
            maxShortSide: maxShortSide,
            maxLongSide: customMaxLongSide
        )
        let dstEncodedW = isQuarterTurnSwap ? targetDisplayH : targetDisplayW
        let dstEncodedH = isQuarterTurnSwap ? targetDisplayW : targetDisplayH
        let normalizedDstTransform = normalizeTransform(
            source.preferredTransform,
            encodedWidth: dstEncodedW,
            encodedHeight: dstEncodedH
        )

        let codecMultiplier = (codec == .hevc) ? hevcCodecMultiplier : h264CodecMultiplier
        let effectiveMotionFps = motionFps(for: effectiveFps)
        let pixels = Double(targetDisplayW * targetDisplayH)

        var computedVideoBps = pixels * effectiveMotionFps * bppFactor * codecMultiplier
        if source.sourceVideoBitrateBps > 0 {
            let capRatio = (codec == .hevc) ? hevcCapRatio : h264CapRatio
            computedVideoBps = min(computedVideoBps, Double(source.sourceVideoBitrateBps) * capRatio)
        }
        let minFloorBps = pixels * effectiveMotionFps * floorBpp
        computedVideoBps = max(computedVideoBps, minFloorBps)
        let finalVideoBps = max(minViableVideoBitrateBps, Int64(computedVideoBps.rounded()))
        let shouldDrop = cleanSourceFps > effectiveFps + frameDropToleranceFps

        return .ready(
            VideoEncodingPlan(
                codec: codec,
                sourceDisplayWidth: srcDisplayW,
                sourceDisplayHeight: srcDisplayH,
                targetDisplayWidth: targetDisplayW,
                targetDisplayHeight: targetDisplayH,
                dstEncodedWidth: dstEncodedW,
                dstEncodedHeight: dstEncodedH,
                normalizedPreferredTransform: normalizedDstTransform,
                normalizedSourceTransform: normalizedSrcTransform,
                sourceFps: cleanSourceFps,
                effectiveFps: effectiveFps,
                shouldDropFrames: shouldDrop,
                videoBitrateBps: finalVideoBps,
                audioBitrateBps: audioBps,
                includeAudio: includeAudio
            )
        )
    }

    /// Re-plans Pass 2 when hardware VBR overshoots `targetSizeBytes` on Pass 1,
    /// scaling down `videoBitrateBps` proportionally and re-applying the `0.05 BPP` resolution ladder.
    static func replanPass2ForOvershoot(
        previousPlan: VideoEncodingPlan,
        request: EngineCompressionRequest,
        source: VideoSourceDescriptor,
        pass1Bytes: Int64,
        targetSizeBytes: Int64
    ) -> VideoPlanOutcome {
        guard pass1Bytes > 0, targetSizeBytes > 0 else {
            return .failed(.outputValidationFailed, "Invalid Pass-1 byte count during targetSize overshoot retry.")
        }

        let ratio = min(0.90, (Double(targetSizeBytes) * targetSizeContainerMargin) / Double(pass1Bytes))
        let adjustedVideoBps = Int64((Double(previousPlan.videoBitrateBps) * ratio).rounded())
        guard adjustedVideoBps >= minViableVideoBitrateBps else {
            return .failed(
                .outputValidationFailed,
                "Target size \(targetSizeBytes) bytes is below minimum viable video bitrate (\(minViableVideoBitrateBps) bps) on Pass 2."
            )
        }

        let customMaxLongSide: Int? = {
            if let reqMax = request.maxDimensionPx, reqMax > 0 {
                return Int(min(Int64(Int.max), reqMax))
            }
            return nil
        }()

        let isQuarterTurnSwap = isAxesSwapped(source.preferredTransform)
        return buildLadderPlan(
            codec: previousPlan.codec,
            preferredTransform: source.preferredTransform,
            srcDisplayW: previousPlan.sourceDisplayWidth,
            srcDisplayH: previousPlan.sourceDisplayHeight,
            isQuarterTurnSwap: isQuarterTurnSwap,
            cleanSourceFps: previousPlan.sourceFps,
            customMaxLongSide: customMaxLongSide,
            videoBps: adjustedVideoBps,
            audioBps: previousPlan.audioBitrateBps,
            includeAudio: previousPlan.includeAudio,
            normalizedSrcTransform: previousPlan.normalizedSourceTransform
        )
    }

    /// Re-anchors the translation components `(tx, ty)` of `preferredTransform` so the rotated
    /// encoded buffer `(0..encodedWidth, 0..encodedHeight)` sits flush at origin `(0, 0)`.
    static func normalizeTransform(
        _ transform: CGAffineTransform,
        encodedWidth: Int,
        encodedHeight: Int
    ) -> CGAffineTransform {
        return normalizeTransform(
            transform,
            width: CGFloat(encodedWidth),
            height: CGFloat(encodedHeight)
        )
    }

    static func normalizeTransform(
        _ transform: CGAffineTransform,
        width: CGFloat,
        height: CGFloat
    ) -> CGAffineTransform {
        let rotOnly = CGAffineTransform(
            a: transform.a,
            b: transform.b,
            c: transform.c,
            d: transform.d,
            tx: 0,
            ty: 0
        )
        let rect = CGRect(origin: .zero, size: CGSize(width: width, height: height)).applying(rotOnly)
        let rawTx = -rect.minX
        let rawTy = -rect.minY
        let cleanTx: CGFloat = abs(rawTx) < 1e-9 ? 0.0 : rawTx
        let cleanTy: CGFloat = abs(rawTy) < 1e-9 ? 0.0 : rawTy
        return CGAffineTransform(
            a: transform.a,
            b: transform.b,
            c: transform.c,
            d: transform.d,
            tx: cleanTx,
            ty: cleanTy
        )
    }

    static func motionFps(for effectiveFps: Double) -> Double {
        if effectiveFps <= 30.0 {
            return effectiveFps
        }
        return 30.0 + (effectiveFps - 30.0) * 0.60
    }

    static func alignEven(_ value: Double) -> Int {
        return max(2, Int((value / 2.0).rounded()) * 2)
    }

    // MARK: - Private Helpers

    private static func planTargetSize(
        request: EngineCompressionRequest,
        source: VideoSourceDescriptor,
        codec: EncodedVideoCodecIOS,
        srcDisplayW: CGFloat,
        srcDisplayH: CGFloat,
        isQuarterTurnSwap: Bool,
        cleanSourceFps: Double,
        customMaxLongSide: Int?,
        includeAudio: Bool,
        normalizedSrcTransform: CGAffineTransform
    ) -> VideoPlanOutcome {
        guard let targetBytes = request.targetSizeBytes, targetBytes > 0 else {
            return .failed(.corruptedInput, "targetSizeBytes must be > 0 for EngineCompressionPreset.targetSize.")
        }

        if source.originalSizeBytes <= targetBytes &&
            !request.stripPrivacyMetadata &&
            !(request.muteAudio && source.hasAudio) {
            return .skippedNoGain("Original video (\(source.originalSizeBytes) B) is already within targetSizeBytes (\(targetBytes) B).")
        }

        let totalBudgetBps = Int64((Double(targetBytes) * 8.0 * targetSizeContainerMargin) / source.durationSeconds)

        let audioBps: Int64
        if !includeAudio {
            audioBps = 0
        } else if totalBudgetBps >= 800_000 {
            audioBps = 128_000
        } else if totalBudgetBps >= 400_000 {
            audioBps = 96_000
        } else if totalBudgetBps >= 200_000 {
            audioBps = 64_000
        } else {
            audioBps = max(0, min(48_000, totalBudgetBps / 4))
        }

        let videoBps = totalBudgetBps - audioBps
        guard videoBps >= minViableVideoBitrateBps else {
            return .failed(
                .outputValidationFailed,
                "Target size \(targetBytes) bytes for \(String(format: "%.1f", source.durationSeconds))s video yields unsustainable video bitrate (\(videoBps) bps < \(minViableVideoBitrateBps) bps)."
            )
        }

        return buildLadderPlan(
            codec: codec,
            preferredTransform: source.preferredTransform,
            srcDisplayW: srcDisplayW,
            srcDisplayH: srcDisplayH,
            isQuarterTurnSwap: isQuarterTurnSwap,
            cleanSourceFps: cleanSourceFps,
            customMaxLongSide: customMaxLongSide,
            videoBps: videoBps,
            audioBps: audioBps,
            includeAudio: includeAudio,
            normalizedSrcTransform: normalizedSrcTransform
        )
    }

    private static func buildLadderPlan(
        codec: EncodedVideoCodecIOS,
        preferredTransform: CGAffineTransform,
        srcDisplayW: CGFloat,
        srcDisplayH: CGFloat,
        isQuarterTurnSwap: Bool,
        cleanSourceFps: Double,
        customMaxLongSide: Int?,
        videoBps: Int64,
        audioBps: Int64,
        includeAudio: Bool,
        normalizedSrcTransform: CGAffineTransform
    ) -> VideoPlanOutcome {
        let (baseW, baseH) = scaleDisplayDimensions(
            srcDisplayW: srcDisplayW,
            srcDisplayH: srcDisplayH,
            maxShortSide: nil,
            maxLongSide: customMaxLongSide
        )

        var effectiveFps = cleanSourceFps
        let bppAtSource = Double(videoBps) / (Double(baseW * baseH) * max(1.0, effectiveFps))
        if cleanSourceFps > 30.0 && bppAtSource < highFpsBppThreshold {
            effectiveFps = 30.0
        }

        let baseShortSide = min(baseW, baseH)
        var candidateShortSides: [Int] = [baseShortSide]
        for tier in downscaleShortSideTiers where tier < baseShortSide {
            candidateShortSides.append(tier)
        }

        var chosenDisplayW = baseW
        var chosenDisplayH = baseH
        for (idx, shortCap) in candidateShortSides.enumerated() {
            let (candW, candH) = scaleDisplayDimensions(
                srcDisplayW: srcDisplayW,
                srcDisplayH: srcDisplayH,
                maxShortSide: shortCap,
                maxLongSide: customMaxLongSide
            )
            let bpp = Double(videoBps) / (Double(candW * candH) * max(1.0, effectiveFps))
            chosenDisplayW = candW
            chosenDisplayH = candH
            if bpp >= bppVisualFloor || idx == candidateShortSides.count - 1 {
                break
            }
        }

        let dstEncodedW = isQuarterTurnSwap ? chosenDisplayH : chosenDisplayW
        let dstEncodedH = isQuarterTurnSwap ? chosenDisplayW : chosenDisplayH
        let normalizedDstTransform = normalizeTransform(
            preferredTransform,
            encodedWidth: dstEncodedW,
            encodedHeight: dstEncodedH
        )
        let shouldDrop = cleanSourceFps > effectiveFps + frameDropToleranceFps

        return .ready(
            VideoEncodingPlan(
                codec: codec,
                sourceDisplayWidth: srcDisplayW,
                sourceDisplayHeight: srcDisplayH,
                targetDisplayWidth: chosenDisplayW,
                targetDisplayHeight: chosenDisplayH,
                dstEncodedWidth: dstEncodedW,
                dstEncodedHeight: dstEncodedH,
                normalizedPreferredTransform: normalizedDstTransform,
                normalizedSourceTransform: normalizedSrcTransform,
                sourceFps: cleanSourceFps,
                effectiveFps: effectiveFps,
                shouldDropFrames: shouldDrop,
                videoBitrateBps: videoBps,
                audioBitrateBps: audioBps,
                includeAudio: includeAudio
            )
        )
    }

    private static func scaleDisplayDimensions(
        srcDisplayW: CGFloat,
        srcDisplayH: CGFloat,
        maxShortSide: Int?,
        maxLongSide: Int?
    ) -> (width: Int, height: Int) {
        let srcShort = Double(min(srcDisplayW, srcDisplayH))
        let srcLong = Double(max(srcDisplayW, srcDisplayH))

        var scale = 1.0
        if let shortCap = maxShortSide, shortCap > 0, Double(shortCap) < srcShort {
            scale = min(scale, Double(shortCap) / srcShort)
        }
        if let longCap = maxLongSide, longCap > 0, Double(longCap) < srcLong {
            scale = min(scale, Double(longCap) / srcLong)
        }

        let srcEvenW = alignEven(Double(srcDisplayW))
        let srcEvenH = alignEven(Double(srcDisplayH))
        var outW = min(srcEvenW, alignEven(Double(srcDisplayW) * scale))
        var outH = min(srcEvenH, alignEven(Double(srcDisplayH) * scale))

        if let longCap = maxLongSide, longCap >= 2 {
            let evenLongCap = (longCap / 2) * 2
            if outW >= outH {
                outW = max(2, min(outW, evenLongCap))
            } else {
                outH = max(2, min(outH, evenLongCap))
            }
        }
        if let shortCap = maxShortSide, shortCap >= 2 {
            let evenShortCap = (shortCap / 2) * 2
            if outW <= outH {
                outW = max(2, min(outW, evenShortCap))
            } else {
                outH = max(2, min(outH, evenShortCap))
            }
        }

        return (outW, outH)
    }

    private static func isAxesSwapped(_ transform: CGAffineTransform) -> Bool {
        return abs(transform.b * transform.c) > abs(transform.a * transform.d)
    }
}
