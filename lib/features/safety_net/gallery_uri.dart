/// Canonical key for comparing gallery URIs without a native call.
///
/// Android volume aliases (`external` and `external_primary`) share one key.
/// iOS scanner URIs (`phasset://local-id`) share a key with the raw local id.
String galleryUriKey(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';
  final cut = trimmed.split('?').first.split('#').first;
  final lower = cut.toLowerCase();
  const photoPrefix = 'phasset://';
  if (lower.startsWith(photoPrefix)) {
    return cut.substring(photoPrefix.length);
  }
  const external = 'content://media/external/';
  const primary = 'content://media/external_primary/';
  String? path;
  if (lower.startsWith(primary)) {
    path = cut.substring(primary.length);
  } else if (lower.startsWith(external)) {
    path = cut.substring(external.length);
  }
  if (path != null) {
    final segments = path.split('/').where((part) => part.isNotEmpty).toList();
    if (segments.length >= 2 && int.tryParse(segments.last) != null) {
      return 'media:${segments.first.toLowerCase()}:${segments.last}';
    }
  }
  return cut;
}

bool galleryUrisMatch(String a, String b) => galleryUriKey(a) == galleryUriKey(b);
