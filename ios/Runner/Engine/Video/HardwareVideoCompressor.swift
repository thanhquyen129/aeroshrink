import AudioToolbox
import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Hardware-accelerated iOS video compression engine powered by `AVAssetReader` + `AVAssetWriter` (`VideoToolbox`).
///
/// Enforces:
/// - Dedicated serial dispatch queues with natural hardware backpressure (`requestMediaDataWhenReady`)
///   and `autoreleasepool` per sample iteration (`< 90 MB` Share-Extension-safe streaming discipline).
/// - Synchronous pre-read `startSession(atSourceTime:)` synchronization eliminating A/V race conditions.
/// - Path A (direct `AVAssetReaderTrackOutput` preserving SDR / Display P3 / 10-bit HDR HEVC Main10) and
///   Path B (`AVAssetReaderVideoCompositionOutput` tone-mapping 10-bit HDR -> 8-bit Rec.709 SDR without double-rotation).
/// - Drift-free PTS-gated VFR frame dropping (`> targetFps + 3.0`) preserving untouched presentation timestamps.
/// - Safe AAC audio channel (`1..2`) and sample-rate (`44.1 / 48 kHz`) clamping.
/// - Library metadata preservation (`creationDate`, ISO 6709 `location`, `make`, `model`) vs. 100% Privacy Stripper.
/// - Throttled monotonic progress (`~8 Hz`), instant cancellation, Pass-2 `targetSize` overshoot guard,
///   post-encode container/duration validation (`<= 0.5s` delta), and `< 10%` Smart Skip.
final class HardwareVideoCompressor: @unchecked Sendable {
    static let progressMinIntervalSeconds: TimeInterval = 0.125
    static let thermalCheckIntervalSeconds: TimeInterval = 0.50
    static let durationValidationToleranceSeconds: Double = 0.50
    static let shortClipSeconds: Double = 25.0

    /// Track duration wins over the container clock. Short clips may use 2%.
    static func durationToleranceSeconds(sourceSeconds: Double) -> Double {
        if sourceSeconds > 0, sourceSeconds < shortClipSeconds {
            return max(durationValidationToleranceSeconds, sourceSeconds * 0.02)
        }
        return durationValidationToleranceSeconds
    }

    /// Prefer a positive video-track duration. Container duration is only a fallback.
    static func preferredDurationSeconds(trackSeconds: Double, containerSeconds: Double) -> Double {
        if trackSeconds.isFinite, trackSeconds > 0 {
            return trackSeconds
        }
        if containerSeconds.isFinite, containerSeconds > 0 {
            return containerSeconds
        }
        return 0
    }

    static func durationDriftMessage(outputSeconds: Double, sourceSeconds: Double) -> String? {
        guard sourceSeconds.isFinite, sourceSeconds > 0, outputSeconds.isFinite, outputSeconds > 0 else {
            return "Encoded duration could not be compared because a video track duration is missing."
        }
        let drift = abs(outputSeconds - sourceSeconds)
        let limit = durationToleranceSeconds(sourceSeconds: sourceSeconds)
        if drift > limit {
            return String(
                format: "Output video duration (%.3fs) drifted by %.3fs from source track (%.3fs), exceeding ±%.3fs.",
                outputSeconds,
                drift,
                sourceSeconds,
                limit
            )
        }
        return nil
    }
    static let vfrDropJitterToleranceSeconds: Double = 0.0015

    private let storageGuard: StorageGuard
    private let thermalLevelProvider: () -> EngineDeviceThermalLevel
    private let clockProvider: () -> Date
    private let uptimeProvider: () -> TimeInterval
    private let fileManager: FileManager
    private let hevcSupportedProvider: () -> Bool
    private let hevcMain10SupportedProvider: () -> Bool

    private let sessionsLock = NSLock()
    private var activeSessions: [String: TranscodeSessionCoordinator] = [:]

    init(
        storageGuard: StorageGuard,
        thermalLevelProvider: @escaping () -> EngineDeviceThermalLevel = {
            ThermalMonitor.mapThermalState(ProcessInfo.processInfo.thermalState)
        },
        clockProvider: @escaping () -> Date = { Date() },
        uptimeProvider: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        fileManager: FileManager = .default,
        hevcSupportedProvider: @escaping () -> Bool = HardwareVideoCompressor.supportsHardwareHevcEncoding,
        hevcMain10SupportedProvider: @escaping () -> Bool = HardwareVideoCompressor.supportsHardwareHevcMain10Encoding
    ) {
        self.storageGuard = storageGuard
        self.thermalLevelProvider = thermalLevelProvider
        self.clockProvider = clockProvider
        self.uptimeProvider = uptimeProvider
        self.fileManager = fileManager
        self.hevcSupportedProvider = hevcSupportedProvider
        self.hevcMain10SupportedProvider = hevcMain10SupportedProvider
    }

    static func supportsHardwareHevcEncoding() -> Bool {
        let presets = AVAssetExportSession.allExportPresets()
        let exportSupportsHevc = presets.contains(AVAssetExportPresetHEVCHighestQuality) ||
            presets.contains(AVAssetExportPresetHEVC1920x1080)
        return exportSupportsHevc && VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
    }

    static func supportsHardwareHevcMain10Encoding() -> Bool {
        return supportsHardwareHevcEncoding()
    }

    static func shouldSmartSkip(
        originalSizeBytes: Int64,
        compressedSizeBytes: Int64,
        preset: EngineCompressionPreset,
        muteAudio: Bool,
        sourceHasAudio: Bool
    ) -> Bool {
        if preset == .targetSize {
            return false
        }
        if muteAudio && sourceHasAudio && compressedSizeBytes > 0 && compressedSizeBytes <= originalSizeBytes {
            return false
        }
        if originalSizeBytes <= 0 || compressedSizeBytes <= 0 {
            return false
        }
        if compressedSizeBytes >= originalSizeBytes {
            return true
        }
        let savedBytes = originalSizeBytes - compressedSizeBytes
        if savedBytes > Int64.max / 10 {
            return false
        }
        return savedBytes * 10 < originalSizeBytes
    }

