import '../core/generated/batch_queue_api.g.dart';
import '../core/generated/billing_api.g.dart';
import '../core/generated/media_engine_api.g.dart';
import '../core/generated/media_scanner_api.g.dart';
import 'aeroshrink_l10n_data.g.dart';

/// Maps typed engine/store codes and known English leaks onto pack `err*` keys.
class AeroShrinkErrorMapper {
  const AeroShrinkErrorMapper._();

  static final Map<String, String> _englishToKey = <String, String>{
    for (final key in AeroShrinkL10nData.keys)
      if (key.startsWith('err') || key.startsWith('preview'))
        AeroShrinkL10nData.table('en')[key]!: key,
    'Store is unreachable. Lifetime status was not changed.':
        'errBillingStoreUnreachable',
    'Store confirmed the Lifetime purchase is no longer owned.':
        'errBillingNotOwned',
    'Lifetime purchase was revoked or refunded.': 'errBillingRevoked',
    'Payment is pending. Lifetime stays locked until the store acknowledges it.':
        'errBillingPending',
    'Payment is pending. Lifetime stays locked until the store confirms it.':
        'errBillingPending',
    'Purchase cancelled.': 'errBillingCancelled',
    'Lifetime product is not available from the store.':
        'errBillingProductMissing',
    'Purchase screen is no longer available.': 'errBillingScreenUnavailable',
    'Asset not in index.': 'errAssetNotFound',
    'Preview failed': 'previewFailed',
    'Preview unavailable': 'previewUnavailable',
    'hardwareEncoderBusy': 'errEncoderBusy',
    'insufficientStorage': 'errInsufficientStorage',
    'unsupportedCodec': 'errUnsupportedCodec',
    'corruptedInput': 'errCorruptedOrEmpty',
    'permissionDenied': 'errPermissionDenied',
    'cloudAssetNotDownloaded': 'errCloudNotDownloaded',
    'outputValidationFailed': 'errValidationFailed',
    'thermalThrottled': 'errThermalPaused',
    'galleryCommitFailed': 'errGalleryCommitFailed',
    'trashDenied': 'errPermissionDenied',
  };

  static String? billing({
    required AeroShrinkStrings strings,
    required BillingErrorCode code,
    required BillingPurchaseState state,
    String? raw,
  }) {
    final matched = _match(raw);
    if (matched != null) return strings.text(matched);
    switch (code) {
      case BillingErrorCode.storeUnavailable:
      case BillingErrorCode.networkUnavailable:
        return strings.errBillingStoreUnreachable;
      case BillingErrorCode.productNotFound:
        return strings.errBillingProductMissing;
      case BillingErrorCode.userCancelled:
        return strings.errBillingCancelled;
      case BillingErrorCode.pending:
        return strings.errBillingPending;
      case BillingErrorCode.verificationFailed:
        return strings.errBillingRevoked;
      case BillingErrorCode.unknown:
        return strings.errGeneric;
      case BillingErrorCode.none:
        if (state == BillingPurchaseState.refunded) {
          return strings.errBillingRevoked;
        }
        if (raw == null || raw.trim().isEmpty) return null;
        return strings.errGeneric;
    }
  }

  static String compression({
    required AeroShrinkStrings strings,
    required CompressionErrorCode code,
    CompressionStatus? status,
    String? raw,
  }) {
    if (status == CompressionStatus.skippedNoGain) return strings.errNoGain;
    if (status == CompressionStatus.cancelled) return strings.errCancelled;
    if (status == CompressionStatus.thermalPaused) return strings.errThermalPaused;
    final matched = _match(raw);
    switch (code) {
      case CompressionErrorCode.insufficientStorage:
        return strings.errInsufficientStorage;
      case CompressionErrorCode.unsupportedCodec:
        return strings.errUnsupportedCodec;
      case CompressionErrorCode.corruptedInput:
        return strings.errCorruptedOrEmpty;
      case CompressionErrorCode.permissionDenied:
        return strings.errPermissionDenied;
      case CompressionErrorCode.cloudAssetNotDownloaded:
        return strings.errCloudNotDownloaded;
      case CompressionErrorCode.hardwareEncoderBusy:
        return strings.errEncoderBusy;
      case CompressionErrorCode.outputValidationFailed:
        return strings.errValidationFailed;
      case CompressionErrorCode.thermalThrottled:
        return strings.errThermalPaused;
      case CompressionErrorCode.none:
      case CompressionErrorCode.unknown:
        if (matched != null) return strings.text(matched);
        if (raw == null || raw.trim().isEmpty) return strings.errGeneric;
        return strings.errGeneric;
    }
  }

