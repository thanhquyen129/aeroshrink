import Foundation

/// Flutter-free compression contract shared by main-app engine and Share Extension.
enum EngineMediaType: Int, Hashable, Sendable {
    case image = 0
    case video = 1
    case motionPhoto = 2
}

enum EngineCompressionPreset: Int, Hashable, Sendable {
    case maxClarity = 0
    case smartBalance = 1
    case ultraSave = 2
    case targetSize = 3
    case extractStillOnly = 4
}

enum EngineOutputFormat: Int, Hashable, Sendable {
    case autoOptimal = 0
    case hevc = 1
    case h264 = 2
    case heic = 3
    case webp = 4
    case jpeg = 5
}

enum EngineCompressionStatus: Int, Hashable, Sendable {
    case success = 0
    case skippedNoGain = 1
    case cancelled = 2
    case thermalPaused = 3
    case failed = 4
}

enum EngineCompressionErrorCode: Int, Hashable, Sendable {
    case none = 0
    case insufficientStorage = 1
    case unsupportedCodec = 2
    case corruptedInput = 3
    case permissionDenied = 4
    case cloudAssetNotDownloaded = 5
    case hardwareEncoderBusy = 6
    case outputValidationFailed = 7
    case thermalThrottled = 8
    case unknown = 9
}

enum EngineDeviceThermalLevel: Int, Hashable, Sendable {
    case nominal = 0
    case fair = 1
    case serious = 2
    case critical = 3
}

struct EngineCompressionRequest: Hashable, Sendable {
    var taskId: String
    var inputPath: String
    var mediaType: EngineMediaType
    var preset: EngineCompressionPreset
    var outputFormat: EngineOutputFormat
    var stripPrivacyMetadata: Bool
    var targetSizeBytes: Int64?
    var maxDimensionPx: Int64?
    var muteAudio: Bool
    /// Share Sheet: when smart-skip would fire with privacy strip ON, return stripped output instead of deleting.
    var privacyPassthroughOnNoGain: Bool = false
}

struct EngineCompressionResult: Hashable, Sendable {
  var taskId: String
  var status: EngineCompressionStatus
  var originalSizeBytes: Int64
  var compressedSizeBytes: Int64
  var durationMs: Int64
  var errorCode: EngineCompressionErrorCode
  var outputTempPath: String?
  var outputMimeType: String?
  var errorMessage: String?
}

/// Flutter-free storage preflight result (Share Extension–safe).
struct EngineStorageCheckResult: Hashable, Sendable {
  var hasEnoughSpace: Bool
  var availableBytes: Int64
  var requiredBytes: Int64
}

enum AeroShrinkAppGroup {
    static let identifier = "group.com.tbapp.aeroshrink"
    static let shareHandoffRoot = "share_handoff"
    static let urlScheme = "aeroshrink"
}