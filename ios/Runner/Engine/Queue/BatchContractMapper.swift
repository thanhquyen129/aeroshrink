import Foundation

/// Zero-overhead bidirectional mapper between Phase 2 `Batch*` Pigeon types,
/// Phase 1 `MediaEngineApi` types, and canonical SQLite string tokens.
enum BatchContractMapper {
    // MARK: - EngineMediaType

    static func toPhase1MediaType(_ type: BatchMediaType) -> EngineMediaType {
        switch type {
        case .image: return .image
        case .video: return .video
        case .motionPhoto: return .motionPhoto
        }
    }

    static func toDbString(_ type: BatchMediaType) -> String {
        switch type {
        case .image: return "IMAGE"
        case .video: return "VIDEO"
        case .motionPhoto: return "MOTION_PHOTO"
        }
    }

    static func mediaType(fromDb value: String) -> BatchMediaType {
        switch value.uppercased() {
        case "VIDEO": return .video
        case "MOTION_PHOTO": return .motionPhoto
        default: return .image
        }
    }

    // MARK: - Preset

    static func toPhase1Preset(_ preset: BatchPreset) -> EngineCompressionPreset {
        switch preset {
        case .maxClarity: return .maxClarity
        case .smartBalance: return .smartBalance
        case .ultraSave: return .ultraSave
        case .targetSize: return .targetSize
        case .extractStillOnly: return .extractStillOnly
        }
    }

    static func toDbString(_ preset: BatchPreset) -> String {
        switch preset {
        case .maxClarity: return "MAX_CLARITY"
        case .smartBalance: return "SMART_BALANCE"
        case .ultraSave: return "ULTRA_SAVE"
        case .targetSize: return "TARGET_SIZE"
        case .extractStillOnly: return "EXTRACT_STILL_ONLY"
        }
    }

    static func preset(fromDb value: String) -> BatchPreset {
        switch value.uppercased() {
        case "MAX_CLARITY": return .maxClarity
        case "ULTRA_SAVE": return .ultraSave
        case "TARGET_SIZE": return .targetSize
        case "EXTRACT_STILL_ONLY": return .extractStillOnly
        default: return .smartBalance
        }
    }

    // MARK: - EngineOutputFormat

    static func toPhase1OutputFormat(_ format: BatchOutputFormat) -> EngineOutputFormat {
        switch format {
        case .autoOptimal: return .autoOptimal
        case .hevc: return .hevc
        case .h264: return .h264
        case .heic: return .heic
        case .webp: return .webp
        case .jpeg: return .jpeg
        }
    }

    static func toDbString(_ format: BatchOutputFormat) -> String {
        switch format {
        case .autoOptimal: return "AUTO_OPTIMAL"
        case .hevc: return "HEVC"
        case .h264: return "H264"
        case .heic: return "HEIC"
        case .webp: return "WEBP"
        case .jpeg: return "JPEG"
        }
    }

    static func outputFormat(fromDb value: String) -> BatchOutputFormat {
        switch value.uppercased() {
        case "HEVC": return .hevc
        case "H264": return .h264
        case "HEIC": return .heic
        case "WEBP": return .webp
        case "JPEG": return .jpeg
        default: return .autoOptimal
        }
    }

    // MARK: - Trigger

    static func toDbString(_ trigger: BatchJobTrigger) -> String {
        switch trigger {
        case .manual: return "MANUAL"
        case .overnight: return "OVERNIGHT"
        case .bedside: return "BEDSIDE"
        }
    }

    static func trigger(fromDb value: String) -> BatchJobTrigger {
        switch value.uppercased() {
        case "OVERNIGHT": return .overnight
        case "BEDSIDE": return .bedside
        default: return .manual
        }
    }

    // MARK: - JobStatus

    static func toDbString(_ status: BatchJobStatus) -> String {
        switch status {
        case .queued: return "QUEUED"
        case .running: return "RUNNING"
        case .paused: return "PAUSED"
        case .thermalPaused: return "THERMAL_PAUSED"
        case .awaitingTrash: return "AWAITING_TRASH"
        case .completed: return "COMPLETED"
        case .cancelled: return "CANCELLED"
        case .failed: return "FAILED"
        }
    }

    static func jobStatus(fromDb value: String) -> BatchJobStatus {
        switch value.uppercased() {
        case "QUEUED": return .queued
        case "RUNNING": return .running
        case "PAUSED": return .paused
        case "THERMAL_PAUSED": return .thermalPaused
        case "AWAITING_TRASH": return .awaitingTrash
        case "COMPLETED": return .completed
        case "CANCELLED": return .cancelled
        case "FAILED": return .failed
        default: return .failed
        }
    }

