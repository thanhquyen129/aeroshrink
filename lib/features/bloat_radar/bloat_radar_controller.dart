import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../../core/contracts/batch_queue_gateway.dart';
import '../../core/contracts/media_scanner_gateway.dart';
import '../../core/generated/batch_queue_api.g.dart';
import '../../core/generated/media_engine_api.g.dart';
import '../../core/generated/media_scanner_api.g.dart';
import '../../l10n/aeroshrink_error_mapper.dart';
import '../../l10n/aeroshrink_strings.dart';
import '../cloud_bill/cloud_savings_calculator.dart';
import '../monetization/freemium_gate.dart';
import 'bloat_score.dart';
import 'bloat_sort.dart';
import 'scan_batch_mapper.dart';

enum BloatRadarPhase {
  checkingPermission,
  needPermission,
  limitedAccess,
  scanning,
  ready,
  shrinking,
  completed,
  error,
}

class ShrinkEnqueueFailed implements Exception {
  ShrinkEnqueueFailed(this.faultKey);

  final String faultKey;
}

class BloatRadarController extends ChangeNotifier {
  BloatRadarController({
    required MediaScannerGateway scanner,
    required BatchQueueGateway batchQueue,
    BloatScoreCalculator? scoreCalculator,
    CloudSavingsCalculator? cloudCalculator,
    this.chunkSize = 500,
    this.isLifetimeUnlocked = _locked,
    this.storagePreflight,
  })  : _scanner = scanner,
        _batchQueue = batchQueue,
        _scoreCalculator = scoreCalculator ?? BloatScoreCalculator(),
        _cloudCalculator = cloudCalculator ?? CloudSavingsCalculator();

  final MediaScannerGateway _scanner;
  final BatchQueueGateway _batchQueue;
  final BloatScoreCalculator _scoreCalculator;
  final CloudSavingsCalculator _cloudCalculator;
  final int chunkSize;
  final bool Function() isLifetimeUnlocked;
  final Future<StorageCheckResult> Function(int bytes)? storagePreflight;

  static bool _locked() => false;

  final Map<String, ScannedMediaHeader> _headersById =
      <String, ScannedMediaHeader>{};
  final List<ScoredMediaItem> _scored = <ScoredMediaItem>[];
  final LinkedHashSet<String> _selectedIds = LinkedHashSet<String>();
  final Map<String, Uint8List> _thumbnailLru = <String, Uint8List>{};
  final ListQueue<String> _thumbnailOrder = ListQueue<String>();
  static const int _maxThumbnails = 96;

  /// Downsampled lightbox frames (maxEdge 1440) — cleared when lightbox closes.
  final Map<String, Uint8List> _lightboxPreviewBytes = <String, Uint8List>{};
  static const int lightboxMaxEdgePx = 1440;

  BloatRadarPhase _phase = BloatRadarPhase.checkingPermission;
  LibraryAccessLevel _accessLevel = LibraryAccessLevel.notDetermined;
  BloatBucketId _activeBucket = BloatBucketId.mostBloated;
  BloatSortMode _sortMode = BloatSortMode.mostBloated;
  ScanPreviewPreset _preset = ScanPreviewPreset.smartBalance;
  LibraryHeadline _headline =
      const LibraryHeadline(totalBytes: 0, estimatedReclaimableBytes: 0);
  double _scanProgress = 0;
  String? _faultKey;
  String? _rawFault;
  BatchJobSnapshot? _activeJob;
  CloudSavingsEstimate? _lastSavings;
  int? _lastHeaderScanDurationMs;
  bool _disposed = false;
  StreamSubscription<BatchJobSnapshot>? _jobSub;
  StreamSubscription<LibraryAccessLevel>? _accessSub;

  BloatRadarPhase get phase => _phase;
  LibraryAccessLevel get accessLevel => _accessLevel;
  BloatBucketId get activeBucket => _activeBucket;
  BloatSortMode get sortMode => _sortMode;
  ScanPreviewPreset get preset => _preset;
  LibraryHeadline get headline => _headline;
  double get scanProgress => _scanProgress;
  String? localizedError(AeroShrinkStrings strings) {
    final key = _faultKey;
    if (key != null) return strings.text(key);
    final raw = _rawFault;
    if (raw == null || raw.trim().isEmpty) return null;
    return AeroShrinkErrorMapper.sanitize(strings, raw);
  }
  BatchJobSnapshot? get activeJob => _activeJob;
  CloudSavingsEstimate? get lastSavings => _lastSavings;
  /// Pure native header-index duration (excludes Flutter cold-start).
  int? get lastHeaderScanDurationMs => _lastHeaderScanDurationMs;
  Set<String> get selectedIds => Set<String>.unmodifiable(_selectedIds);
  int get selectedCount => _selectedIds.length;

