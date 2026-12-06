import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/core/generated/batch_queue_api.g.dart',
    kotlinOut:
        'android/app/src/main/kotlin/com/tbapp/aeroshrink/bridge/BatchQueueApi.g.kt',
    kotlinOptions: KotlinOptions(
      package: 'com.tbapp.aeroshrink.bridge',
      includeErrorClass: false,
    ),
    swiftOut: 'ios/Runner/Bridge/BatchQueueApi.g.swift',
    swiftOptions: SwiftOptions(
      includeErrorClass: false,
    ),
  ),
)
enum BatchMediaType {
  image,
  video,
  motionPhoto,
}

enum BatchPreset {
  maxClarity,
  smartBalance,
  ultraSave,
  targetSize,
  extractStillOnly,
}

enum BatchOutputFormat {
  autoOptimal,
  hevc,
  h264,
  heic,
  webp,
  jpeg,
}

enum BatchJobTrigger {
  manual,
  overnight,
  bedside,
}

enum BatchJobStatus {
  queued,
  running,
  paused,
  thermalPaused,
  awaitingTrash,
  completed,
  cancelled,
  failed,
}

enum BatchItemStatus {
  queued,
  running,
  committed,
  skippedNoGain,
  failed,
  cancelled,
}

enum BatchErrorCode {
  none,
  insufficientStorage,
  unsupportedCodec,
  corruptedInput,
  permissionDenied,
  cloudAssetNotDownloaded,
  hardwareEncoderBusy,
  outputValidationFailed,
  thermalThrottled,
  galleryCommitFailed,
  trashDenied,
  unknown,
}

enum BatchThermalState {
  nominal,
  fair,
  serious,
  critical,
}

enum TrashOutcomeStatus {
  trashed,
  userCancelled,
  requiresManualConfirmation,
  permissionDenied,
  nothingToTrash,
  failed,
}

enum SafetyNetTrashStatus {
  pending,
  trashed,
  partial,
  userCancelled,
  manualRequired,
}

class BatchItemInput {
  BatchItemInput({
    required this.itemId,
    required this.sourceUri,
    required this.displayName,
    required this.mediaType,
    required this.originalSizeBytes,
    this.albumName,
    this.creationTimeEpochMs,
    this.targetSizeBytes,
    this.maxDimensionPx,
    this.muteAudio = false,
  });

  final String itemId;
  final String sourceUri;
  final String displayName;
  final BatchMediaType mediaType;
  final int originalSizeBytes;
  final String? albumName;
  final int? creationTimeEpochMs;
  final int? targetSizeBytes;
  final int? maxDimensionPx;
  final bool muteAudio;
}

class EnqueueBatchRequest {
  EnqueueBatchRequest({
    required this.jobId,
    required this.trigger,
    required this.preset,
    required this.outputFormat,
    required this.stripPrivacyMetadata,
    required this.autoCommitToGallery,
    required this.items,
  });

  final String jobId;
  final BatchJobTrigger trigger;
  final BatchPreset preset;
  final BatchOutputFormat outputFormat;
  final bool stripPrivacyMetadata;
  final bool autoCommitToGallery;
  final List<BatchItemInput> items;
}

class BatchJobSnapshot {
  BatchJobSnapshot({
    required this.jobId,
    required this.trigger,
    required this.status,
    required this.createdAtEpochMs,
    required this.updatedAtEpochMs,
    required this.totalCount,
    required this.queuedCount,
    required this.runningCount,
    required this.committedCount,
    required this.skippedNoGainCount,
    required this.failedCount,
    required this.cancelledCount,
    required this.totalOriginalBytes,
    required this.totalCompressedBytes,
    required this.totalBytesSaved,
    required this.overallProgress,
    required this.currentThermalState,
    required this.thermalCooldownSecondsRemaining,
    required this.pendingTrashCount,
    required this.trashCompleted,
    this.lastErrorMessage,
  });

  final String jobId;
  final BatchJobTrigger trigger;
  final BatchJobStatus status;
  final int createdAtEpochMs;
  final int updatedAtEpochMs;
  final int totalCount;
  final int queuedCount;
  final int runningCount;
  final int committedCount;
  final int skippedNoGainCount;
  final int failedCount;
  final int cancelledCount;
  final int totalOriginalBytes;
  final int totalCompressedBytes;
  final int totalBytesSaved;
  final double overallProgress;
  final BatchThermalState currentThermalState;
  final int thermalCooldownSecondsRemaining;
  final int pendingTrashCount;
  final bool trashCompleted;
  final String? lastErrorMessage;
}

class BatchItemSnapshot {
  BatchItemSnapshot({
    required this.itemId,
    required this.jobId,
    required this.sourceUri,
    required this.displayName,
    required this.mediaType,
    required this.status,
    required this.errorCode,
    required this.originalSizeBytes,
    required this.compressedSizeBytes,
    required this.progress,
    this.committedUri,
    this.errorMessage,
  });

  final String itemId;
  final String jobId;
  final String sourceUri;
  final String displayName;
  final BatchMediaType mediaType;
  final BatchItemStatus status;
  final BatchErrorCode errorCode;
  final int originalSizeBytes;
  final int compressedSizeBytes;
  final double progress;
  final String? committedUri;
  final String? errorMessage;
}

class OvernightScheduleConfig {
  OvernightScheduleConfig({
    required this.enabled,
    this.windowStartHour = 23,
    this.windowStartMinute = 0,
    this.windowEndHour = 6,
    this.windowEndMinute = 0,
    this.minMediaAgeMonths = 3,
    this.preset = BatchPreset.smartBalance,
    this.outputFormat = BatchOutputFormat.autoOptimal,
    this.maxFilesPerNight = 200,
    this.minBatteryPercent = 20,
  });

