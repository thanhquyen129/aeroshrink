import 'dart:math' as math;

import '../../core/generated/media_scanner_api.g.dart';

/// Single source of truth for Bloat Score ranking (0.0 .. 100.0) and Smart Buckets.
/// Native scanners only supply raw headers; scoring never lives in Pigeon contracts.
enum BloatBucketId {
  mostBloated,
  heavyVideosOver100Mb,
  rawOr48Mp,
  motionOrLive,
  screenshots,
  olderThanSixMonths,
}

class ScoredMediaItem {
  const ScoredMediaItem({
    required this.header,
    required this.bloatScore,
  });

  final ScannedMediaHeader header;
  final double bloatScore;

  String get assetId => header.assetId;
  int get sizeBytes => header.sizeBytes;
}

class LibraryHeadline {
  const LibraryHeadline({
    required this.totalBytes,
    required this.estimatedReclaimableBytes,
  });

  final int totalBytes;
  final int estimatedReclaimableBytes;
}

class BloatScoreCalculator {
  static const int heavyVideoThresholdBytes = 100 * 1024 * 1024;
  static const int selectAllMinBytes = 50 * 1024 * 1024;
  static const int sixMonthsMs = 183 * 24 * 60 * 60 * 1000;

  /// Efficient HEVC baseline bits/sec by long-edge resolution bucket.
  static const Map<int, double> _hevcBaselineBps = <int, double>{
    720: 2.5e6,
    1080: 4.5e6,
    2160: 12.0e6,
    4320: 28.0e6,
  };

  double score(ScannedMediaHeader header) {
    final kind = header.kind;
    final size = math.max(header.sizeBytes, 0);
    if (size <= 0) {
      return 0.0;
    }

    final wasteRatioScore = switch (kind) {
      ScanMediaKind.video => _videoWasteRatioScore(header),
      ScanMediaKind.motionPhoto || ScanMediaKind.livePhoto =>
        _imageWasteRatioScore(header) + 12.0,
      ScanMediaKind.rawStill => _imageWasteRatioScore(header) + 20.0,
      ScanMediaKind.screenshot => _imageWasteRatioScore(header) + 15.0,
      ScanMediaKind.image => _imageWasteRatioScore(header) +
          (_megapixels(header) >= 48.0 ? 10.0 : 0.0),
      ScanMediaKind.unknown => _imageWasteRatioScore(header),
    };

    final absoluteWeight = _absoluteSizeWeight(size);
    // Combine wastefulness with absolute footprint so a 200 MB 4K clip always
    // outranks a few-hundred-KB noisy PNG screenshot.
    final combined = (wasteRatioScore * 0.55) + (absoluteWeight * 0.45);
    return combined.clamp(0.0, 100.0);
  }

  List<ScoredMediaItem> scoreAll(Iterable<ScannedMediaHeader> headers) {
    return headers
        .map((h) => ScoredMediaItem(header: h, bloatScore: score(h)))
        .toList(growable: false);
  }

  List<ScoredMediaItem> bucket(
    List<ScoredMediaItem> scored,
    BloatBucketId id, {
    int? nowEpochMs,
  }) {
    final now = nowEpochMs ?? DateTime.now().millisecondsSinceEpoch;
    Iterable<ScoredMediaItem> filtered;
    switch (id) {
      case BloatBucketId.mostBloated:
        filtered = scored;
      case BloatBucketId.heavyVideosOver100Mb:
        filtered = scored.where(
          (s) =>
              s.header.kind == ScanMediaKind.video &&
              s.sizeBytes > heavyVideoThresholdBytes,
        );
      case BloatBucketId.rawOr48Mp:
        filtered = scored.where(
          (s) =>
              s.header.kind == ScanMediaKind.rawStill ||
              _megapixels(s.header) >= 48.0,
        );
      case BloatBucketId.motionOrLive:
        filtered = scored.where(
          (s) =>
              s.header.kind == ScanMediaKind.motionPhoto ||
              s.header.kind == ScanMediaKind.livePhoto,
        );
      case BloatBucketId.screenshots:
        filtered = scored.where(
          (s) => s.header.kind == ScanMediaKind.screenshot,
        );
      case BloatBucketId.olderThanSixMonths:
        filtered = scored.where(
          (s) =>
              s.header.createdAtEpochMs > 0 &&
              (now - s.header.createdAtEpochMs) >= sixMonthsMs,
        );
    }
    final list = filtered.toList()
      ..sort((a, b) {
        final byScore = b.bloatScore.compareTo(a.bloatScore);
        if (byScore != 0) return byScore;
        return b.sizeBytes.compareTo(a.sizeBytes);
      });
    return list;
  }

  LibraryHeadline headline(List<ScoredMediaItem> scored) {
    var total = 0;
    var reclaim = 0;
    for (final item in scored) {
      total += item.sizeBytes;
      reclaim += _expectedReclaimBytes(item.header);
    }
    return LibraryHeadline(
      totalBytes: total,
      estimatedReclaimableBytes: reclaim,
    );
  }

  double _videoWasteRatioScore(ScannedMediaHeader header) {
    final durationSec = math.max(header.durationMs / 1000.0, 1.0);
    final bytesPerSecond = header.sizeBytes / durationSec;
    final baseline = _hevcBaselineFor(header);
    final ratio = bytesPerSecond / baseline;
    // ratio 1.0 => efficient (~35), ratio 4.0+ => near 100
    return ((ratio - 0.6) / 3.4 * 100.0).clamp(0.0, 100.0);
  }

  double _imageWasteRatioScore(ScannedMediaHeader header) {
    final mp = math.max(_megapixels(header), 0.5);
    final bytesPerMp = header.sizeBytes / mp;
    // Efficient JPEG ~150KB/MP; bloated PNG/RAW >> 1MB/MP
    final ratio = bytesPerMp / (150.0 * 1024.0);
    return ((ratio - 0.5) / 8.0 * 100.0).clamp(0.0, 100.0);
  }

  double _absoluteSizeWeight(int sizeBytes) {
    // Log-scaled so 200MB lands near the top while tiny files stay low.
    final mb = sizeBytes / (1024.0 * 1024.0);
    if (mb <= 0) return 0.0;
    final logScore = (math.log(mb + 1) / math.log(512 + 1)) * 100.0;
    return logScore.clamp(0.0, 100.0);
  }

  double _hevcBaselineFor(ScannedMediaHeader header) {
    final longEdge = math.max(header.width, header.height);
    if (longEdge >= 4000) return _hevcBaselineBps[4320]!;
    if (longEdge >= 2000) return _hevcBaselineBps[2160]!;
    if (longEdge >= 1400) return _hevcBaselineBps[1080]!;
    return _hevcBaselineBps[720]!;
  }

  double _megapixels(ScannedMediaHeader header) {
    final w = header.width;
    final h = header.height;
    if (w <= 0 || h <= 0) return 0.5;
    return (w * h) / 1e6;
  }

  int _expectedReclaimBytes(ScannedMediaHeader header) {
    final factor = switch (header.kind) {
      ScanMediaKind.video => 0.70,
      ScanMediaKind.screenshot => 0.75,
      ScanMediaKind.motionPhoto || ScanMediaKind.livePhoto => 0.85,
      ScanMediaKind.rawStill => 0.60,
      ScanMediaKind.image => 0.55,
      ScanMediaKind.unknown => 0.40,
    };
    return (header.sizeBytes * factor).round();
  }
}
