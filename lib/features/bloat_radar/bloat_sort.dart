import 'bloat_score.dart';

/// Dart-only Bloat Radar sort modes (no Pigeon changes).
enum BloatSortMode {
  /// Default — highest bloat score first.
  mostBloated,

  /// Largest files first.
  sizeLargeToSmall,

  /// Smallest files first.
  sizeSmallToLarge,

  /// Oldest capture date first.
  dateOldestFirst,

  /// Newest capture date first.
  dateNewestFirst,
}

/// Deterministic sort with [ScoredMediaItem.assetId] as stable tie-breaker.
List<ScoredMediaItem> sortScoredItems(
  List<ScoredMediaItem> items,
  BloatSortMode mode,
) {
  final copy = List<ScoredMediaItem>.of(items);
  copy.sort((a, b) {
    final primary = switch (mode) {
      BloatSortMode.mostBloated => b.bloatScore.compareTo(a.bloatScore),
      BloatSortMode.sizeLargeToSmall => b.sizeBytes.compareTo(a.sizeBytes),
      BloatSortMode.sizeSmallToLarge => a.sizeBytes.compareTo(b.sizeBytes),
      BloatSortMode.dateOldestFirst =>
        a.header.createdAtEpochMs.compareTo(b.header.createdAtEpochMs),
      BloatSortMode.dateNewestFirst =>
        b.header.createdAtEpochMs.compareTo(a.header.createdAtEpochMs),
    };
    if (primary != 0) return primary;
    return a.assetId.compareTo(b.assetId);
  });
  return copy;
}