  List<ScoredMediaItem> get visibleItems {
    final bucketed = _scoreCalculator.bucket(_scored, _activeBucket);
    return sortScoredItems(bucketed, _sortMode);
  }

  Uint8List? thumbnailBytes(String assetId) => _thumbnailLru[assetId];

  Uint8List? lightboxPreviewBytes(String assetId) =>
      _lightboxPreviewBytes[assetId];

  ScannedMediaHeader? headerFor(String assetId) => _headersById[assetId];

  ScoredMediaItem? scoredItemFor(String assetId) {
    for (final item in _scored) {
      if (item.assetId == assetId) return item;
    }
    return null;
  }

  Future<void> initialize() async {
    _accessSub = _scanner.accessLevelStream.listen((level) {
      _accessLevel = level;
      if (level == LibraryAccessLevel.denied ||
          level == LibraryAccessLevel.restricted) {
        _phase = BloatRadarPhase.needPermission;
      } else if (level == LibraryAccessLevel.limited) {
        _phase = BloatRadarPhase.limitedAccess;
      }
      _safeNotify();
    });
    _jobSub = _batchQueue.jobSnapshotStream.listen(_onJobSnapshot);

    _accessLevel = await _scanner.getLibraryAccessLevel();
    if (_accessLevel == LibraryAccessLevel.denied ||
        _accessLevel == LibraryAccessLevel.restricted ||
        _accessLevel == LibraryAccessLevel.notDetermined) {
      _phase = BloatRadarPhase.needPermission;
      _safeNotify();
      return;
    }
    if (_accessLevel == LibraryAccessLevel.limited) {
      _phase = BloatRadarPhase.limitedAccess;
      _safeNotify();
    }
    await refreshLibrary();
  }

  Future<void> requestAccess() async {
    _accessLevel = await _scanner.requestLibraryAccess();
    if (_accessLevel == LibraryAccessLevel.authorized ||
        _accessLevel == LibraryAccessLevel.limited) {
      await refreshLibrary();
    } else {
      _phase = BloatRadarPhase.needPermission;
      _safeNotify();
    }
  }

  Future<void> openLimitedPicker() async {
    _accessLevel = await _scanner.openLimitedLibraryPicker();
    await refreshLibrary();
  }

  Future<void> refreshLibrary() async {
    _phase = BloatRadarPhase.scanning;
    _scanProgress = 0;
    _faultKey = null;
    _rawFault = null;
    _headersById.clear();
    _scored.clear();
    _selectedIds.clear();
    _safeNotify();

    try {
      final summary = await _scanner.scanLibraryHeaders();
      _lastHeaderScanDurationMs = summary.scanDurationMs;
      // Keep header-scan telemetry separate from app cold-start wall clock.
      debugPrint(
        'AeroShrink headerScanDurationMs=${summary.scanDurationMs} '
        'totalItems=${summary.totalItems}',
      );
      _accessLevel = summary.accessLevel;
      var offset = 0;
      while (offset < summary.totalItems) {
        final chunk =
            await _scanner.fetchHeaderChunk(offset, chunkSize);
        for (final header in chunk) {
          _headersById[header.assetId] = header;
        }
        offset += chunk.length;
        _scanProgress = summary.totalItems == 0
            ? 1.0
            : (offset / summary.totalItems).clamp(0.0, 1.0);
        _safeNotify();
        if (chunk.isEmpty) break;
      }

      // Phase-2 size enrichment: prioritize videos then large unresolved images.
      final prioritized = _headersById.values.toList()
        ..sort((a, b) {
          final aVideo = a.kind == ScanMediaKind.video ? 0 : 1;
          final bVideo = b.kind == ScanMediaKind.video ? 0 : 1;
          if (aVideo != bVideo) return aVideo.compareTo(bVideo);
          return b.sizeBytes.compareTo(a.sizeBytes);
        });
      const enrichBatch = 40;
      for (var i = 0; i < prioritized.length; i += enrichBatch) {
        final slice = prioritized
            .skip(i)
            .take(enrichBatch)
            .where((h) => !h.sizeResolved)
            .map((h) => h.assetId)
            .toList(growable: false);
        if (slice.isEmpty) continue;
        final enriched = await _scanner.enrichHeaderSizes(slice);
        for (final header in enriched) {
          _headersById[header.assetId] = header;
        }
        _recomputeScores();
        _safeNotify();
      }

      _recomputeScores();
      _phase = _accessLevel == LibraryAccessLevel.limited
          ? BloatRadarPhase.limitedAccess
          : BloatRadarPhase.ready;
      if (_scored.isEmpty && _accessLevel == LibraryAccessLevel.authorized) {
        _phase = BloatRadarPhase.ready;
      }
      _safeNotify();
    } catch (e, stack) {
      debugPrint('AeroShrink library scan failed: $e\n$stack');
      _phase = BloatRadarPhase.error;
      _faultKey = 'errScanFailed';
      _safeNotify();
    }
  }

