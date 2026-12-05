/// Fair Free tier rules. Enforcement for batch size and Bloat Radar bulk
/// stays in Flutter. Overnight / Bedside are also checked natively.
abstract final class FreemiumGate {
  static const int freeBatchLimit = 5;
  static const String lifetimeProductId = 'com.tbapp.aeroshrink.lifetime';

  static int maxSingleItemSizeBytes(Iterable<int> sizes) {
    var maxSize = 0;
    for (final size in sizes) {
      if (size > maxSize) maxSize = size;
    }
    return maxSize;
  }

  static FreemiumDecision evaluateBatch({
    required bool isLifetimeUnlocked,
    required int fileCount,
    required bool requestsOvernight,
  }) {
    if (fileCount <= 0) {
      return const FreemiumDecision.allowed();
    }
    if (!isLifetimeUnlocked && requestsOvernight) {
      return const FreemiumDecision.blocked(FreemiumBlockReason.overnight);
    }
    if (!isLifetimeUnlocked && fileCount > freeBatchLimit) {
      return const FreemiumDecision.blocked(FreemiumBlockReason.batchLimit);
    }
    return const FreemiumDecision.allowed();
  }

  static bool bulkSelectionRequiresLifetime({
    required bool isLifetimeUnlocked,
    required int matchingCount,
  }) {
    return !isLifetimeUnlocked && matchingCount > freeBatchLimit;
  }
}

enum FreemiumBlockReason { batchLimit, overnight }

class FreemiumDecision {
  const FreemiumDecision.allowed()
      : allowed = true,
        reason = null;

  const FreemiumDecision.blocked(this.reason) : allowed = false;

  final bool allowed;
  final FreemiumBlockReason? reason;
}

class ShrinkBlocked implements Exception {
  const ShrinkBlocked(this.reason);

  final FreemiumBlockReason reason;
}

class StoragePreflightBlocked implements Exception {
  const StoragePreflightBlocked({
    required this.availableBytes,
    required this.requiredBytes,
    required this.probedBytes,
  });

  final int availableBytes;
  final int requiredBytes;
  final int probedBytes;
}

enum BulkSelectionResult { applied, lifetimeRequired }