  final bool enabled;
  final int windowStartHour;
  final int windowStartMinute;
  final int windowEndHour;
  final int windowEndMinute;
  final int minMediaAgeMonths;
  final BatchPreset preset;
  final BatchOutputFormat outputFormat;
  final int maxFilesPerNight;
  final int minBatteryPercent;
}

class BedsideModeStatus {
  BedsideModeStatus({
    required this.isActive,
    required this.isCharging,
    required this.batteryLevelPercent,
    required this.thermalState,
    required this.screenDimmed,
    required this.idleTimerDisabled,
    this.activeJobId,
    this.stopReason,
  });

  final bool isActive;
  final bool isCharging;
  final int batteryLevelPercent;
  final BatchThermalState thermalState;
  final bool screenDimmed;
  final bool idleTimerDisabled;
  final String? activeJobId;
  final String? stopReason;
}

class GalleryUriProbe {
  GalleryUriProbe({
    required this.uri,
    required this.exists,
    required this.sizeBytes,
  });

  /// Echo of the URI the caller asked about. Not rewritten to a canonical form.
  final String uri;
  final bool exists;
  final int sizeBytes;
}

class TrashOriginalsResult {
  TrashOriginalsResult({
    required this.jobId,
    required this.status,
    required this.requestedCount,
    required this.trashedCount,
    required this.skippedNonGalleryCount,
    required this.bytesMarkedForTrash,
    required this.trashExpiresAtEpochMs,
    this.message,
  });

  final String jobId;
  final TrashOutcomeStatus status;
  final int requestedCount;
  final int trashedCount;
  final int skippedNonGalleryCount;
  final int bytesMarkedForTrash;
  final int trashExpiresAtEpochMs;
  final String? message;
}

class SafetyNetRecord {
  SafetyNetRecord({
    required this.recordId,
    required this.jobId,
    required this.trigger,
    required this.createdAtEpochMs,
    required this.trashExpiresAtEpochMs,
    required this.filesCommitted,
    required this.filesTrashed,
    required this.filesSkippedNoGain,
    required this.filesFailed,
    required this.totalOriginalBytes,
    required this.totalCompressedBytes,
    required this.totalBytesSaved,
    required this.trashStatus,
  });

  final String recordId;
  final String jobId;
  final BatchJobTrigger trigger;
  final int createdAtEpochMs;
  final int trashExpiresAtEpochMs;
  final int filesCommitted;
  final int filesTrashed;
  final int filesSkippedNoGain;
  final int filesFailed;
  final int totalOriginalBytes;
  final int totalCompressedBytes;
  final int totalBytesSaved;
  final SafetyNetTrashStatus trashStatus;
}

class SafetyNetItemMapping {
  SafetyNetItemMapping({
    required this.mappingId,
    required this.jobId,
    required this.itemId,
    required this.originalUri,
    required this.compressedUri,
    required this.displayName,
    required this.originalSizeBytes,
    required this.compressedSizeBytes,
    required this.committedAtEpochMs,
    this.trashedAtEpochMs,
    this.trashExpiresAtEpochMs,
  });

  final String mappingId;
  final String jobId;
  final String itemId;
  final String originalUri;
  final String compressedUri;
  final String displayName;
  final int originalSizeBytes;
  final int compressedSizeBytes;
  final int committedAtEpochMs;
  final int? trashedAtEpochMs;
  final int? trashExpiresAtEpochMs;
}

@HostApi()
abstract class BatchQueueHostApi {
  @async
  BatchJobSnapshot enqueueBatch(EnqueueBatchRequest request);

  @async
  BatchJobSnapshot? getJobSnapshot(String jobId);

  @async
  List<BatchJobSnapshot> listActiveAndRecentJobs(int limit);

  @async
  List<BatchItemSnapshot> listJobItems(String jobId);

  @async
  void pauseJob(String jobId);

  @async
  void resumeJob(String jobId);

  @async
  void cancelJob(String jobId);

  @async
  List<BatchJobSnapshot> recoverAndResumeInterruptedJobs();

  /// Explicit user-confirmed OS Trash request for every pending original in the job.
  /// Never invoked automatically.
  @async
  TrashOriginalsResult requestTrashOriginals(String jobId);

  /// Live library probe. [exists] is false when the asset is missing, trashed,
  /// or empty. [sizeBytes] is 0 when the size cannot be proven.
  @async
  List<GalleryUriProbe> probeGalleryUris(List<String> uris);

  /// OS Trash for the selected original URIs of one job. Siblings not listed
  /// stay pending. Never deletes silently.
  @async
  TrashOriginalsResult requestTrashUris(String jobId, List<String> originalUris);

  @async
  List<SafetyNetRecord> listSafetyNetHistory(int limit);

  @async
  List<SafetyNetItemMapping> listSafetyNetMappings(String jobId);

  @async
  void configureOvernightShrink(OvernightScheduleConfig config);

  @async
  OvernightScheduleConfig getOvernightConfig();

  @async
  void cancelOvernightShrink();

  @async
  BedsideModeStatus startBedsideMode(String jobId);

  @async
  BedsideModeStatus stopBedsideMode(String reason);

  @async
  BedsideModeStatus getBedsideModeStatus();
}

@FlutterApi()
abstract class BatchQueueProgressApi {
  void onJobSnapshotUpdated(BatchJobSnapshot snapshot);

  void onItemProgressUpdated(
    String jobId,
    String itemId,
    double progress,
    BatchItemStatus status,
  );

  void onBedsideModeChanged(BedsideModeStatus status);

  void onTrashConfirmationRequired(String jobId, int pendingCount);
}
