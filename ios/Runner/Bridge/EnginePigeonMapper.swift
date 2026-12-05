import Foundation

/// Maps Phase-1 Pigeon `MediaEngineApi` DTOs ↔ Flutter-free `Engine*` types (Runner target only).
enum EnginePigeonMapper {
    static func toEngine(_ request: CompressionRequest) -> EngineCompressionRequest {
        EngineCompressionRequest(
            taskId: request.taskId,
            inputPath: request.inputPath,
            mediaType: toEngine(request.mediaType),
            preset: toEngine(request.preset),
            outputFormat: toEngine(request.outputFormat),
            stripPrivacyMetadata: request.stripPrivacyMetadata,
            targetSizeBytes: request.targetSizeBytes,
            maxDimensionPx: request.maxDimensionPx,
            muteAudio: request.muteAudio,
            privacyPassthroughOnNoGain: false
        )
    }

    static func toPigeon(_ result: EngineCompressionResult) -> CompressionResult {
        CompressionResult(
            taskId: result.taskId,
            status: toPigeon(result.status),
            originalSizeBytes: result.originalSizeBytes,
            compressedSizeBytes: result.compressedSizeBytes,
            durationMs: result.durationMs,
            errorCode: toPigeon(result.errorCode),
            outputTempPath: result.outputTempPath,
            outputMimeType: result.outputMimeType,
            errorMessage: result.errorMessage
        )
    }

    static func toPigeon(_ level: EngineDeviceThermalLevel) -> DeviceThermalLevel {
        switch level {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        }
    }

    static func toPigeon(_ result: EngineStorageCheckResult) -> StorageCheckResult {
        StorageCheckResult(
            hasEnoughSpace: result.hasEnoughSpace,
            availableBytes: result.availableBytes,
            requiredBytes: result.requiredBytes
        )
    }

    static func toEngine(_ type: MediaType) -> EngineMediaType {
        switch type {
        case .image: return .image
        case .video: return .video
        case .motionPhoto: return .motionPhoto
        }
    }

    static func toEngine(_ preset: CompressionPreset) -> EngineCompressionPreset {
        switch preset {
        case .maxClarity: return .maxClarity
        case .smartBalance: return .smartBalance
        case .ultraSave: return .ultraSave
        case .targetSize: return .targetSize
        case .extractStillOnly: return .extractStillOnly
        }
    }

    static func toEngine(_ format: OutputFormat) -> EngineOutputFormat {
        switch format {
        case .autoOptimal: return .autoOptimal
        case .hevc: return .hevc
        case .h264: return .h264
        case .heic: return .heic
        case .webp: return .webp
        case .jpeg: return .jpeg
        }
    }

    private static func toPigeon(_ status: EngineCompressionStatus) -> CompressionStatus {
        switch status {
        case .success: return .success
        case .skippedNoGain: return .skippedNoGain
        case .cancelled: return .cancelled
        case .thermalPaused: return .thermalPaused
        case .failed: return .failed
        }
    }

    private static func toPigeon(_ code: EngineCompressionErrorCode) -> CompressionErrorCode {
        switch code {
        case .none: return .none
        case .insufficientStorage: return .insufficientStorage
        case .unsupportedCodec: return .unsupportedCodec
        case .corruptedInput: return .corruptedInput
        case .permissionDenied: return .permissionDenied
        case .cloudAssetNotDownloaded: return .cloudAssetNotDownloaded
        case .hardwareEncoderBusy: return .hardwareEncoderBusy
        case .outputValidationFailed: return .outputValidationFailed
        case .thermalThrottled: return .thermalThrottled
        case .unknown: return .unknown
        }
    }
}