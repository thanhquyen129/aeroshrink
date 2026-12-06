/// Inclusive asset ids for a one-column media list.
///
/// A single column has no row stride. The span is
/// `min(anchor, current)` through `max(anchor, current)`.
/// Indexes outside `0 .. itemCount - 1` are clamped.
List<String> assetIdsInColumnRange({
  required int itemCount,
  required int anchorIndex,
  required int currentIndex,
  required String Function(int index) idAt,
}) {
  if (itemCount <= 0) {
    return const <String>[];
  }
  final last = itemCount - 1;
  final anchor = anchorIndex.clamp(0, last);
  final current = currentIndex.clamp(0, last);
  final start = anchor < current ? anchor : current;
  final end = anchor > current ? anchor : current;
  return List<String>.generate(
    end - start + 1,
    (offset) => idAt(start + offset),
    growable: false,
  );
}
