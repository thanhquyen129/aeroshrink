import 'package:aeroshrink/core/generated/media_scanner_api.g.dart';
import 'package:aeroshrink/features/bloat_radar/bloat_score.dart';
import 'package:aeroshrink/features/bloat_radar/bloat_sort.dart';
import 'package:flutter_test/flutter_test.dart';

ScoredMediaItem _item({
  required String id,
  required int sizeBytes,
  required double score,
  required int createdAtEpochMs,
}) {
  return ScoredMediaItem(
    header: ScannedMediaHeader(
      assetId: id,
      sourceUri: 'uri://$id',
      displayName: id,
      kind: ScanMediaKind.image,
      sizeBytes: sizeBytes,
      width: 1000,
      height: 1000,
      durationMs: 0,
      createdAtEpochMs: createdAtEpochMs,
      isFavorite: false,
      isCloudOnly: false,
      sizeResolved: true,
    ),
    bloatScore: score,
  );
}

void main() {
  final items = [
    _item(id: 'b', sizeBytes: 50, score: 40, createdAtEpochMs: 200),
    _item(id: 'a', sizeBytes: 100, score: 80, createdAtEpochMs: 100),
    _item(id: 'c', sizeBytes: 100, score: 80, createdAtEpochMs: 300),
  ];

  test('mostBloated sorts by score desc then assetId', () {
    final sorted = sortScoredItems(items, BloatSortMode.mostBloated);
    expect(sorted.map((e) => e.assetId).toList(), ['a', 'c', 'b']);
  });

  test('sizeLargeToSmall sorts by size desc then assetId', () {
    final sorted = sortScoredItems(items, BloatSortMode.sizeLargeToSmall);
    expect(sorted.map((e) => e.assetId).toList(), ['a', 'c', 'b']);
  });

  test('sizeSmallToLarge sorts by size asc then assetId', () {
    final sorted = sortScoredItems(items, BloatSortMode.sizeSmallToLarge);
    expect(sorted.map((e) => e.assetId).toList(), ['b', 'a', 'c']);
  });

  test('dateOldestFirst sorts by createdAt asc then assetId', () {
    final sorted = sortScoredItems(items, BloatSortMode.dateOldestFirst);
    expect(sorted.map((e) => e.assetId).toList(), ['a', 'b', 'c']);
  });

  test('dateNewestFirst sorts by createdAt desc then assetId', () {
    final sorted = sortScoredItems(items, BloatSortMode.dateNewestFirst);
    expect(sorted.map((e) => e.assetId).toList(), ['c', 'b', 'a']);
  });
}
