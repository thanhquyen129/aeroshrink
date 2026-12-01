import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/core/generated/media_engine_api.g.dart',
    kotlinOut:
        'android/app/src/main/kotlin/com/tbapp/aeroshrink/bridge/MediaEngineApi.g.kt',
    kotlinOptions: KotlinOptions(package: 'com.tbapp.aeroshrink.bridge'),
    swiftOut: 'ios/Runner/Bridge/MediaEngineApi.g.swift',
  ),
)
enum MediaType {
  image,
  video,
  motionPhoto,
}

enum CompressionPreset {
  maxClarity,       // 40-60% savings, original resolution, optimal hardware codec
  smartBalance,     // 65-80% savings, Video 1080p30, Image max 2560px
  ultraSave,        // 80-90% savings, Video 720p30, Image max 1600px
  targetSize,       // Hit explicit targetSizeBytes (WhatsApp 16MB, Gmail 25MB, ID 100KB)
  extractStillOnly, // Strip embedded video from Motion/Live Photo, keep best still
}

enum OutputFormat {
  autoOptimal,
  hevc,
  h264,
  heic,
  webp,
  jpeg,
}

enum CompressionStatus {
  success,
  skippedNoGain,    // Savings < 10% -> temp file deleted, keep original untouched
  cancelled,
  thermalPaused,
  failed,
}

enum CompressionErrorCode {
  none,
  insufficientStorage,
  unsupportedCodec,
  corruptedInput,
  permissionDenied,
  cloudAssetNotDownloaded,
  hardwareEncoderBusy,
  outputValidationFailed,
  thermalThrottled,
  unknown,
}

enum DeviceThermalLevel {
  nominal,
  fair,
  serious,
  critical,
}

class CompressionRequest {
  CompressionRequest({
    required this.taskId,
    required this.inputPath,
    required this.mediaType,
    required this.preset,
    required this.outputFormat,
    required this.stripPrivacyMetadata,
    this.targetSizeBytes,
    this.maxDimensionPx,
    this.muteAudio = false,
  });

  final String taskId;
  final String inputPath;
  final MediaType mediaType;
  final CompressionPreset preset;
  final OutputFormat outputFormat;
  final bool stripPrivacyMetadata;
  final int? targetSizeBytes;
  final int? maxDimensionPx;
  final bool muteAudio;
}

class CompressionResult {
  CompressionResult({
    required this.taskId,
    required this.status,
    required this.originalSizeBytes,
    required this.compressedSizeBytes,
    required this.durationMs,
    required this.errorCode,
    this.outputTempPath,
    this.outputMimeType,
    this.errorMessage,
  });

  final String taskId;
  final CompressionStatus status;
  final int originalSizeBytes;
  final int compressedSizeBytes;
  final int durationMs;
  final CompressionErrorCode errorCode;
  final String? outputTempPath;
  final String? outputMimeType;
  final String? errorMessage;
}

class StorageCheckResult {
  StorageCheckResult({
    required this.hasEnoughSpace,
    required this.availableBytes,
    required this.requiredBytes,
  });

  final bool hasEnoughSpace;
  final int availableBytes;
  final int requiredBytes;
}

@HostApi()
abstract class MediaEngineHostApi {
  @async
  CompressionResult compressMedia(CompressionRequest request);

  void cancelTask(String taskId);

  StorageCheckResult checkStoragePreflight(int inputFileSizeBytes);

  DeviceThermalLevel getThermalLevel();

  /// Deletes all orphaned temporary files in aeroshrink_work/ and returns total bytes reclaimed.
  int cleanupAllTempFiles();
}

@FlutterApi()
abstract class MediaEngineProgressApi {
  void onProgress(String taskId, double progress); // 0.0 -> 1.0
  void onThermalLevelChanged(DeviceThermalLevel level);
}
