import '../../core/generated/batch_queue_api.g.dart';
import '../../core/generated/media_scanner_api.g.dart';
import 'bloat_score.dart';

/// Zero-cost mapping between scanner headers and Phase-2 batch queue contracts.
/// Enum names mirror `batch_queue_api.dart` / `media_engine_api.dart` intentionally.
BatchMediaType mapScanKindToBatchMediaType(ScanMediaKind kind) {
  return switch (kind) {
    ScanMediaKind.video => BatchMediaType.video,
    ScanMediaKind.motionPhoto || ScanMediaKind.livePhoto =>
      BatchMediaType.motionPhoto,
    ScanMediaKind.image ||
    ScanMediaKind.rawStill ||
    ScanMediaKind.screenshot ||
    ScanMediaKind.unknown =>
      BatchMediaType.image,
  };
}

BatchPreset mapPreviewPresetToBatchPreset(ScanPreviewPreset preset) {
  return switch (preset) {
    ScanPreviewPreset.maxClarity => BatchPreset.maxClarity,
    ScanPreviewPreset.smartBalance => BatchPreset.smartBalance,
    ScanPreviewPreset.ultraSave => BatchPreset.ultraSave,
  };
}

int _batchItemSerial = 0;

/// Queue row id. `batch_items.item_id` is a global primary key, so a second
/// shrink of the same asset must not reuse [ScoredMediaItem.assetId].
String newBatchItemId(String assetId) {
  _batchItemSerial = (_batchItemSerial + 1) & 0xFFFF;
  final micros = DateTime.now().microsecondsSinceEpoch.toRadixString(16);
  final serial = _batchItemSerial.toRadixString(16).padLeft(4, '0');
  final hash = assetId.hashCode.toUnsigned(32).toRadixString(16).padLeft(8, '0');
  final id = 'it$micros$serial$hash';
  if (id.length <= 64) return id;
  return id.substring(id.length - 64);
}

BatchItemInput mapScoredToBatchItem(ScoredMediaItem item) {
  return BatchItemInput(
    itemId: newBatchItemId(item.assetId),
    sourceUri: item.header.sourceUri,
    displayName: item.header.displayName,
    mediaType: mapScanKindToBatchMediaType(item.header.kind),
    originalSizeBytes: item.header.sizeBytes,
    albumName: item.header.albumName,
    creationTimeEpochMs: item.header.createdAtEpochMs > 0
        ? item.header.createdAtEpochMs
        : null,
  );
}
