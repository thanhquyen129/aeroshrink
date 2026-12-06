import '../../core/generated/batch_queue_api.g.dart';
import 'gallery_uri.dart';

/// Originals that are safe to offer for OS Trash.
///
/// A row is included only when all three conditions hold:
/// 1. The original is still present in the library.
/// 2. The compressed copy is still present and its measured size is greater than 0.
/// 3. The original is not part of a batch that is still queued or running.
List<SafetyNetItemMapping> selectReclaimableOriginals({
  required List<SafetyNetItemMapping> mappings,
  required List<GalleryUriProbe> probes,
  required Set<String> activeSourceUris,
}) {
  final probesByKey = <String, GalleryUriProbe>{};
  for (final probe in probes) {
    probesByKey[galleryUriKey(probe.uri)] = probe;
  }
  final activeKeys = <String>{
    for (final uri in activeSourceUris) galleryUriKey(uri),
  };
  final selected = <SafetyNetItemMapping>[];
  for (final mapping in mappings) {
    if (mapping.trashedAtEpochMs != null) continue;
    if (activeKeys.contains(galleryUriKey(mapping.originalUri))) continue;
    final original = probesByKey[galleryUriKey(mapping.originalUri)];
    final compressed = probesByKey[galleryUriKey(mapping.compressedUri)];
    if (original == null || !original.exists) continue;
    if (compressed == null || !compressed.exists || compressed.sizeBytes <= 0) {
      continue;
    }
    selected.add(mapping);
  }
  return selected;
}
