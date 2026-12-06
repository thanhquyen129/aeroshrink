import 'package:aeroshrink/core/generated/media_scanner_api.g.dart';
import 'package:aeroshrink/features/bloat_radar/bloat_score.dart';
import 'package:aeroshrink/features/bloat_radar/scan_batch_mapper.dart';
import 'package:aeroshrink/l10n/aeroshrink_error_mapper.dart';
import 'package:aeroshrink/l10n/aeroshrink_strings.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('shrinking the same asset again does not reuse batch_items.item_id', () {
    final scored = ScoredMediaItem(
      header: ScannedMediaHeader(
        assetId: 'content-1118',
        sourceUri: 'content://media/external/video/media/1118',
        displayName: 'clip.mp4',
        kind: ScanMediaKind.video,
        sizeBytes: 111800000,
        width: 1920,
        height: 1080,
        durationMs: 20000,
        createdAtEpochMs: 1700000000000,
        isFavorite: false,
        isCloudOnly: false,
        sizeResolved: true,
      ),
      bloatScore: 80,
    );

    final first = mapScoredToBatchItem(scored);
    final second = mapScoredToBatchItem(scored);

    expect(first.itemId, isNot(scored.assetId));
    expect(second.itemId, isNot(first.itemId));
    expect(first.sourceUri, scored.header.sourceUri);
    expect(second.sourceUri, scored.header.sourceUri);
    expect(RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(first.itemId), isTrue);
    expect(RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(second.itemId), isTrue);
  });

  test('queue primary-key failure is not swallowed as errGeneric', () {
    const raw = 'PlatformException(ExecutionException, '
        'android.database.sqlite.SQLiteConstraintException: '
        'UNIQUE constraint failed: batch_items.item_id '
        '(code 1555 SQLITE_CONSTRAINT_PRIMARYKEY[1555]), null)';
    for (final tag in const ['vi', 'en', 'ja']) {
      final strings = AeroShrinkStrings(tag);
      final key = AeroShrinkErrorMapper.faultKeyForThrown(raw);
      expect(key, 'errGalleryCommitFailed');
      expect(
        AeroShrinkErrorMapper.sanitize(strings, raw),
        strings.errGalleryCommitFailed,
      );
      expect(strings.errGalleryCommitFailed, isNot(strings.errGeneric));
    }
  });

  test('missing ACCESS_MEDIA_LOCATION is not swallowed as errGeneric', () {
    const raw = 'java.lang.UnsupportedOperationException: '
        'Caller must hold ACCESS_MEDIA_LOCATION permission to access original';
    const strings = AeroShrinkStrings('vi');
    expect(
      AeroShrinkErrorMapper.faultKeyForThrown(raw),
      'errPermissionDenied',
    );
    expect(
      AeroShrinkErrorMapper.sanitize(strings, raw),
      isNot(strings.errGeneric),
    );
  });
}