    // MARK: - ItemStatus

    static func toDbString(_ status: BatchItemStatus) -> String {
        switch status {
        case .queued: return "QUEUED"
        case .running: return "RUNNING"
        case .committed: return "COMMITTED"
        case .skippedNoGain: return "SKIPPED_NO_GAIN"
        case .failed: return "FAILED"
        case .cancelled: return "CANCELLED"
        }
    }

    static func itemStatus(fromDb value: String) -> BatchItemStatus {
        switch value.uppercased() {
        case "QUEUED": return .queued
        case "RUNNING": return .running
        case "COMMITTED": return .committed
        case "SKIPPED_NO_GAIN": return .skippedNoGain
        case "CANCELLED": return .cancelled
        default: return .failed
        }
    }

    // MARK: - ErrorCode

    static func toBatchErrorCode(_ code: EngineCompressionErrorCode) -> BatchErrorCode {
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

    static func toDbString(_ code: BatchErrorCode) -> String {
        switch code {
        case .none: return "NONE"
        case .insufficientStorage: return "INSUFFICIENT_STORAGE"
        case .unsupportedCodec: return "UNSUPPORTED_CODEC"
        case .corruptedInput: return "CORRUPTED_INPUT"
        case .permissionDenied: return "PERMISSION_DENIED"
        case .cloudAssetNotDownloaded: return "CLOUD_ASSET_NOT_DOWNLOADED"
        case .hardwareEncoderBusy: return "HARDWARE_ENCODER_BUSY"
        case .outputValidationFailed: return "OUTPUT_VALIDATION_FAILED"
        case .thermalThrottled: return "THERMAL_THROTTLED"
        case .galleryCommitFailed: return "GALLERY_COMMIT_FAILED"
        case .trashDenied: return "TRASH_DENIED"
        case .unknown: return "UNKNOWN"
        }
    }

    static func errorCode(fromDb value: String) -> BatchErrorCode {
        switch value.uppercased() {
        case "NONE": return .none
        case "INSUFFICIENT_STORAGE": return .insufficientStorage
        case "UNSUPPORTED_CODEC": return .unsupportedCodec
        case "CORRUPTED_INPUT": return .corruptedInput
        case "PERMISSION_DENIED": return .permissionDenied
        case "CLOUD_ASSET_NOT_DOWNLOADED": return .cloudAssetNotDownloaded
        case "HARDWARE_ENCODER_BUSY": return .hardwareEncoderBusy
        case "OUTPUT_VALIDATION_FAILED": return .outputValidationFailed
        case "THERMAL_THROTTLED": return .thermalThrottled
        case "GALLERY_COMMIT_FAILED": return .galleryCommitFailed
        case "TRASH_DENIED": return .trashDenied
        default: return .unknown
        }
    }

    // MARK: - ThermalState

    static func toBatchThermalState(_ level: EngineDeviceThermalLevel) -> BatchThermalState {
        switch level {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        }
    }

    static func toEngineDeviceThermalLevel(_ state: BatchThermalState) -> EngineDeviceThermalLevel {
        switch state {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        }
    }

    // MARK: - SafetyNetTrashStatus

    static func toDbString(_ status: SafetyNetTrashStatus) -> String {
        switch status {
        case .pending: return "PENDING"
        case .trashed: return "TRASHED"
        case .partial: return "PARTIAL"
        case .userCancelled: return "USER_CANCELLED"
        case .manualRequired: return "MANUAL_REQUIRED"
        }
    }

    static func safetyNetTrashStatus(fromDb value: String) -> SafetyNetTrashStatus {
        switch value.uppercased() {
        case "TRASHED": return .trashed
        case "PARTIAL": return .partial
        case "USER_CANCELLED": return .userCancelled
        case "MANUAL_REQUIRED": return .manualRequired
        default: return .pending
        }
    }

    // MARK: - Phase 1 EngineCompressionRequest Builder

    static func makeCompressionRequest(
        job: StoredBatchJob,
        item: StoredBatchItem,
        inputPath: String
    ) -> EngineCompressionRequest {
        return EngineCompressionRequest(
            taskId: item.itemId,
            inputPath: inputPath,
            mediaType: toPhase1MediaType(item.mediaType),
            preset: toPhase1Preset(job.preset),
            outputFormat: toPhase1OutputFormat(job.outputFormat),
            stripPrivacyMetadata: job.stripPrivacyMetadata,
            targetSizeBytes: item.targetSizeBytes,
            maxDimensionPx: item.maxDimensionPx,
            muteAudio: item.muteAudio
        )
    }
}