  void selectBucket(BloatBucketId id) {
    _activeBucket = id;
    _safeNotify();
  }

  /// Changes sort order without clearing [selectedIds].
  void setSortMode(BloatSortMode mode) {
    if (_sortMode == mode) return;
    _sortMode = mode;
    _safeNotify();
  }

  void setPreset(ScanPreviewPreset preset) {
    _preset = preset;
    _safeNotify();
  }

  void toggleSelection(String assetId) {
    if (_selectedIds.contains(assetId)) {
      _selectedIds.remove(assetId);
    } else {
      _selectedIds.add(assetId);
    }
    _safeNotify();
  }

  void selectRange(Iterable<String> assetIds, {required bool selected}) {
    for (final id in assetIds) {
      if (selected) {
        _selectedIds.add(id);
      } else {
        _selectedIds.remove(id);
      }
    }
    _safeNotify();
  }

  BulkSelectionResult selectAllOver50MbInActiveBucket() {
    final matches = visibleItems
        .where((item) => item.sizeBytes > BloatScoreCalculator.selectAllMinBytes)
        .toList(growable: false);
    if (FreemiumGate.bulkSelectionRequiresLifetime(
      isLifetimeUnlocked: isLifetimeUnlocked(),
      matchingCount: matches.length,
    )) {
      return BulkSelectionResult.lifetimeRequired;
    }
    for (final item in matches) {
      _selectedIds.add(item.assetId);
    }
    _safeNotify();
    return BulkSelectionResult.applied;
  }

  bool get selectionContainsCloudOnly {
    for (final id in _selectedIds) {
      if (_headersById[id]?.isCloudOnly == true) return true;
    }
    return false;
  }

  void removeCloudOnlyFromSelection() {
    _selectedIds.removeWhere((id) => _headersById[id]?.isCloudOnly == true);
    _safeNotify();
  }

  void clearSelection() {
    _selectedIds.clear();
    _safeNotify();
  }

  Future<void> ensureThumbnails(List<String> assetIds) async {
    final missing = assetIds
        .where((id) => !_thumbnailLru.containsKey(id))
        .take(24)
        .toList(growable: false);
    if (missing.isEmpty) return;
    final results = await _scanner.loadThumbnails(
      missing
          .map((id) => ThumbnailRequest(assetId: id, maxEdgePx: 256))
          .toList(growable: false),
    );
    for (final result in results) {
      final bytes = result.jpegBytes;
      if (bytes == null || bytes.isEmpty) continue;
      _putThumbnail(result.assetId, bytes);
    }
    _safeNotify();
  }

  /// Anti-OOM lightbox frame: single-item downsample at [lightboxMaxEdgePx].
  Future<Uint8List?> loadLightboxPreview(String assetId) async {
    final cached = _lightboxPreviewBytes[assetId];
    if (cached != null) return cached;
    final results = await _scanner.loadThumbnails([
      ThumbnailRequest(assetId: assetId, maxEdgePx: lightboxMaxEdgePx),
    ]);
    if (results.isEmpty) return null;
    final bytes = results.first.jpegBytes;
    if (bytes == null || bytes.isEmpty) return null;
    _lightboxPreviewBytes[assetId] = bytes;
    _safeNotify();
    return bytes;
  }

  /// Drop lightbox decode caches immediately when the sheet closes.
  /// Avoids notify during widget dispose teardown (callers may pass [notify]=false).
  void clearLightboxPreviewCache({bool notify = false}) {
    if (_lightboxPreviewBytes.isEmpty) return;
    _lightboxPreviewBytes.clear();
    if (notify) _safeNotify();
  }

  Future<PreviewResult> previewSelected(String assetId) {
    final header = _headersById[assetId];
    if (header == null) {
      return Future<PreviewResult>.value(
        PreviewResult(
          assetId: assetId,
          status: ScanPreviewStatus.failed,
          originalSizeBytes: 0,
          compressedSizeBytes: 0,
          savedRatio: 0,
          errorMessage: 'Asset not in index.',
        ),
      );
    }
    return _scanner.prepareBeforeAfterPreview(
      PreviewRequest(
        assetId: assetId,
        kind: header.kind,
        preset: _preset,
      ),
    );
  }

  Future<void> cancelPreview(String assetId) =>
      _scanner.cancelPreview(assetId);

  Future<int> cleanupPreviewTemps() => _scanner.cleanupPreviewTemps();

  MediaScannerGateway get scannerGateway => _scanner;

