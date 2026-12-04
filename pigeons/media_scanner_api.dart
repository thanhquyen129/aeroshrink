import 'package:pigeon/pigeon.dart';

// Uint8List is provided by Pigeon for binary thumbnail payloads.

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/core/generated/media_scanner_api.g.dart',
    kotlinOut:
        'android/app/src/main/kotlin/com/tbapp/aeroshrink/bridge/MediaScannerApi.g.kt',
    kotlinOptions: KotlinOptions(
      package: 'com.tbapp.aeroshrink.bridge',
      includeErrorClass: false,
    ),
    swiftOut: 'ios/Runner/Bridge/MediaScannerApi.g.swift',
    swiftOptions: SwiftOptions(
      includeErrorClass: false,
    ),
  ),
)
enum ScanMediaKind {
  image,
  video,
  motionPhoto,
  livePhoto,
  rawStill,
  screenshot,
  unknown,
}

enum LibraryAccessLevel {
  notDetermined,
  denied,
  restricted,
  limited,
  authorized,
}

enum ScanPreviewPreset {
  maxClarity,
  smartBalance,
  ultraSave,
}

enum ScanPreviewStatus {
  success,
  skippedNoGain,
  failed,
  cancelled,
}

class ScannedMediaHeader {
  ScannedMediaHeader({
    required this.assetId,
    required this.sourceUri,
    required this.displayName,
    required this.kind,
    required this.sizeBytes,
    required this.width,
    required this.height,
    required this.durationMs,
    required this.createdAtEpochMs,
    required this.isFavorite,
    required this.isCloudOnly,
    required this.sizeResolved,
    this.albumName,
    this.mimeType,
  });

  final String assetId;
  final String sourceUri;
  final String displayName;
  final ScanMediaKind kind;
  final int sizeBytes;
  final int width;
  final int height;
  final int durationMs;
  final int createdAtEpochMs;
  final bool isFavorite;
  final bool isCloudOnly;
  final bool sizeResolved;
  final String? albumName;
  final String? mimeType;
}

class LibraryScanSummary {
  LibraryScanSummary({
    required this.totalItems,
    required this.totalBytes,
    required this.scanDurationMs,
    required this.scannedAtEpochMs,
    required this.accessLevel,
    this.limitedSelectionCount,
  });

  final int totalItems;
  final int totalBytes;
  final int scanDurationMs;
  final int scannedAtEpochMs;
  final LibraryAccessLevel accessLevel;
  final int? limitedSelectionCount;
}

class ThumbnailRequest {
  ThumbnailRequest({
    required this.assetId,
    this.maxEdgePx = 256,
  });

  final String assetId;
  final int maxEdgePx;
}

class ThumbnailResult {
  ThumbnailResult({
    required this.assetId,
    required this.width,
    required this.height,
    this.jpegBytes,
  });

  final String assetId;
  final Uint8List? jpegBytes;
  final int width;
  final int height;
}

class PreviewRequest {
  PreviewRequest({
    required this.assetId,
    required this.kind,
    required this.preset,
    this.videoSampleDurationMs = 3000,
  });

  final String assetId;
  final ScanMediaKind kind;
  final ScanPreviewPreset preset;
  final int videoSampleDurationMs;
}

class PreviewResult {
  PreviewResult({
    required this.assetId,
    required this.status,
    required this.originalSizeBytes,
    required this.compressedSizeBytes,
    required this.savedRatio,
    this.beforeDisplayPath,
    this.afterTempPath,
    this.errorMessage,
  });

  final String assetId;
  final ScanPreviewStatus status;
  final String? beforeDisplayPath;
  final String? afterTempPath;
  final int originalSizeBytes;
  final int compressedSizeBytes;
  final double savedRatio;
  final String? errorMessage;
}

class PreviewTextureHandle {
  PreviewTextureHandle({required this.textureId});

  final int textureId;
}

@HostApi()
abstract class MediaScannerHostApi {
  @async
  LibraryAccessLevel requestLibraryAccess();

  LibraryAccessLevel getLibraryAccessLevel();

  @async
  LibraryAccessLevel openLimitedLibraryPicker();

  /// Phase-1 header scan into native in-memory cache. Returns summary only.
  @async
  LibraryScanSummary scanLibraryHeaders();

  /// Chunked pull of raw headers (default Dart limit = 500).
  List<ScannedMediaHeader> fetchHeaderChunk(int offset, int limit);

  /// Phase-2 size enrichment for prioritized asset IDs (iOS PHAssetResource batches).
  @async
  List<ScannedMediaHeader> enrichHeaderSizes(List<String> assetIds);

  @async
  List<ThumbnailResult> loadThumbnails(List<ThumbnailRequest> requests);

  @async
  PreviewResult prepareBeforeAfterPreview(PreviewRequest request);

  void cancelPreview(String assetId);

  int cleanupPreviewTemps();

  PreviewTextureHandle createPreviewTexture();

  void setPreviewTextureSource(int textureId, String absolutePath);

  void playPreviewTexture(int textureId);

  void pausePreviewTexture(int textureId);

  void disposePreviewTexture(int textureId);
}

@FlutterApi()
abstract class MediaScannerProgressApi {
  void onScanProgress(double progress, int itemsIndexed);

  void onAccessLevelChanged(LibraryAccessLevel level);
}