  static String batch({
    required AeroShrinkStrings strings,
    required BatchErrorCode code,
    String? raw,
  }) {
    final matched = _match(raw);
    switch (code) {
      case BatchErrorCode.insufficientStorage:
        return strings.errInsufficientStorage;
      case BatchErrorCode.unsupportedCodec:
        return strings.errUnsupportedCodec;
      case BatchErrorCode.corruptedInput:
        return strings.errCorruptedOrEmpty;
      case BatchErrorCode.permissionDenied:
      case BatchErrorCode.trashDenied:
        return strings.errPermissionDenied;
      case BatchErrorCode.cloudAssetNotDownloaded:
        return strings.errCloudNotDownloaded;
      case BatchErrorCode.hardwareEncoderBusy:
        return strings.errEncoderBusy;
      case BatchErrorCode.outputValidationFailed:
        return strings.errValidationFailed;
      case BatchErrorCode.thermalThrottled:
        return strings.errThermalPaused;
      case BatchErrorCode.galleryCommitFailed:
        return strings.errGalleryCommitFailed;
      case BatchErrorCode.none:
      case BatchErrorCode.unknown:
        if (matched != null) return strings.text(matched);
        return strings.errGeneric;
    }
  }

  static String preview({
    required AeroShrinkStrings strings,
    ScanPreviewStatus? status,
    String? raw,
  }) {
    final lower = (raw ?? '').toLowerCase();
    if (lower.contains('timeout')) return strings.errPreviewTimeout;
    final matched = _match(raw);
    if (matched != null) return strings.text(matched);
    if (status == ScanPreviewStatus.skippedNoGain) return strings.errNoGain;
    if (raw == null || raw.trim().isEmpty) {
      return status == ScanPreviewStatus.failed
          ? strings.previewFailed
          : strings.previewUnavailable;
    }
    return status == ScanPreviewStatus.failed
        ? strings.previewFailed
        : strings.errGeneric;
  }

  /// Last-resort UI string. Never returns the raw English leak.
  static String sanitize(AeroShrinkStrings strings, String raw) {
    return strings.text(faultKeyForThrown(raw));
  }

  /// Key for a native/Dart failure. Known engine and queue failures keep a
  /// specific `err*` key. A duplicate `batch_items.item_id` is one of those.
  static String faultKeyForThrown(Object error) {
    final raw = error.toString();
    final matched = _match(raw);
    if (matched != null) return matched;
    final lower = raw.toLowerCase();
    if (lower.contains('unique constraint failed: batch_items.item_id') ||
        lower.contains('sqlite_constraint_primarykey')) {
      return 'errGalleryCommitFailed';
    }
    if (lower.contains('insufficient storage') ||
        lower.contains('no space left') ||
        lower.contains('enospc') ||
        lower.contains('not enough space')) {
      return 'errInsufficientStorage';
    }
    if (lower.contains('drifted') || lower.contains('output validation')) {
      return 'errValidationFailed';
    }
    if (lower.contains('permission denied') ||
        lower.contains('access_media_location') ||
        lower.contains('access original')) {
      return 'errPermissionDenied';
    }
    if (lower.contains('hardware video encoder') ||
        lower.contains('hardwareencoderbusy')) {
      return 'errEncoderBusy';
    }
    if (lower.contains('cloud') && lower.contains('not downloaded')) {
      return 'errCloudNotDownloaded';
    }
    return 'errGeneric';
  }

  static String? _match(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final exact = _englishToKey[trimmed];
    if (exact != null) return exact;
    String? bestKey;
    var bestLength = 0;
    for (final entry in _englishToKey.entries) {
      if (entry.key.length < 20) continue;
      if (trimmed.contains(entry.key) && entry.key.length > bestLength) {
        bestKey = entry.value;
        bestLength = entry.key.length;
      }
    }
    return bestKey;
  }
}