  Future<BatchJobSnapshot?> shrinkSelected({
    bool overnight = false,
    bool skipCloudOnly = false,
  }) async {
    if (_selectedIds.isEmpty) return null;
    if (skipCloudOnly) {
      removeCloudOnlyFromSelection();
      if (_selectedIds.isEmpty) return null;
    }
    final byId = <String, ScoredMediaItem>{
      for (final item in _scored) item.assetId: item,
    };
    final items = <BatchItemInput>[];
    for (final id in _selectedIds) {
      final scored = byId[id];
      if (scored != null) {
        items.add(mapScoredToBatchItem(scored));
        continue;
      }
      final header = _headersById[id];
      if (header == null) continue;
      items.add(
        mapScoredToBatchItem(
          ScoredMediaItem(
            header: header,
            bloatScore: _scoreCalculator.score(header),
          ),
        ),
      );
    }
    if (items.isEmpty) return null;
    final gate = FreemiumGate.evaluateBatch(
      isLifetimeUnlocked: isLifetimeUnlocked(),
      fileCount: items.length,
      requestsOvernight: overnight,
    );
    if (!gate.allowed) {
      throw ShrinkBlocked(gate.reason!);
    }
    final probedBytes = FreemiumGate.maxSingleItemSizeBytes(
      items.map((item) => item.originalSizeBytes),
    );
    final preflight = storagePreflight;
    if (preflight != null) {
      final check = await preflight(probedBytes);
      if (!check.hasEnoughSpace) {
        throw StoragePreflightBlocked(
          availableBytes: check.availableBytes,
          requiredBytes: check.requiredBytes,
          probedBytes: probedBytes,
        );
      }
    }
    return _enqueue(items, overnight: overnight);
  }

  Future<BatchJobSnapshot> _enqueue(
    List<BatchItemInput> items, {
    required bool overnight,
  }) async {
    _phase = BloatRadarPhase.shrinking;
    _safeNotify();
    final jobId =
        'job_${DateTime.now().millisecondsSinceEpoch}_${items.length}';
    try {
      final snapshot = await _batchQueue.enqueueBatch(
        EnqueueBatchRequest(
          jobId: jobId,
          trigger: overnight ? BatchJobTrigger.overnight : BatchJobTrigger.manual,
          preset: mapPreviewPresetToBatchPreset(_preset),
          outputFormat: BatchOutputFormat.autoOptimal,
          stripPrivacyMetadata: false,
          autoCommitToGallery: true,
          items: items,
        ),
      );
      _activeJob = snapshot;
      _safeNotify();
      return snapshot;
    } catch (error, stack) {
      debugPrint('AeroShrink enqueue failed: $error\n$stack');
      _phase = _accessLevel == LibraryAccessLevel.limited
          ? BloatRadarPhase.limitedAccess
          : BloatRadarPhase.ready;
      _faultKey = AeroShrinkErrorMapper.faultKeyForThrown(error);
      _rawFault = null;
      _safeNotify();
      throw ShrinkEnqueueFailed(_faultKey!);
    }
  }

  Future<TrashOriginalsResult?> trashActiveJob() async {
    final job = _activeJob;
    if (job == null) return null;
    return _batchQueue.requestTrashOriginals(job.jobId);
  }

  void _onJobSnapshot(BatchJobSnapshot snapshot) {
    if (_activeJob == null || snapshot.jobId != _activeJob!.jobId) {
      return;
    }
    _activeJob = snapshot;
    if (snapshot.status == BatchJobStatus.failed) {
      _phase = BloatRadarPhase.error;
      _faultKey = null;
      _rawFault = snapshot.lastErrorMessage;
    } else if (snapshot.status == BatchJobStatus.awaitingTrash ||
        snapshot.status == BatchJobStatus.completed) {
      _phase = BloatRadarPhase.completed;
      _lastSavings = _cloudCalculator.estimate(snapshot.totalBytesSaved);
    }
    _safeNotify();
  }

  void _recomputeScores() {
    _scored
      ..clear()
      ..addAll(_scoreCalculator.scoreAll(_headersById.values));
    _headline = _scoreCalculator.headline(_scored);
  }

  void _putThumbnail(String assetId, Uint8List bytes) {
    if (_thumbnailLru.containsKey(assetId)) {
      _thumbnailOrder.remove(assetId);
    }
    _thumbnailLru[assetId] = bytes;
    _thumbnailOrder.addLast(assetId);
    while (_thumbnailOrder.length > _maxThumbnails) {
      final evicted = _thumbnailOrder.removeFirst();
      _thumbnailLru.remove(evicted);
    }
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _jobSub?.cancel();
    _accessSub?.cancel();
    unawaited(_scanner.cleanupPreviewTemps());
    _scanner.dispose();
    super.dispose();
  }
}