    static func isOutputPrivacyStripped(at url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        let metadata: [AVMetadataItem]
        if #available(iOS 16.0, *) {
            metadata = (try? await asset.load(.metadata)) ?? asset.metadata
        } else {
            metadata = asset.metadata
        }
        for item in metadata {
            guard let key = item.commonKey?.rawValue ?? item.identifier?.rawValue else { continue }
            let lower = key.lowercased()
            if lower.contains("location") { return false }
            if lower == "model" || lower == "make" || lower.contains("cameramodel") { return false }
        }
        if let iso = metadata.first(where: {
            ($0.key as? String)?.lowercased().contains("location") == true
                || $0.identifier?.rawValue.lowercased().contains("location") == true
        }) {
            if iso.stringValue?.isEmpty == false { return false }
        }
        return true
    }

    /// Clamps AAC writer inputs to Core Audio–safe channel counts (`1..2`) and sample rates (`44100` / `48000`).
    /// When `targetAudioBitrateBps < 64_000`, multi-channel sources are forced to mono so AAC-LC accepts the budget.
    static func clampAacAudioParameters(
        rawChannels: Int,
        rawSampleRate: Double,
        targetAudioBitrateBps: Int64
    ) -> (channels: Int, sampleRate: Double) {
        var channels = 2
        if rawChannels > 0 {
            channels = min(2, max(1, rawChannels))
        }

        var sampleRate = 48_000.0
        if rawSampleRate.isFinite && rawSampleRate > 0 {
            sampleRate = abs(rawSampleRate - 44_100.0) < 1_000.0 ? 44_100.0 : 48_000.0
        }

        if targetAudioBitrateBps < 64_000 && channels > 1 {
            channels = 1
        }
        return (channels, sampleRate)
    }

    func hasActiveSession(taskId: String) -> Bool {
        sessionsLock.lock()
        defer { sessionsLock.unlock() }
        return activeSessions[taskId] != nil
    }

    func cancel(taskId: String) {
        sessionsLock.lock()
        let coordinator = activeSessions[taskId]
        sessionsLock.unlock()
        coordinator?.cancel()
    }

    func cancelAll() {
        sessionsLock.lock()
        let coordinators = Array(activeSessions.values)
        sessionsLock.unlock()
        for coordinator in coordinators {
            coordinator.cancel()
        }
    }

    func compress(
        request: EngineCompressionRequest,
        originalSizeBytes: Int64,
        isCancelled: @escaping @Sendable () -> Bool,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async -> EngineCompressionResult {
        let startedAt = clockProvider()
        var winningOutputURL: URL?
        var scratchURLs: [URL] = []

        defer {
            for url in scratchURLs {
                if winningOutputURL == nil || url.path != winningOutputURL?.path {
                    try? fileManager.removeItem(at: url)
                }
            }
            if winningOutputURL == nil {
                _ = try? storageGuard.cleanupTaskFiles(taskId: request.taskId)
            }
        }

        if isCancelled() || Task.isCancelled {
            return cancelledResult(
                taskId: request.taskId,
                originalSizeBytes: originalSizeBytes,
                durationMs: elapsedMs(since: startedAt),
                message: "Task cancelled before video inspection."
            )
        }

        // Fast format & preset guard prior to opening AVURLAsset
        if request.mediaType != .video || request.preset == .extractStillOnly {
            return failedResult(
                taskId: request.taskId,
                originalSizeBytes: originalSizeBytes,
                durationMs: elapsedMs(since: startedAt),
                errorCode: .unsupportedCodec,
                errorMessage: "Preset \(request.preset) or EngineMediaType \(request.mediaType) is unsupported by HardwareVideoCompressor."
            )
        }
        switch request.outputFormat {
        case .heic, .webp, .jpeg:
            return failedResult(
                taskId: request.taskId,
                originalSizeBytes: originalSizeBytes,
                durationMs: elapsedMs(since: startedAt),
                errorCode: .unsupportedCodec,
                errorMessage: "Image EngineOutputFormat \(request.outputFormat) is unsupported for EngineMediaType.video."
            )
        case .hevc, .h264, .autoOptimal:
            break
        }

        if request.preset == .targetSize, (request.targetSizeBytes ?? 0) <= 0 {
            return failedResult(
                taskId: request.taskId,
                originalSizeBytes: originalSizeBytes,
                durationMs: elapsedMs(since: startedAt),
                errorCode: .corruptedInput,
                errorMessage: "targetSizeBytes must be > 0 for EngineCompressionPreset.targetSize."
            )
        }

        let thermalAtStart = thermalLevelProvider()
        if thermalAtStart == .serious || thermalAtStart == .critical {
            return thermalPausedResult(
                taskId: request.taskId,
                originalSizeBytes: originalSizeBytes,
                durationMs: elapsedMs(since: startedAt),
                level: thermalAtStart
            )
        }

        let sourceURL = URL(fileURLWithPath: request.inputPath)
        let inspectionOutcome = await inspectSourceAsset(at: sourceURL, stripPrivacyMetadata: request.stripPrivacyMetadata)

        if isCancelled() || Task.isCancelled {
            return cancelledResult(
                taskId: request.taskId,
                originalSizeBytes: originalSizeBytes,
                durationMs: elapsedMs(since: startedAt),
                message: "Task cancelled during asset inspection."
            )
        }

        let inspected: InspectedVideoAsset
        switch inspectionOutcome {
        case .success(let value):
            inspected = value
        case .failure(let err):
            return failedResult(
                taskId: request.taskId,
                originalSizeBytes: originalSizeBytes,
                durationMs: elapsedMs(since: startedAt),
                errorCode: err.code,
                errorMessage: err.message
            )
        }

        let sourceDescriptor = VideoSourceDescriptor(
            naturalSize: inspected.naturalSize,
            preferredTransform: inspected.preferredTransform,
            durationSeconds: inspected.durationSeconds,
            nominalFrameRate: inspected.nominalFrameRate,
            sourceVideoBitrateBps: inspected.estimatedVideoBitrateBps,
            hasAudio: inspected.audioTrack != nil,
            originalSizeBytes: originalSizeBytes
        )

        let supportsHevc = hevcSupportedProvider()
        let initialPlanOutcome = VideoBitratePlanner.plan(
            request: request,
            source: sourceDescriptor,
            supportsHardwareHevc: supportsHevc,
            supportsHardwareH264: true
        )

        var activePlan: VideoEncodingPlan
        switch initialPlanOutcome {
        case .ready(let plan):
            activePlan = plan
        case .skippedNoGain(let msg):
            return skippedNoGainResult(
                taskId: request.taskId,
                originalSizeBytes: originalSizeBytes,
                durationMs: elapsedMs(since: startedAt),
                message: msg
            )
        case .failed(let code, let msg):
            return failedResult(
                taskId: request.taskId,
                originalSizeBytes: originalSizeBytes,
                durationMs: elapsedMs(since: startedAt),
                errorCode: code,
                errorMessage: msg
            )
        }

        let isTargetSizeMode = (request.preset == .targetSize)
        let pass1ProgressEnd = isTargetSizeMode ? 0.90 : 0.98

        var pass1URL: URL
        do {
            pass1URL = try storageGuard.createTempOutputFile(
                taskId: request.taskId,
                extension: activePlan.codec.fileExtension
            )
            scratchURLs.append(pass1URL)
        } catch {
            return failedResult(
                taskId: request.taskId,
                originalSizeBytes: originalSizeBytes,
                durationMs: elapsedMs(since: startedAt),
                errorCode: .unknown,
                errorMessage: "Failed to allocate scratch video output file: \(error.localizedDescription)"
            )
        }

        var pass1Outcome = await runSingleTranscodePass(
            taskId: request.taskId,
            request: request,
            inspected: inspected,
            plan: activePlan,
            outputURL: pass1URL,
            progressRangeStart: 0.02,
            progressRangeEnd: pass1ProgressEnd,
            isCancelled: isCancelled,
            onProgress: onProgress
        )

        // Runtime Tier-2 fallback: if .autoOptimal selected .hevc and hardware encoder setup failed with .unsupportedCodec,
        // automatically re-plan and retry once with .h264 + SDR before failing.
        if case .failed(.unsupportedCodec, _) = pass1Outcome,
           request.outputFormat == .autoOptimal,
           activePlan.codec == .hevc,
           !isCancelled(),
           !Task.isCancelled {
            try? fileManager.removeItem(at: pass1URL)
            if case .ready(let fallbackPlan) = VideoBitratePlanner.plan(
                request: request,
                source: sourceDescriptor,
                supportsHardwareHevc: false,
                supportsHardwareH264: true
            ), let fallbackURL = try? storageGuard.createTempOutputFile(
                taskId: request.taskId,
                extension: fallbackPlan.codec.fileExtension
            ) {
                scratchURLs.append(fallbackURL)
                activePlan = fallbackPlan
                pass1URL = fallbackURL
                pass1Outcome = await runSingleTranscodePass(
                    taskId: request.taskId,
                    request: request,
                    inspected: inspected,
                    plan: activePlan,
                    outputURL: pass1URL,
                    progressRangeStart: 0.02,
                    progressRangeEnd: pass1ProgressEnd,
                    isCancelled: isCancelled,
                    onProgress: onProgress
                )
            }
        }

        switch pass1Outcome {
        case .completed:
            break
        case .cancelled(let msg):
            try? fileManager.removeItem(at: pass1URL)
            return cancelledResult(
                taskId: request.taskId,
                originalSizeBytes: originalSizeBytes,
                durationMs: elapsedMs(since: startedAt),
                message: msg
            )
        case .thermalThrottled(let level):
            try? fileManager.removeItem(at: pass1URL)
            return thermalPausedResult(
                taskId: request.taskId,
                originalSizeBytes: originalSizeBytes,
                durationMs: elapsedMs(since: startedAt),
                level: level
            )
        case .failed(let code, let msg):
            try? fileManager.removeItem(at: pass1URL)
            return failedResult(
                taskId: request.taskId,
                originalSizeBytes: originalSizeBytes,
                durationMs: elapsedMs(since: startedAt),
                errorCode: code,
                errorMessage: msg
            )
        }

        if isCancelled() || Task.isCancelled {
            try? fileManager.removeItem(at: pass1URL)
            return cancelledResult(
                taskId: request.taskId,
                originalSizeBytes: originalSizeBytes,
                durationMs: elapsedMs(since: startedAt),
                message: "Task cancelled after Pass-1 video encoding."
            )
        }

        let pass1Validation = await validateOutputVideo(
            at: pass1URL,
            originalDurationSeconds: inspected.videoTrackDurationSeconds,
            muteAudio: request.muteAudio
        )
        guard case .valid(let pass1SizeBytes) = pass1Validation else {
            try? fileManager.removeItem(at: pass1URL)
            let reason: String
            if case .invalid(let msg) = pass1Validation {
                reason = msg
            } else {
                reason = "Compressed video output failed validation."
            }
            return failedResult(
                taskId: request.taskId,
                originalSizeBytes: originalSizeBytes,
                durationMs: elapsedMs(since: startedAt),
                errorCode: .outputValidationFailed,
                errorMessage: reason
            )
        }

        var candidateURL = pass1URL
        var candidateSizeBytes = pass1SizeBytes

        // TargetSize Pass-2 Overshoot Retry (at most 1 corrective pass when hardware VBR overshoots targetSizeBytes)
        if isTargetSizeMode, let targetBytes = request.targetSizeBytes, candidateSizeBytes > targetBytes {
            // Delete Pass-1 output immediately before starting Pass 2
            try? fileManager.removeItem(at: pass1URL)

            if isCancelled() || Task.isCancelled {
                return cancelledResult(
                    taskId: request.taskId,
                    originalSizeBytes: originalSizeBytes,
                    durationMs: elapsedMs(since: startedAt),
                    message: "Task cancelled prior to targetSize Pass-2 retry."
                )
            }

            let thermalBeforePass2 = thermalLevelProvider()
            if thermalBeforePass2 == .serious || thermalBeforePass2 == .critical {
                return thermalPausedResult(
                    taskId: request.taskId,
                    originalSizeBytes: originalSizeBytes,
                    durationMs: elapsedMs(since: startedAt),
                    level: thermalBeforePass2
                )
            }

            let pass2PlanOutcome = VideoBitratePlanner.replanPass2ForOvershoot(
                previousPlan: activePlan,
                request: request,
                source: sourceDescriptor,
                pass1Bytes: candidateSizeBytes,
                targetSizeBytes: targetBytes
            )

            let pass2Plan: VideoEncodingPlan
            switch pass2PlanOutcome {
            case .ready(let replanned):
                pass2Plan = replanned
            case .failed(let code, let msg):
                return failedResult(
                    taskId: request.taskId,
                    originalSizeBytes: originalSizeBytes,
                    durationMs: elapsedMs(since: startedAt),
                    errorCode: code,
                    errorMessage: msg
                )
            case .skippedNoGain(let msg):
                return skippedNoGainResult(
                    taskId: request.taskId,
                    originalSizeBytes: originalSizeBytes,
                    durationMs: elapsedMs(since: startedAt),
                    message: msg
                )
            }

            guard let pass2URL = try? storageGuard.createTempOutputFile(
                taskId: request.taskId,
                extension: pass2Plan.codec.fileExtension
            ) else {
                return failedResult(
                    taskId: request.taskId,
                    originalSizeBytes: originalSizeBytes,
                    durationMs: elapsedMs(since: startedAt),
                    errorCode: .unknown,
                    errorMessage: "Failed to allocate scratch file for targetSize Pass 2."
                )
            }
            scratchURLs.append(pass2URL)

            let pass2Outcome = await runSingleTranscodePass(
                taskId: request.taskId,
                request: request,
                inspected: inspected,
                plan: pass2Plan,
                outputURL: pass2URL,
                progressRangeStart: 0.90,
                progressRangeEnd: 0.99,
                isCancelled: isCancelled,
                onProgress: onProgress
            )

            switch pass2Outcome {
            case .completed:
                break
            case .cancelled(let msg):
                try? fileManager.removeItem(at: pass2URL)
                return cancelledResult(
                    taskId: request.taskId,
                    originalSizeBytes: originalSizeBytes,
                    durationMs: elapsedMs(since: startedAt),
                    message: msg
                )
            case .thermalThrottled(let level):
                try? fileManager.removeItem(at: pass2URL)
                return thermalPausedResult(
                    taskId: request.taskId,
                    originalSizeBytes: originalSizeBytes,
                    durationMs: elapsedMs(since: startedAt),
                    level: level
                )
            case .failed(let code, let msg):
                try? fileManager.removeItem(at: pass2URL)
                return failedResult(
                    taskId: request.taskId,
                    originalSizeBytes: originalSizeBytes,
                    durationMs: elapsedMs(since: startedAt),
                    errorCode: code,
                    errorMessage: msg
                )
            }

            let pass2Validation = await validateOutputVideo(
                at: pass2URL,
                originalDurationSeconds: inspected.videoTrackDurationSeconds,
                muteAudio: request.muteAudio
            )
            guard case .valid(let pass2SizeBytes) = pass2Validation else {
                try? fileManager.removeItem(at: pass2URL)
                let reason: String
                if case .invalid(let msg) = pass2Validation {
                    reason = msg
                } else {
                    reason = "Pass-2 video output failed validation."
                }
                return failedResult(
                    taskId: request.taskId,
                    originalSizeBytes: originalSizeBytes,
                    durationMs: elapsedMs(since: startedAt),
                    errorCode: .outputValidationFailed,
                    errorMessage: reason
                )
            }

            guard pass2SizeBytes <= targetBytes else {
                try? fileManager.removeItem(at: pass2URL)
                return failedResult(
                    taskId: request.taskId,
                    originalSizeBytes: originalSizeBytes,
                    durationMs: elapsedMs(since: startedAt),
                    errorCode: .outputValidationFailed,
                    errorMessage: "Unable to fit video under targetSizeBytes=\(targetBytes) after Pass-2 adjustment (got \(pass2SizeBytes) B)."
                )
            }

            activePlan = pass2Plan
            candidateURL = pass2URL
            candidateSizeBytes = pass2SizeBytes
        }

        // Apply Smart Skip (< 10% savings) unless preset == .targetSize or intentional audio mute succeeded
        if HardwareVideoCompressor.shouldSmartSkip(
            originalSizeBytes: originalSizeBytes,
            compressedSizeBytes: candidateSizeBytes,
            preset: request.preset,
            muteAudio: request.muteAudio,
            sourceHasAudio: sourceDescriptor.hasAudio
        ) {
            if request.privacyPassthroughOnNoGain,
               request.stripPrivacyMetadata,
               await HardwareVideoCompressor.isOutputPrivacyStripped(at: candidateURL),
               candidateSizeBytes <= originalSizeBytes {
                winningOutputURL = candidateURL
                onProgress(1.0)
                return EngineCompressionResult(
                    taskId: request.taskId,
                    status: .success,
                    originalSizeBytes: originalSizeBytes,
                    compressedSizeBytes: candidateSizeBytes,
                    durationMs: elapsedMs(since: startedAt),
                    errorCode: .none,
                    outputTempPath: candidateURL.path,
                    outputMimeType: activePlan.codec.mimeType,
                    errorMessage: nil
                )
            }
            try? fileManager.removeItem(at: candidateURL)
            return skippedNoGainResult(
                taskId: request.taskId,
                originalSizeBytes: originalSizeBytes,
                durationMs: elapsedMs(since: startedAt),
                message: "Savings below 10% threshold; keeping original video untouched."
            )
        }

        if isCancelled() || Task.isCancelled {
            try? fileManager.removeItem(at: candidateURL)
            return cancelledResult(
                taskId: request.taskId,
                originalSizeBytes: originalSizeBytes,
                durationMs: elapsedMs(since: startedAt),
                message: "Task cancelled prior to returning compressed video."
            )
        }

        winningOutputURL = candidateURL
        onProgress(1.0)
        return EngineCompressionResult(
            taskId: request.taskId,
            status: .success,
            originalSizeBytes: originalSizeBytes,
            compressedSizeBytes: candidateSizeBytes,
            durationMs: elapsedMs(since: startedAt),
            errorCode: .none,
            outputTempPath: candidateURL.path,
            outputMimeType: activePlan.codec.mimeType,
            errorMessage: nil
        )
    }

    // MARK: - Single Transcode Pass (AVAssetReader + AVAssetWriter)

    private func runSingleTranscodePass(
        taskId: String,
        request: EngineCompressionRequest,
        inspected: InspectedVideoAsset,
        plan: VideoEncodingPlan,
        outputURL: URL,
        progressRangeStart: Double,
        progressRangeEnd: Double,
        isCancelled: @escaping @Sendable () -> Bool,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async -> SinglePassOutcome {
        if isCancelled() || Task.isCancelled {
            return .cancelled("Task cancelled before initializing AVAssetReader/AVAssetWriter.")
        }

        // StorageGuard creates a 0-byte placeholder file; AVAssetWriter fails with AVErrorFileAlreadyExists
        // if destination path exists on disk, so delete the 0-byte placeholder right before creating AVAssetWriter.
        if fileManager.fileExists(atPath: outputURL.path) {
            do {
                try fileManager.removeItem(at: outputURL)
            } catch {
                return .failed(.unknown, "Unable to clear 0-byte placeholder before AVAssetWriter: \(error.localizedDescription)")
            }
        }

        let reader: AVAssetReader
        let writer: AVAssetWriter
        do {
            reader = try AVAssetReader(asset: inspected.asset)
            writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        } catch let nsError as NSError {
            let code = mapNSErrorToErrorCode(nsError, fallback: .corruptedInput)
            return .failed(code, nsError.localizedDescription)
        }

        writer.shouldOptimizeForNetworkUse = true
        writer.metadata = request.stripPrivacyMetadata ? [] : inspected.preservedMetadataItems

        // Configure Video Pipeline (Path A: Keep Color Space vs. Path B: Tone-Map 10-bit HDR -> 8-bit Rec.709 SDR)
        let wantsHdrKeep = inspected.colorInfo.isHdr &&
            (request.preset == .maxClarity || request.preset == .smartBalance) &&
            plan.codec == .hevc &&
            hevcMain10SupportedProvider()

        let pipelineSetup = configureVideoPipeline(
            reader: reader,
            writer: writer,
            inspected: inspected,
            plan: plan,
            tryHdrMain10Keep: wantsHdrKeep
        )

        let videoReaderOutput: AVAssetReaderOutput
        let videoWriterInput: AVAssetWriterInput
        let isUsingVideoComposition: Bool
        switch pipelineSetup {
        case .configured(let readerOut, let writerIn, let usesComposition):
            videoReaderOutput = readerOut
            videoWriterInput = writerIn
            isUsingVideoComposition = usesComposition
        case .failed(let code, let msg):
            return .failed(code, msg)
        }

        // Configure Safe AAC Audio Pipeline (clamped 1..2 channels, 44.1 / 48 kHz)
        var audioReaderOutput: AVAssetReaderTrackOutput?
        var audioWriterInput: AVAssetWriterInput?
        if plan.includeAudio, let sourceAudioTrack = inspected.audioTrack, plan.audioBitrateBps > 0 {
            if let audioPair = configureAudioPipeline(
                reader: reader,
                writer: writer,
                audioTrack: sourceAudioTrack,
                audioFormatDescriptions: inspected.audioFormatDescriptions,
                targetAudioBitrateBps: plan.audioBitrateBps
            ) {
                audioReaderOutput = audioPair.readerOutput
                audioWriterInput = audioPair.writerInput
            }
        }

        guard reader.startReading() else {
            writer.cancelWriting()
            let errMsg = reader.error?.localizedDescription ?? "AVAssetReader failed to start reading input video."
            let code = (reader.error as NSError?).map { mapNSErrorToErrorCode($0, fallback: .corruptedInput) } ?? .corruptedInput
            return .failed(code, errMsg)
        }

        guard writer.startWriting() else {
            reader.cancelReading()
            let errMsg = writer.error?.localizedDescription ?? "AVAssetWriter failed to start writing MP4 output."
            let code = (writer.error as NSError?).map { mapNSErrorToErrorCode($0, fallback: .unsupportedCodec) } ?? .unsupportedCodec
            return .failed(code, errMsg)
        }

        // CRITICAL FIX 1: Synchronously pre-read first video & audio sample buffers BEFORE activating
        // `requestMediaDataWhenReady` so `writer.startSession(atSourceTime:)` runs strictly once with zero race!
        if isCancelled() || Task.isCancelled {
            reader.cancelReading()
            writer.cancelWriting()
            return .cancelled("Task cancelled prior to sample pre-read.")
        }

        let preReadVideoSample = autoreleasepool {
            videoReaderOutput.copyNextSampleBuffer()
        }
        guard let firstVideoSample = preReadVideoSample else {
            let readerFailed = (reader.status == .failed)
            let readerErr = reader.error
            reader.cancelReading()
            writer.cancelWriting()
            if isCancelled() || Task.isCancelled {
                return .cancelled("Task cancelled during first video frame read.")
            }
            let msg = readerErr?.localizedDescription ?? "Input video track produced zero decodable frames."
            let code = readerFailed
                ? ((readerErr as NSError?).map { mapNSErrorToErrorCode($0, fallback: .corruptedInput) } ?? .corruptedInput)
                : .corruptedInput
            return .failed(code, msg)
        }

        var firstAudioSample: CMSampleBuffer?
        if let audioOut = audioReaderOutput {
            firstAudioSample = autoreleasepool {
                audioOut.copyNextSampleBuffer()
            }
            if firstAudioSample == nil && reader.status == .failed {
                let readerErr = reader.error
                reader.cancelReading()
                writer.cancelWriting()
                let msg = readerErr?.localizedDescription ?? "AVAssetReader failed decoding initial audio sample."
                return .failed(.corruptedInput, msg)
            }
        }

        let rawVideoPTS = CMSampleBufferGetPresentationTimeStamp(firstVideoSample)
        let firstVideoPTS = rawVideoPTS.isNumeric ? rawVideoPTS : .zero
        let sessionStartTime: CMTime
        if let audioSample = firstAudioSample {
            let rawAudioPTS = CMSampleBufferGetPresentationTimeStamp(audioSample)
            sessionStartTime = rawAudioPTS.isNumeric ? CMTimeMinimum(firstVideoPTS, rawAudioPTS) : firstVideoPTS
        } else {
            sessionStartTime = firstVideoPTS
        }

        // Anchor MP4 timeline once synchronously before starting background serial writer queues
        writer.startSession(atSourceTime: sessionStartTime)

        let queueToken = UUID().uuidString.prefix(8)
        let videoWriterQueue = DispatchQueue(
            label: "com.tbapp.aeroshrink.video.encode.\(queueToken)",
            qos: .userInitiated
        )
        let audioWriterQueue = DispatchQueue(
            label: "com.tbapp.aeroshrink.audio.encode.\(queueToken)",
            qos: .userInitiated
        )

        let coordinator = TranscodeSessionCoordinator(
            reader: reader,
            writer: writer,
            hasAudioStream: (audioReaderOutput != nil && audioWriterInput != nil),
            errorMapper: { [weak self] nsError, fallback in
                self?.mapNSErrorToErrorCode(nsError, fallback: fallback) ?? fallback
            }
        )

        let manualFrameDropEnabled = plan.shouldDropFrames && !isUsingVideoComposition
        let videoWorker = VideoStreamWorker(
            queue: videoWriterQueue,
            videoOutput: videoReaderOutput,
            videoInput: videoWriterInput,
            firstSample: firstVideoSample,
            shouldDropFrames: manualFrameDropEnabled,
            effectiveFps: plan.effectiveFps,
            sessionStartTime: sessionStartTime,
            durationSeconds: inspected.durationSeconds,
            progressRangeStart: progressRangeStart,
            progressRangeEnd: progressRangeEnd,
            isExternalCancelled: isCancelled,
            uptimeProvider: uptimeProvider,
            thermalLevelProvider: thermalLevelProvider,
            onProgress: onProgress,
            coordinator: coordinator
        )

        let audioWorker: AudioStreamWorker?
        if let audioOut = audioReaderOutput, let audioIn = audioWriterInput {
            audioWorker = AudioStreamWorker(
                queue: audioWriterQueue,
                audioOutput: audioOut,
                audioInput: audioIn,
                firstSample: firstAudioSample,
                isExternalCancelled: isCancelled,
                coordinator: coordinator
            )
        } else {
            audioWorker = nil
        }

        coordinator.bindWorkers(videoWorker: videoWorker, audioWorker: audioWorker)
        registerActiveSession(taskId: taskId, coordinator: coordinator)
        defer {
            unregisterActiveSession(taskId: taskId, coordinator: coordinator)
        }

        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<SinglePassOutcome, Never>) in
                coordinator.start(continuation: continuation)
                if isCancelled() || Task.isCancelled {
                    coordinator.cancel()
                }
            }
        } onCancel: {
            coordinator.cancel()
        }
    }

    // MARK: - Video & Audio Pipeline Builders

    private enum VideoPipelineSetupOutcome {
        case configured(AVAssetReaderOutput, AVAssetWriterInput, Bool)
        case failed(EngineCompressionErrorCode, String)
    }

    private func configureVideoPipeline(
        reader: AVAssetReader,
        writer: AVAssetWriter,
        inspected: InspectedVideoAsset,
        plan: VideoEncodingPlan,
        tryHdrMain10Keep: Bool
    ) -> VideoPipelineSetupOutcome {
        // Path A: Direct AVAssetReaderTrackOutput when source is SDR / Wide P3, or 10-bit HDR with HEVC Main10 Keep
        if !inspected.colorInfo.isHdr || tryHdrMain10Keep {
            if let pathA = buildPathADirectTrackPipeline(
                reader: reader,
                writer: writer,
                videoTrack: inspected.videoTrack,
                colorInfo: inspected.colorInfo,
                plan: plan,
                is10BitHdrKeep: tryHdrMain10Keep
            ) {
                return .configured(pathA.readerOutput, pathA.writerInput, false)
            }
            // If 10-bit HDR Main10 was rejected by `writer.canApply`, seamlessly fall through to Path B SDR tone-mapping
            if !inspected.colorInfo.isHdr {
                return .failed(
                    .unsupportedCodec,
                    "Hardware \(plan.codec) encoder rejected output settings for \(plan.dstEncodedWidth)x\(plan.dstEncodedHeight)."
                )
            }
        }

        // Path B: Tone-Map 10-bit HDR -> 8-bit Rec.709 SDR via AVAssetReaderVideoCompositionOutput + AVMutableVideoComposition
        if let pathB = buildPathBToneMappedCompositionPipeline(
            reader: reader,
            writer: writer,
            inspected: inspected,
            plan: plan
        ) {
            return .configured(pathB.readerOutput, pathB.writerInput, true)
        }

        return .failed(
            .unsupportedCodec,
            "Unable to configure HDR-to-SDR hardware video pipeline for \(plan.targetDisplayWidth)x\(plan.targetDisplayHeight)."
        )
    }

    private func buildPathADirectTrackPipeline(
        reader: AVAssetReader,
        writer: AVAssetWriter,
        videoTrack: AVAssetTrack,
        colorInfo: SourceVideoColorInfo,
        plan: VideoEncodingPlan,
        is10BitHdrKeep: Bool
    ) -> (readerOutput: AVAssetReaderTrackOutput, writerInput: AVAssetWriterInput)? {
        let pixelFormat: OSType = is10BitHdrKeep
            ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange

        // CRITICAL FIX 2: Only pass kCVPixelBufferPixelFormatTypeKey on AVAssetReaderTrackOutput
        // (NEVER pass AVVideoColorPropertiesKey or kCVPixelBufferWidthKey/HeightKey here!)
        let readerSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: NSNumber(value: pixelFormat),
        ]
        let readerOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: readerSettings)
        readerOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(readerOutput) else {
            return nil
        }

        var compressionProps: [String: Any] = [
            AVVideoAverageBitRateKey: NSNumber(value: plan.videoBitrateBps),
            AVVideoExpectedSourceFrameRateKey: NSNumber(value: plan.effectiveFps),
            AVVideoMaxKeyFrameIntervalDurationKey: NSNumber(value: 2.0),
        ]
        if is10BitHdrKeep {
            compressionProps[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String
        }

        var writerSettings: [String: Any] = [
            AVVideoCodecKey: plan.codec.avCodecType,
            AVVideoWidthKey: NSNumber(value: plan.dstEncodedWidth),
            AVVideoHeightKey: NSNumber(value: plan.dstEncodedHeight),
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,
            AVVideoCompressionPropertiesKey: compressionProps,
        ]
        if let colorProps = buildPathAColorProperties(colorInfo: colorInfo, is10BitHdrKeep: is10BitHdrKeep) {
            writerSettings[AVVideoColorPropertiesKey] = colorProps
        }

        if !writer.canApply(outputSettings: writerSettings, forMediaType: .video) {
            if is10BitHdrKeep {
                return nil
            }
            // Retry without optional color properties if an unusual source tag combination was rejected
            writerSettings.removeValue(forKey: AVVideoColorPropertiesKey)
            guard writer.canApply(outputSettings: writerSettings, forMediaType: .video) else {
                return nil
            }
        }

        let writerInput = AVAssetWriterInput(mediaType: .video, outputSettings: writerSettings)
        writerInput.expectsMediaDataInRealTime = false
        writerInput.transform = plan.normalizedPreferredTransform

        guard writer.canAdd(writerInput) else {
            return nil
        }
        reader.add(readerOutput)
        writer.add(writerInput)
        return (readerOutput, writerInput)
    }

    private func buildPathBToneMappedCompositionPipeline(
        reader: AVAssetReader,
        writer: AVAssetWriter,
        inspected: InspectedVideoAsset,
        plan: VideoEncodingPlan
    ) -> (readerOutput: AVAssetReaderVideoCompositionOutput, writerInput: AVAssetWriterInput)? {
        let readerSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: NSNumber(value: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
        ]
        let compositionOutput = AVAssetReaderVideoCompositionOutput(
            videoTracks: [inspected.videoTrack],
            videoSettings: readerSettings
        )
        compositionOutput.alwaysCopiesSampleData = false

        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = CGSize(
            width: CGFloat(plan.targetDisplayWidth),
            height: CGFloat(plan.targetDisplayHeight)
        )
        let timescale = CMTimeScale(max(1_000, Int32((plan.effectiveFps * 1_000.0).rounded())))
        videoComposition.frameDuration = CMTime(value: 1_000, timescale: timescale)
        videoComposition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        videoComposition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        videoComposition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2

        let instruction = AVMutableVideoCompositionInstruction()
        let safeSpanDuration = CMTimeMaximum(
            inspected.duration,
            CMTimeAdd(inspected.videoTrackTimeRangeEnd, CMTime(seconds: 1.0, preferredTimescale: 600))
        )
        instruction.timeRange = CMTimeRange(start: .zero, duration: safeSpanDuration)

        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: inspected.videoTrack)
        // CoreGraphics P' = P * T1 * T2: rotate/re-anchor source coords (0..srcW, 0..srcH) -> (0..srcDisplayW, 0..srcDisplayH)
        // FIRST via `normalizedSourceTransform`, THEN scale to upright `renderSize` (0..targetDisplayW, 0..targetDisplayH).
        let scaleX = CGFloat(plan.targetDisplayWidth) / max(1.0, plan.sourceDisplayWidth)
        let scaleY = CGFloat(plan.targetDisplayHeight) / max(1.0, plan.sourceDisplayHeight)
        let composedTransform = plan.normalizedSourceTransform.concatenating(
            CGAffineTransform(scaleX: scaleX, y: scaleY)
        )
        layerInstruction.setTransform(composedTransform, at: .zero)
        instruction.layerInstructions = [layerInstruction]
        videoComposition.instructions = [instruction]
        compositionOutput.videoComposition = videoComposition

        guard reader.canAdd(compositionOutput) else {
            return nil
        }

        let sdrColorProps: [String: Any] = [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ]
        let compressionProps: [String: Any] = [
            AVVideoAverageBitRateKey: NSNumber(value: plan.videoBitrateBps),
            AVVideoExpectedSourceFrameRateKey: NSNumber(value: plan.effectiveFps),
            AVVideoMaxKeyFrameIntervalDurationKey: NSNumber(value: 2.0),
        ]
        let writerSettings: [String: Any] = [
            AVVideoCodecKey: plan.codec.avCodecType,
            AVVideoWidthKey: NSNumber(value: plan.targetDisplayWidth),
            AVVideoHeightKey: NSNumber(value: plan.targetDisplayHeight),
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,
            AVVideoCompressionPropertiesKey: compressionProps,
            AVVideoColorPropertiesKey: sdrColorProps,
        ]

        guard writer.canApply(outputSettings: writerSettings, forMediaType: .video) else {
            return nil
        }

        let writerInput = AVAssetWriterInput(mediaType: .video, outputSettings: writerSettings)
        writerInput.expectsMediaDataInRealTime = false
        // Path B already baked upright rotation into renderSize -> MUST set .identity to prevent double-rotation!
        writerInput.transform = .identity

        guard writer.canAdd(writerInput) else {
            return nil
        }

        reader.add(compositionOutput)
        writer.add(writerInput)
        return (compositionOutput, writerInput)
    }

    private func buildPathAColorProperties(
        colorInfo: SourceVideoColorInfo,
        is10BitHdrKeep: Bool
    ) -> [String: Any]? {
        if is10BitHdrKeep {
            let transfer = (colorInfo.transferFunction == AVVideoTransferFunction_SMPTE_ST_2084_PQ)
                ? AVVideoTransferFunction_SMPTE_ST_2084_PQ
                : AVVideoTransferFunction_ITU_R_2100_HLG
            return [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: transfer,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
            ]
        }

        if colorInfo.colorPrimaries == AVVideoColorPrimaries_P3_D65 {
            let matrix = (colorInfo.yCbCrMatrix == AVVideoYCbCrMatrix_ITU_R_601_4)
                ? AVVideoYCbCrMatrix_ITU_R_601_4
                : AVVideoYCbCrMatrix_ITU_R_709_2
            return [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_P3_D65,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: matrix,
            ]
        }

        if colorInfo.colorPrimaries == AVVideoColorPrimaries_SMPTE_C {
            let matrix = (colorInfo.yCbCrMatrix == AVVideoYCbCrMatrix_ITU_R_601_4)
                ? AVVideoYCbCrMatrix_ITU_R_601_4
                : AVVideoYCbCrMatrix_ITU_R_709_2
            return [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_SMPTE_C,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: matrix,
            ]
        }

        if colorInfo.colorPrimaries == AVVideoColorPrimaries_ITU_R_709_2 {
            let matrix = (colorInfo.yCbCrMatrix == AVVideoYCbCrMatrix_ITU_R_601_4)
                ? AVVideoYCbCrMatrix_ITU_R_601_4
                : AVVideoYCbCrMatrix_ITU_R_709_2
            return [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: matrix,
            ]
        }

        return nil
    }

    private func configureAudioPipeline(
        reader: AVAssetReader,
        writer: AVAssetWriter,
        audioTrack: AVAssetTrack,
        audioFormatDescriptions: [CMFormatDescription],
        targetAudioBitrateBps: Int64
    ) -> (readerOutput: AVAssetReaderTrackOutput, writerInput: AVAssetWriterInput)? {
        // CRITICAL FIX 3: Clamp channels to 1..2 and sampleRate to 44100 or 48000 Hz
        var rawChannels = 2
        var rawSampleRate = 48_000.0
        if let firstDesc = audioFormatDescriptions.first,
           let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(firstDesc) {
            rawChannels = Int(asbd.pointee.mChannelsPerFrame)
            rawSampleRate = asbd.pointee.mSampleRate
        }
        let clampedAudio = HardwareVideoCompressor.clampAacAudioParameters(
            rawChannels: rawChannels,
            rawSampleRate: rawSampleRate,
            targetAudioBitrateBps: targetAudioBitrateBps
        )
        let channels = clampedAudio.channels
        let sampleRate = clampedAudio.sampleRate

        let readerAudioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let audioOutput = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: readerAudioSettings)
        audioOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(audioOutput) else {
            return nil
        }

        let minValidAacBitrate = (channels == 1) ? 32_000 : 64_000
        let maxValidAacBitrate = (channels == 1) ? 128_000 : 192_000
        let clampedPrimaryBitrate = min(maxValidAacBitrate, max(minValidAacBitrate, Int(targetAudioBitrateBps)))
        let candidateBitrates = [clampedPrimaryBitrate, 96_000, 64_000]

        var acceptedWriterSettings: [String: Any]?
        for bitrate in candidateBitrates {
            let candidateSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVNumberOfChannelsKey: channels,
                AVSampleRateKey: sampleRate,
                AVEncoderBitRateKey: bitrate,
            ]
            if writer.canApply(outputSettings: candidateSettings, forMediaType: .audio) {
                acceptedWriterSettings = candidateSettings
                break
            }
        }

        guard let finalWriterSettings = acceptedWriterSettings else {
            return nil
        }

        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: finalWriterSettings)
        audioInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(audioInput) else {
            return nil
        }

        reader.add(audioOutput)
        writer.add(audioInput)
        return (audioOutput, audioInput)
    }

    // MARK: - Asset Inspection, Metadata & Post-Encode Validation

    private struct SourceVideoColorInfo {
        let colorPrimaries: String?
        let transferFunction: String?
        let yCbCrMatrix: String?

        var isHdr: Bool {
            if transferFunction == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String) ||
                transferFunction == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String) {
                return true
            }
            if colorPrimaries == (kCVImageBufferColorPrimaries_ITU_R_2020 as String) {
                return true
            }
            return false
        }
    }

    private struct InspectedVideoAsset {
        let asset: AVURLAsset
        let videoTrack: AVAssetTrack
        let audioTrack: AVAssetTrack?
        let audioFormatDescriptions: [CMFormatDescription]
        let duration: CMTime
        let durationSeconds: Double
        let videoTrackDurationSeconds: Double
        let videoTrackTimeRangeEnd: CMTime
        let naturalSize: CGSize
        let preferredTransform: CGAffineTransform
        let nominalFrameRate: Double
        let estimatedVideoBitrateBps: Int64
        let colorInfo: SourceVideoColorInfo
        let preservedMetadataItems: [AVMetadataItem]
    }

    private struct InspectionFailure: Error {
        let code: EngineCompressionErrorCode
        let message: String
    }

    private func inspectSourceAsset(
        at url: URL,
        stripPrivacyMetadata: Bool
    ) async -> Result<InspectedVideoAsset, InspectionFailure> {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])

        do {
            let isReadable: Bool
            let isPlayable: Bool
            let duration: CMTime
            let videoTracks: [AVAssetTrack]
            let audioTracks: [AVAssetTrack]
            let rawMetadata: [AVMetadataItem]
            let rawCommonMetadata: [AVMetadataItem]

            if #available(iOS 16.0, *) {
                isReadable = try await asset.load(.isReadable)
                isPlayable = try await asset.load(.isPlayable)
                duration = try await asset.load(.duration)
                videoTracks = try await asset.loadTracks(withMediaType: .video)
                audioTracks = try await asset.loadTracks(withMediaType: .audio)
                rawMetadata = (try? await asset.load(.metadata)) ?? []
                rawCommonMetadata = (try? await asset.load(.commonMetadata)) ?? []
            } else {
                await loadAssetKeysIOS15(
                    asset,
                    keys: ["readable", "playable", "duration", "tracks", "metadata", "commonMetadata"]
                )
                var keyError: NSError?
                let tracksStatus = asset.statusOfValue(forKey: "tracks", error: &keyError)
                if tracksStatus == .failed, let err = keyError {
                    throw err
                }
                isReadable = asset.isReadable
                isPlayable = asset.isPlayable
                duration = asset.duration
                videoTracks = asset.tracks(withMediaType: .video)
                audioTracks = asset.tracks(withMediaType: .audio)
                rawMetadata = asset.metadata
                rawCommonMetadata = asset.commonMetadata
            }

            guard isReadable, isPlayable, let primaryVideoTrack = videoTracks.first else {
                return .failure(InspectionFailure(
                    code: .corruptedInput,
                    message: "Input file is not a readable/playable video container or has no video track."
                ))
            }

            guard duration.isNumeric else {
                return .failure(InspectionFailure(
                    code: .corruptedInput,
                    message: "Input video has non-numeric duration."
                ))
            }
            let durationSec = CMTimeGetSeconds(duration)
            guard durationSec.isFinite, durationSec > 0 else {
                return .failure(InspectionFailure(
                    code: .corruptedInput,
                    message: "Input video duration must be > 0s."
                ))
            }

            let naturalSize: CGSize
            let preferredTransform: CGAffineTransform
            let nominalFrameRate: Float
            let estimatedDataRate: Float
            let videoFormatDescriptions: [CMFormatDescription]
            let trackTimeRange: CMTimeRange

            if #available(iOS 16.0, *) {
                naturalSize = try await primaryVideoTrack.load(.naturalSize)
                preferredTransform = try await primaryVideoTrack.load(.preferredTransform)
                nominalFrameRate = (try? await primaryVideoTrack.load(.nominalFrameRate)) ?? 30.0
                estimatedDataRate = (try? await primaryVideoTrack.load(.estimatedDataRate)) ?? 0.0
                videoFormatDescriptions = (try? await primaryVideoTrack.load(.formatDescriptions)) ?? []
                trackTimeRange = (try? await primaryVideoTrack.load(.timeRange)) ?? CMTimeRange(start: .zero, duration: duration)
            } else {
                naturalSize = primaryVideoTrack.naturalSize
                preferredTransform = primaryVideoTrack.preferredTransform
                nominalFrameRate = primaryVideoTrack.nominalFrameRate
                estimatedDataRate = primaryVideoTrack.estimatedDataRate
                videoFormatDescriptions = extractFormatDescriptionsIOS15(from: primaryVideoTrack)
                trackTimeRange = primaryVideoTrack.timeRange
            }

            guard naturalSize.width > 0, naturalSize.height > 0 else {
                return .failure(InspectionFailure(
                    code: .corruptedInput,
                    message: "Input video track dimensions are zero."
                ))
            }

            let primaryAudioTrack = audioTracks.first
            var audioFormatDescs: [CMFormatDescription] = []
            if let audioTrack = primaryAudioTrack {
                if #available(iOS 16.0, *) {
                    audioFormatDescs = (try? await audioTrack.load(.formatDescriptions)) ?? []
                } else {
                    audioFormatDescs = extractFormatDescriptionsIOS15(from: audioTrack)
                }
            }

            let colorInfo = inspectColorInfo(from: videoFormatDescriptions.first)
            let preservedMetadata: [AVMetadataItem]
            if stripPrivacyMetadata {
                preservedMetadata = []
            } else {
                preservedMetadata = await buildPreservedMetadataItems(
                    from: rawMetadata + rawCommonMetadata
                )
            }

            let estimatedBps = estimatedDataRate.isFinite && estimatedDataRate > 0
                ? Int64(estimatedDataRate.rounded())
                : 0
            let trackEnd = trackTimeRange.duration.isNumeric
                ? CMTimeAdd(trackTimeRange.start.isNumeric ? trackTimeRange.start : .zero, trackTimeRange.duration)
                : duration
            let trackDurationSeconds = trackTimeRange.duration.isNumeric
                ? CMTimeGetSeconds(trackTimeRange.duration)
                : durationSec

            return .success(InspectedVideoAsset(
                asset: asset,
                videoTrack: primaryVideoTrack,
                audioTrack: primaryAudioTrack,
                audioFormatDescriptions: audioFormatDescs,
                duration: duration,
                durationSeconds: durationSec,
                videoTrackDurationSeconds: trackDurationSeconds.isFinite && trackDurationSeconds > 0
                    ? trackDurationSeconds
                    : durationSec,
                videoTrackTimeRangeEnd: trackEnd,
                naturalSize: naturalSize,
                preferredTransform: preferredTransform,
                nominalFrameRate: Double(nominalFrameRate),
                estimatedVideoBitrateBps: estimatedBps,
                colorInfo: colorInfo,
                preservedMetadataItems: preservedMetadata
            ))
        } catch let nsError as NSError {
            let code = mapNSErrorToErrorCode(nsError, fallback: .corruptedInput)
            return .failure(InspectionFailure(code: code, message: nsError.localizedDescription))
        }
    }

    private func inspectColorInfo(from formatDescription: CMFormatDescription?) -> SourceVideoColorInfo {
        guard let desc = formatDescription,
              let extensions = CMFormatDescriptionGetExtensions(desc) as? [CFString: Any] else {
            return SourceVideoColorInfo(colorPrimaries: nil, transferFunction: nil, yCbCrMatrix: nil)
        }
        let primaries = extensions[kCVImageBufferColorPrimariesKey] as? String
        let transfer = extensions[kCVImageBufferTransferFunctionKey] as? String
        let matrix = extensions[kCVImageBufferYCbCrMatrixKey] as? String
        return SourceVideoColorInfo(
            colorPrimaries: primaries,
            transferFunction: transfer,
            yCbCrMatrix: matrix
        )
    }

    private func buildPreservedMetadataItems(from sourceItems: [AVMetadataItem]) async -> [AVMetadataItem] {
        var creationDateValue: String?
        var locationValue: String?
        var makeValue: String?
        var modelValue: String?

        for item in sourceItems {
            let identifier = item.identifier
            let commonKey = item.commonKey

            if creationDateValue == nil && (
                identifier == .quickTimeMetadataCreationDate ||
                identifier == .quickTimeUserDataCreationDate ||
                identifier == .commonIdentifierCreationDate ||
                commonKey == .commonKeyCreationDate ||
                identifier == .iTunesMetadataReleaseDate
            ) {
                creationDateValue = await extractMetadataString(from: item, allowDateFallback: true)
            } else if locationValue == nil && (
                identifier == .quickTimeMetadataLocationISO6709 ||
                identifier == .quickTimeUserDataLocationISO6709 ||
                identifier == .commonIdentifierLocation ||
                commonKey == .commonKeyLocation
            ) {
                locationValue = await extractMetadataString(from: item, allowDateFallback: false)
            } else if makeValue == nil && (
                identifier == .quickTimeMetadataMake ||
                identifier == .commonIdentifierMake ||
                commonKey == .commonKeyMake
            ) {
                makeValue = await extractMetadataString(from: item, allowDateFallback: false)
            } else if modelValue == nil && (
                identifier == .quickTimeMetadataModel ||
                identifier == .commonIdentifierModel ||
                commonKey == .commonKeyModel
            ) {
                modelValue = await extractMetadataString(from: item, allowDateFallback: false)
            }
        }

        var outputItems: [AVMetadataItem] = []
        if let creation = creationDateValue {
            outputItems.append(makeQuickTimeUTF8MetadataItem(
                identifier: .quickTimeMetadataCreationDate,
                value: creation
            ))
        }
        if let location = locationValue {
            outputItems.append(makeQuickTimeUTF8MetadataItem(
                identifier: .quickTimeMetadataLocationISO6709,
                value: location
            ))
        }
        if let make = makeValue {
            outputItems.append(makeQuickTimeUTF8MetadataItem(
                identifier: .quickTimeMetadataMake,
                value: make
            ))
        }
        if let model = modelValue {
            outputItems.append(makeQuickTimeUTF8MetadataItem(
                identifier: .quickTimeMetadataModel,
                value: model
            ))
        }
        return outputItems
    }

    private func extractMetadataString(from item: AVMetadataItem, allowDateFallback: Bool) async -> String? {
        let strVal: String?
        let dateVal: Date?
        if #available(iOS 16.0, *) {
            strVal = try? await item.load(.stringValue)
            dateVal = allowDateFallback ? (try? await item.load(.dateValue)) : nil
        } else {
            await loadMetadataItemValuesIOS15(item, keys: allowDateFallback ? ["stringValue", "dateValue"] : ["stringValue"])
            strVal = item.stringValue
            dateVal = allowDateFallback ? item.dateValue : nil
        }
        if let trimmed = strVal?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            return trimmed
        }
        if let date = dateVal {
            let formatter = ISO8601DateFormatter()
            return formatter.string(from: date)
        }
        return nil
    }

    private func makeQuickTimeUTF8MetadataItem(
        identifier: AVMetadataIdentifier,
        value: String
    ) -> AVMutableMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = identifier
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        item.value = value as NSString
        return item
    }

    private enum VideoValidationResult {
        case valid(Int64)
        case invalid(String)
    }

    private func validateOutputVideo(
        at url: URL,
        originalDurationSeconds: Double,
        muteAudio: Bool
    ) async -> VideoValidationResult {
        guard let sizeBytes = fileSize(at: url), sizeBytes > 0 else {
            return .invalid("Compressed video file is missing or 0 bytes.")
        }

        let outAsset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        do {
            let outDuration: CMTime
            let videoTracks: [AVAssetTrack]
            let audioTracks: [AVAssetTrack]

            if #available(iOS 16.0, *) {
                videoTracks = try await outAsset.loadTracks(withMediaType: .video)
                audioTracks = try await outAsset.loadTracks(withMediaType: .audio)
                outDuration = (try? await outAsset.load(.duration)) ?? .invalid
            } else {
                await loadAssetKeysIOS15(outAsset, keys: ["playable", "duration", "tracks"])
                videoTracks = outAsset.tracks(withMediaType: .video)
                audioTracks = outAsset.tracks(withMediaType: .audio)
                outDuration = outAsset.duration
            }

            guard let outVideoTrack = videoTracks.first else {
                return .invalid("Output MP4 container is not playable or lacks a video track.")
            }

            let outNaturalSize: CGSize
            if #available(iOS 16.0, *) {
                outNaturalSize = try await outVideoTrack.load(.naturalSize)
            } else {
                outNaturalSize = outVideoTrack.naturalSize
            }
            guard outNaturalSize.width > 0, outNaturalSize.height > 0 else {
                return .invalid("Output video track has invalid dimensions (\(outNaturalSize)).")
            }

            if muteAudio && !audioTracks.isEmpty {
                return .invalid("muteAudio=true requested, but output container still contains \(audioTracks.count) audio track(s).")
            }

            let trackRange: CMTimeRange
            if #available(iOS 16.0, *) {
                trackRange = try await outVideoTrack.load(.timeRange)
            } else {
                trackRange = outVideoTrack.timeRange
            }
            let trackSeconds = trackRange.duration.isNumeric ? CMTimeGetSeconds(trackRange.duration) : 0
            let containerSeconds = outDuration.isNumeric ? CMTimeGetSeconds(outDuration) : 0
            let outputSeconds = HardwareVideoCompressor.preferredDurationSeconds(
                trackSeconds: trackSeconds,
                containerSeconds: containerSeconds
            )
            guard outputSeconds > 0 else {
                return .invalid("Output video duration is invalid (\(outputSeconds)s).")
            }
            if let drift = HardwareVideoCompressor.durationDriftMessage(
                outputSeconds: outputSeconds,
                sourceSeconds: originalDurationSeconds
            ) {
                return .invalid(drift)
            }

            return .valid(sizeBytes)
        } catch {
            return .invalid("Failed opening output MP4 for validation: \(error.localizedDescription)")
        }
    }

    // MARK: - iOS 15 Compatibility Helpers

    private func loadAssetKeysIOS15(_ asset: AVAsset, keys: [String]) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            asset.loadValuesAsynchronously(forKeys: keys) {
                continuation.resume()
            }
        }
    }

    private func loadMetadataItemValuesIOS15(_ item: AVMetadataItem, keys: [String]) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            item.loadValuesAsynchronously(forKeys: keys) {
                continuation.resume()
            }
        }
    }

    private func extractFormatDescriptionsIOS15(from track: AVAssetTrack) -> [CMFormatDescription] {
        var result: [CMFormatDescription] = []
        for element in track.formatDescriptions {
            let cf = element as CFTypeRef
            if CFGetTypeID(cf) == CMFormatDescriptionGetTypeID() {
                result.append(cf as! CMFormatDescription)
            }
        }
        return result
    }

    // MARK: - Session Registry & Result Builders

    private func registerActiveSession(taskId: String, coordinator: TranscodeSessionCoordinator) {
        sessionsLock.lock()
        activeSessions[taskId] = coordinator
        sessionsLock.unlock()
    }

    private func unregisterActiveSession(taskId: String, coordinator: TranscodeSessionCoordinator) {
        sessionsLock.lock()
        if activeSessions[taskId] === coordinator {
            activeSessions.removeValue(forKey: taskId)
        }
        sessionsLock.unlock()
    }

    private func fileSize(at url: URL) -> Int64? {
        guard let attrs = try? fileManager.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value else {
            return nil
        }
        return size
    }

    private func elapsedMs(since startDate: Date) -> Int64 {
        return max(0, Int64(clockProvider().timeIntervalSince(startDate) * 1_000.0))
    }

    private func mapNSErrorToErrorCode(_ nsError: NSError, fallback: EngineCompressionErrorCode) -> EngineCompressionErrorCode {
        if nsError.domain == NSCocoaErrorDomain {
            if nsError.code == NSFileWriteOutOfSpaceError {
                return .insufficientStorage
            }
            if nsError.code == NSFileReadNoPermissionError || nsError.code == NSFileWriteNoPermissionError {
                return .permissionDenied
            }
        }
        if nsError.domain == NSURLErrorDomain {
            return .cloudAssetNotDownloaded
        }
        if nsError.domain == AVFoundationErrorDomain {
            if nsError.code == AVError.Code.diskFull.rawValue {
                return .insufficientStorage
            }
            if nsError.code == AVError.Code.exportFailed.rawValue ||
                nsError.code == AVError.Code.decodeFailed.rawValue ||
                nsError.code == AVError.Code.fileFormatNotRecognized.rawValue ||
                nsError.code == AVError.Code.invalidSourceMedia.rawValue {
                return .corruptedInput
            }
        }
        return fallback
    }

    private func skippedNoGainResult(
        taskId: String,
        originalSizeBytes: Int64,
        durationMs: Int64,
        message: String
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
            errorMessage: message
        )
    }

    private func cancelledResult(
        taskId: String,
        originalSizeBytes: Int64,
        durationMs: Int64,
        message: String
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
            errorMessage: message
        )
    }

    private func thermalPausedResult(
        taskId: String,
        originalSizeBytes: Int64,
        durationMs: Int64,
        level: EngineDeviceThermalLevel
    ) -> EngineCompressionResult {
        return EngineCompressionResult(
            taskId: taskId,
            status: .thermalPaused,
            originalSizeBytes: originalSizeBytes,
            compressedSizeBytes: 0,
            durationMs: durationMs,
            errorCode: .thermalThrottled,
            outputTempPath: nil,
            outputMimeType: nil,
            errorMessage: "Hardware video compression paused due to thermal level \(level)."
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

// MARK: - Internal Serial Queue Workers & Session Coordinator

private enum SinglePassOutcome {
    case completed
    case cancelled(String)
    case thermalThrottled(EngineDeviceThermalLevel)
    case failed(EngineCompressionErrorCode, String)
}

/// Coordinates serial `videoWriterQueue` and `audioWriterQueue` completion, mid-run cancellation,
/// and guaranteed single-shot `CheckedContinuation` resumption without touching `AVAssetReader`/`AVAssetWriter`
/// concurrently while `copyNextSampleBuffer()` or `append()` is executing.
private final class TranscodeSessionCoordinator: @unchecked Sendable {
    private enum AbortReason {
        case none
        case cancelled
        case thermal(EngineDeviceThermalLevel)
        case failed(EngineCompressionErrorCode, String)
    }

    private let lock = NSLock()
    private let reader: AVAssetReader
    private let writer: AVAssetWriter
    private let errorMapper: (NSError, EngineCompressionErrorCode) -> EngineCompressionErrorCode

    private var videoWorker: VideoStreamWorker?
    private var audioWorker: AudioStreamWorker?
    private var continuation: CheckedContinuation<SinglePassOutcome, Never>?

    private var videoStreamCompleted = false
    private var audioStreamCompleted: Bool
    private var abortReason: AbortReason = .none
    private var hasFinalized = false
    private var hasResumed = false

    init(
        reader: AVAssetReader,
        writer: AVAssetWriter,
        hasAudioStream: Bool,
        errorMapper: @escaping (NSError, EngineCompressionErrorCode) -> EngineCompressionErrorCode
    ) {
        self.reader = reader
        self.writer = writer
        self.audioStreamCompleted = !hasAudioStream
        self.errorMapper = errorMapper
    }

    func bindWorkers(videoWorker: VideoStreamWorker, audioWorker: AudioStreamWorker?) {
        lock.lock()
        self.videoWorker = videoWorker
        self.audioWorker = audioWorker
        lock.unlock()
    }

    var isAborted: Bool {
        lock.lock()
        defer { lock.unlock() }
        if case .none = abortReason {
            return false
        }
        return true
    }

    func start(continuation: CheckedContinuation<SinglePassOutcome, Never>) {
        lock.lock()
        self.continuation = continuation
        let vWorker = self.videoWorker
        let aWorker = self.audioWorker
        lock.unlock()

        vWorker?.activate()
        aWorker?.activate()
    }

    func cancel() {
        var shouldWakeWorkers = false
        var vWorker: VideoStreamWorker?
        var aWorker: AudioStreamWorker?

        lock.lock()
        if case .none = abortReason {
            abortReason = .cancelled
            shouldWakeWorkers = true
            vWorker = videoWorker
            aWorker = audioWorker
        }
        lock.unlock()

        if shouldWakeWorkers {
            vWorker?.abortAsync()
            aWorker?.abortAsync()
        }
    }

    func abortForThermal(_ level: EngineDeviceThermalLevel) {
        var shouldWakeWorkers = false
        var vWorker: VideoStreamWorker?
        var aWorker: AudioStreamWorker?

        lock.lock()
        if case .none = abortReason {
            abortReason = .thermal(level)
            shouldWakeWorkers = true
            vWorker = videoWorker
            aWorker = audioWorker
        }
        lock.unlock()

        if shouldWakeWorkers {
            vWorker?.abortAsync()
            aWorker?.abortAsync()
        }
    }

    func abortWithFailure(code: EngineCompressionErrorCode, message: String) {
        var shouldWakeWorkers = false
        var vWorker: VideoStreamWorker?
        var aWorker: AudioStreamWorker?

        lock.lock()
        if case .none = abortReason {
            abortReason = .failed(code, message)
            shouldWakeWorkers = true
            vWorker = videoWorker
            aWorker = audioWorker
        }
        lock.unlock()

        if shouldWakeWorkers {
            vWorker?.abortAsync()
            aWorker?.abortAsync()
        }
    }

    func notifyVideoStreamFinished() {
        var shouldFinalize = false
        lock.lock()
        videoStreamCompleted = true
        if videoStreamCompleted && audioStreamCompleted && !hasFinalized {
            hasFinalized = true
            shouldFinalize = true
        }
        lock.unlock()

        if shouldFinalize {
            finalizeSession()
        }
    }

    func notifyAudioStreamFinished() {
        var shouldFinalize = false
        lock.lock()
        audioStreamCompleted = true
        if videoStreamCompleted && audioStreamCompleted && !hasFinalized {
            hasFinalized = true
            shouldFinalize = true
        }
        lock.unlock()

        if shouldFinalize {
            finalizeSession()
        }
    }

    private func finalizeSession() {
        lock.lock()
        let reason = abortReason
        self.videoWorker = nil
        self.audioWorker = nil
        lock.unlock()

        switch reason {
        case .cancelled:
            reader.cancelReading()
            writer.cancelWriting()
            resumeOnce(.cancelled("Video encoding cancelled by user."))
            return
        case .thermal(let level):
            reader.cancelReading()
            writer.cancelWriting()
            resumeOnce(.thermalThrottled(level))
            return
        case .failed(let code, let message):
            reader.cancelReading()
            writer.cancelWriting()
            resumeOnce(.failed(code, message))
            return
        case .none:
            break
        }

        if reader.status == .failed {
            let nsErr = reader.error as NSError?
            let code = nsErr.map { errorMapper($0, .corruptedInput) } ?? .corruptedInput
            let msg = nsErr?.localizedDescription ?? "AVAssetReader failed mid-stream."
            writer.cancelWriting()
            resumeOnce(.failed(code, msg))
            return
        }

        if writer.status == .failed {
            let nsErr = writer.error as NSError?
            let code = nsErr.map { errorMapper($0, .outputValidationFailed) } ?? .outputValidationFailed
            let msg = nsErr?.localizedDescription ?? "AVAssetWriter failed mid-stream."
            reader.cancelReading()
            resumeOnce(.failed(code, msg))
            return
        }

        guard writer.status == .writing else {
            reader.cancelReading()
            writer.cancelWriting()
            resumeOnce(.failed(.outputValidationFailed, "AVAssetWriter ended in unexpected status \(writer.status.rawValue)."))
            return
        }

        writer.finishWriting { [weak self] in
            guard let self = self else { return }
            if self.isAborted {
                self.resumeOnce(.cancelled("Video encoding cancelled during container finalization."))
                return
            }
            if self.writer.status == .completed {
                self.resumeOnce(.completed)
            } else {
                let nsErr = self.writer.error as NSError?
                let code = nsErr.map { self.errorMapper($0, .outputValidationFailed) } ?? .outputValidationFailed
                let msg = nsErr?.localizedDescription ?? "AVAssetWriter failed finalizing MP4 trailer."
                self.resumeOnce(.failed(code, msg))
            }
        }
    }

    private func resumeOnce(_ outcome: SinglePassOutcome) {
        var cont: CheckedContinuation<SinglePassOutcome, Never>?
        lock.lock()
        if !hasResumed {
            hasResumed = true
            cont = continuation
            continuation = nil
        }
        lock.unlock()
        cont?.resume(returning: outcome)
    }
}

/// Confined 100% to `videoWriterQueue` for lock-free sample streaming, `autoreleasepool` memory release,
/// VFR PTS-gated frame dropping, and throttled `~8 Hz` progress updates.
private final class VideoStreamWorker: @unchecked Sendable {
    private let queue: DispatchQueue
    private let videoOutput: AVAssetReaderOutput
    private let videoInput: AVAssetWriterInput
    private var pendingFirstSample: CMSampleBuffer?
    private let shouldDropFrames: Bool
    private let frameStepSeconds: Double
    private let sessionStartTime: CMTime
    private let durationSeconds: Double
    private let progressRangeStart: Double
    private let progressRangeEnd: Double
    private let isExternalCancelled: @Sendable () -> Bool
    private let uptimeProvider: () -> TimeInterval
    private let thermalLevelProvider: () -> EngineDeviceThermalLevel
    private let onProgress: @Sendable (Double) -> Void
    private weak var coordinator: TranscodeSessionCoordinator?

    private var isFinished = false
    private var hasConsumedFirstSample = false
    private var nextAllowedPtsSeconds: Double?
    private var lastProgressUptime: TimeInterval = 0
    private var lastEmittedProgress: Double = 0
    private var lastThermalCheckUptime: TimeInterval = 0

    init(
        queue: DispatchQueue,
        videoOutput: AVAssetReaderOutput,
        videoInput: AVAssetWriterInput,
        firstSample: CMSampleBuffer,
        shouldDropFrames: Bool,
        effectiveFps: Double,
        sessionStartTime: CMTime,
        durationSeconds: Double,
        progressRangeStart: Double,
        progressRangeEnd: Double,
        isExternalCancelled: @escaping @Sendable () -> Bool,
        uptimeProvider: @escaping () -> TimeInterval,
        thermalLevelProvider: @escaping () -> EngineDeviceThermalLevel,
        onProgress: @escaping @Sendable (Double) -> Void,
        coordinator: TranscodeSessionCoordinator
    ) {
        self.queue = queue
        self.videoOutput = videoOutput
        self.videoInput = videoInput
        self.pendingFirstSample = firstSample
        self.shouldDropFrames = shouldDropFrames
        self.frameStepSeconds = 1.0 / max(1.0, effectiveFps)
        self.sessionStartTime = sessionStartTime
        self.durationSeconds = max(0.001, durationSeconds)
        self.progressRangeStart = progressRangeStart
        self.progressRangeEnd = progressRangeEnd
        self.isExternalCancelled = isExternalCancelled
        self.uptimeProvider = uptimeProvider
        self.thermalLevelProvider = thermalLevelProvider
        self.onProgress = onProgress
        self.coordinator = coordinator
    }

    func activate() {
        videoInput.requestMediaDataWhenReady(on: queue) { [weak self] in
            self?.pumpSamplesOnQueue()
        }
    }

    func abortAsync() {
        queue.async { [weak self] in
            self?.finishOnQueue()
        }
    }

    private func pumpSamplesOnQueue() {
        guard !isFinished else { return }
        guard let coordinator = coordinator else {
            finishOnQueue()
            return
        }

        while videoInput.isReadyForMoreMediaData {
            var shouldStopLoop = false
            autoreleasepool {
                if coordinator.isAborted || isExternalCancelled() {
                    coordinator.cancel()
                    finishOnQueue()
                    shouldStopLoop = true
                    return
                }

                let nowUptime = uptimeProvider()
                if nowUptime - lastThermalCheckUptime >= HardwareVideoCompressor.thermalCheckIntervalSeconds {
                    lastThermalCheckUptime = nowUptime
                    let thermal = thermalLevelProvider()
                    if thermal == .serious || thermal == .critical {
                        coordinator.abortForThermal(thermal)
                        finishOnQueue()
                        shouldStopLoop = true
                        return
                    }
                }

                let isFirst: Bool
                let nextSample: CMSampleBuffer?
                if let preRead = pendingFirstSample {
                    // Release strong reference immediately inside autoreleasepool so ARC frees first 4K buffer right away
                    pendingFirstSample = nil
                    isFirst = !hasConsumedFirstSample
                    hasConsumedFirstSample = true
                    nextSample = preRead
                } else {
                    isFirst = false
                    nextSample = videoOutput.copyNextSampleBuffer()
                }

                guard let sample = nextSample else {
                    finishOnQueue()
                    shouldStopLoop = true
                    return
                }

                let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                if shouldDropFrames && !shouldKeepFrame(pts: pts, isFirstSample: isFirst) {
                    return
                }

                if !videoInput.append(sample) {
                    coordinator.abortWithFailure(
                        code: .outputValidationFailed,
                        message: "AVAssetWriterInput failed appending video sample buffer."
                    )
                    finishOnQueue()
                    shouldStopLoop = true
                    return
                }

                emitThrottledProgressIfNeeded(pts: pts, nowUptime: nowUptime)
            }

            if shouldStopLoop || isFinished {
                break
            }
        }
    }

    private func shouldKeepFrame(pts: CMTime, isFirstSample: Bool) -> Bool {
        guard pts.isNumeric else { return true }
        let ptsSec = CMTimeGetSeconds(pts)
        guard ptsSec.isFinite else { return true }

        if isFirstSample || nextAllowedPtsSeconds == nil {
            nextAllowedPtsSeconds = ptsSec + frameStepSeconds
            return true
        }

        let targetPts = nextAllowedPtsSeconds!
        if ptsSec < targetPts - HardwareVideoCompressor.vfrDropJitterToleranceSeconds {
            return false
        }

        if ptsSec - targetPts > frameStepSeconds {
            nextAllowedPtsSeconds = ptsSec + frameStepSeconds
        } else {
            nextAllowedPtsSeconds = targetPts + frameStepSeconds
        }
        return true
    }

    private func emitThrottledProgressIfNeeded(pts: CMTime, nowUptime: TimeInterval) {
        guard pts.isNumeric else { return }
        let elapsed = max(0.0, CMTimeGetSeconds(CMTimeSubtract(pts, sessionStartTime)))
        guard elapsed.isFinite else { return }

        let rawFraction = min(1.0, max(0.0, elapsed / durationSeconds))
        let mapped = progressRangeStart + rawFraction * (progressRangeEnd - progressRangeStart)

        if (lastProgressUptime == 0 || nowUptime - lastProgressUptime >= HardwareVideoCompressor.progressMinIntervalSeconds) &&
            mapped >= lastEmittedProgress + 0.005 {
            lastProgressUptime = nowUptime
            lastEmittedProgress = mapped
            onProgress(mapped)
        }
    }

    private func finishOnQueue() {
        guard !isFinished else { return }
        isFinished = true
        pendingFirstSample = nil
        videoInput.markAsFinished()
        coordinator?.notifyVideoStreamFinished()
    }
}

/// Confined 100% to `audioWriterQueue` for lock-free AAC sample streaming and `autoreleasepool` cleanup.
private final class AudioStreamWorker: @unchecked Sendable {
    private let queue: DispatchQueue
    private let audioOutput: AVAssetReaderTrackOutput
    private let audioInput: AVAssetWriterInput
    private var pendingFirstSample: CMSampleBuffer?
    private let isExternalCancelled: @Sendable () -> Bool
    private weak var coordinator: TranscodeSessionCoordinator?

    private var isFinished = false

    init(
        queue: DispatchQueue,
        audioOutput: AVAssetReaderTrackOutput,
        audioInput: AVAssetWriterInput,
        firstSample: CMSampleBuffer?,
        isExternalCancelled: @escaping @Sendable () -> Bool,
        coordinator: TranscodeSessionCoordinator
    ) {
        self.queue = queue
        self.audioOutput = audioOutput
        self.audioInput = audioInput
        self.pendingFirstSample = firstSample
        self.isExternalCancelled = isExternalCancelled
        self.coordinator = coordinator
    }

    func activate() {
        audioInput.requestMediaDataWhenReady(on: queue) { [weak self] in
            self?.pumpSamplesOnQueue()
        }
    }

    func abortAsync() {
        queue.async { [weak self] in
            self?.finishOnQueue()
        }
    }

    private func pumpSamplesOnQueue() {
        guard !isFinished else { return }
        guard let coordinator = coordinator else {
            finishOnQueue()
            return
        }

        while audioInput.isReadyForMoreMediaData {
            var shouldStopLoop = false
            autoreleasepool {
                if coordinator.isAborted || isExternalCancelled() {
                    coordinator.cancel()
                    finishOnQueue()
                    shouldStopLoop = true
                    return
                }

                let nextSample: CMSampleBuffer?
                if let preRead = pendingFirstSample {
                    pendingFirstSample = nil
                    nextSample = preRead
                } else {
                    nextSample = audioOutput.copyNextSampleBuffer()
                }

                guard let sample = nextSample else {
                    finishOnQueue()
                    shouldStopLoop = true
                    return
                }

                if !audioInput.append(sample) {
                    coordinator.abortWithFailure(
                        code: .outputValidationFailed,
                        message: "AVAssetWriterInput failed appending AAC audio sample buffer."
                    )
                    finishOnQueue()
                    shouldStopLoop = true
                    return
                }
            }

            if shouldStopLoop || isFinished {
                break
            }
        }
    }

    private func finishOnQueue() {
        guard !isFinished else { return }
        isFinished = true
        pendingFirstSample = nil
        audioInput.markAsFinished()
        coordinator?.notifyAudioStreamFinished()
    }
}
