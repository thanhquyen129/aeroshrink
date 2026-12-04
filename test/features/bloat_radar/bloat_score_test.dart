import 'package:aeroshrink/core/generated/media_scanner_api.g.dart';
import 'package:aeroshrink/features/bloat_radar/bloat_score.dart';
import 'package:flutter_test/flutter_test.dart';

ScannedMediaHeader _header({
  required String id,
  required ScanMediaKind kind,
  required int sizeBytes,
  int width = 1920,
  int height = 1080,
  int durationMs = 0,
  int createdAtEpochMs = 0,
}) {
  return ScannedMediaHeader(
    assetId: id,
    sourceUri: 'uri://$id',
    displayName: id,
    kind: kind,
    sizeBytes: sizeBytes,
    width: width,
    height: height,
    durationMs: durationMs,
    createdAtEpochMs: createdAtEpochMs,
    isFavorite: false,
    isCloudOnly: false,
    sizeResolved: true,
  );
}

void main() {
  final calc = BloatScoreCalculator();

  test('scores clamp to 0..100', () {
    final tiny = calc.score(
      _header(id: 'tiny', kind: ScanMediaKind.image, sizeBytes: 100),
    );
    final huge = calc.score(
      _header(
        id: 'huge',
        kind: ScanMediaKind.video,
        sizeBytes: 900 * 1024 * 1024,
        width: 3840,
        height: 2160,
        durationMs: 5000,
      ),
    );
    expect(tiny, inInclusiveRange(0.0, 100.0));
    expect(huge, inInclusiveRange(0.0, 100.0));
  });

  test('200MB 4K video outranks few-hundred-KB screenshot', () {
    final video = calc.score(
      _header(
        id: 'v',
        kind: ScanMediaKind.video,
        sizeBytes: 200 * 1024 * 1024,
        width: 3840,
        height: 2160,
        durationMs: 20000,
      ),
    );
    final shot = calc.score(
      _header(
        id: 's',
        kind: ScanMediaKind.screenshot,
        sizeBytes: 400 * 1024,
        width: 1170,
        height: 2532,
      ),
    );
    expect(video, greaterThan(shot));
  });

  test('mostBloated bucket sorts by score then size', () {
    final scored = calc.scoreAll([
      _header(
        id: 'a',
        kind: ScanMediaKind.video,
        sizeBytes: 200 * 1024 * 1024,
        width: 3840,
        height: 2160,
        durationMs: 15000,
      ),
      _header(
        id: 'b',
        kind: ScanMediaKind.screenshot,
        sizeBytes: 400 * 1024,
        width: 1170,
        height: 2532,
      ),
      _header(
        id: 'c',
        kind: ScanMediaKind.image,
        sizeBytes: 2 * 1024 * 1024,
        width: 4000,
        height: 3000,
      ),
    ]);
    final bucket = calc.bucket(scored, BloatBucketId.mostBloated);
    expect(bucket.first.assetId, 'a');
    expect(bucket.last.assetId, isNot('a'));
  });

  test('heavy video bucket filters >100MB', () {
    final scored = calc.scoreAll([
      _header(
        id: 'big',
        kind: ScanMediaKind.video,
        sizeBytes: 120 * 1024 * 1024,
        durationMs: 60000,
      ),
      _header(
        id: 'small',
        kind: ScanMediaKind.video,
        sizeBytes: 20 * 1024 * 1024,
        durationMs: 60000,
      ),
    ]);
    final bucket =
        calc.bucket(scored, BloatBucketId.heavyVideosOver100Mb);
    expect(bucket.map((e) => e.assetId), ['big']);
  });
}
