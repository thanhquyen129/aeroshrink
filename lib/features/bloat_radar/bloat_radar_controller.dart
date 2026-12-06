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
import 'radar_view_store.dart';
import 'scan_batch_mapper.dart';

enum GalleryBatchLock { none, queued, running }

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
  StreamSubscription<BatchItemProgressEvent>? _itemSub;
  StreamSubscription<LibraryAccessLevel>? _accessSub;
  String? _trackedJobId;
  String? _acknowledgedJobId;
  String? _presentedJobId;
  bool _progressRouteVisible = false;
  bool _enqueueFinished = false;
  bool _cancelRequested = false;
  bool _userPaused = false;
  RadarViewMode _viewMode = RadarViewMode.list;
  List<BatchItemInput> _trackedItems = <BatchItemInput>[];
  final Map<String, double> _itemFraction = <String, double>{};
  final Map<String, BatchItemStatus> _itemStatus = <String, BatchItemStatus>{};
  final Map<String, String> _assetIdByItemId = <String, String>{};
  final Map<String, String> _assetIdBySourceUri = <String, String>{};
  String? _currentItemId;
  bool _adopting = false;
  String? _libraryRefreshedForJobId;
  bool _errorReportPresented = false;
  bool _scanRetryArmed = false;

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
  RadarViewMode get viewMode => _viewMode;
  bool get isBatchProgressVisible => _progressRouteVisible;
  bool get scanRetryArmed => _scanRetryArmed;
  String? get trackedJobId => _trackedJobId;
  String? get activeFaultKey => _faultKey;
  String? get activeRawFault => _rawFault;

  int? get reportedFaultPercent {
    final id = _currentItemId;
    if (id == null) return null;
    final fraction = _itemFraction[id];
    if (fraction == null) return null;
    return (fraction * 100).round().clamp(0, 100);
  }

  /// First surface (progress or home) wins. A second call in the same failure does nothing.
  bool markErrorReportPresented() {
    if (_phase != BloatRadarPhase.error || _scanRetryArmed) return false;
    if (_errorReportPresented) return false;
    _errorReportPresented = true;
    return true;
  }

  void dismissErrorReport() {
    final scan = _trackedJobId == null && _faultKey == 'errScanFailed';
    if (scan) {
      _errorReportPresented = true;
      _scanRetryArmed = true;
      _safeNotify();
      return;
    }
    acknowledgeShrinkSession();
  }

  Future<void> retryLibraryScan() {
    _errorReportPresented = false;
    _scanRetryArmed = false;
    return refreshLibrary();
  }
  bool get hasActiveShrinkSession => _trackedJobId != null;
  bool get batchCancelPending => _cancelRequested;

  /// True when the latest shrink attempt failed before or during enqueue.
  bool get hasActiveShrinkFault {
    if (_faultKey != null) return true;
    final raw = _rawFault;
    return raw != null && raw.trim().isNotEmpty;
  }

  int get batchTotal {
    if (_trackedItems.isNotEmpty) return _trackedItems.length;
    return _activeJob?.totalCount ?? 0;
  }

  int get batchFinishedCount {
    var local = 0;
    for (final item in _trackedItems) {
      final status = _itemStatus[item.itemId];
      if (status != null && _isTerminalItem(status)) local++;
    }
    final job = _activeJob;
    if (job == null) return local;
    final remote = job.committedCount +
        job.skippedNoGainCount +
        job.failedCount +
        job.cancelledCount;
    return remote > local ? remote : local;
  }

  /// 1-based index of the file currently being processed.
  int get batchCursor {
    final total = batchTotal;
    if (total <= 0) return 0;
    final finished = batchFinishedCount;
    if (finished >= total) return total;
    return finished + 1;
  }

  double get batchFraction {
    if (_phase == BloatRadarPhase.completed) return 1;
    final total = batchTotal;
    if (total <= 0) return 0;
    var sum = 0.0;
    for (final item in _trackedItems) {
      final status = _itemStatus[item.itemId];
      if (status != null && _isTerminalItem(status)) {
        sum += 1;
      } else {
        sum += (_itemFraction[item.itemId] ?? 0).clamp(0.0, 1.0);
      }
    }
    final local = _trackedItems.isEmpty ? 0.0 : sum / total;
    final remote = _activeJob?.overallProgress ?? 0;
    final value = local > remote ? local : remote;
    if (value < 0) return 0;
    if (value > 1) return 1;
    return value;
  }

  String get batchCurrentName {
    final currentId = _currentItemId;
    if (currentId != null) {
      for (final item in _trackedItems) {
        if (item.itemId == currentId) return item.displayName;
      }
    }
    for (final item in _trackedItems) {
      final status = _itemStatus[item.itemId];
      if (status == null || !_isTerminalItem(status)) return item.displayName;
    }
    if (_trackedItems.isNotEmpty) return _trackedItems.first.displayName;
    return '';
  }

  bool get batchPaused =>
      _userPaused || _activeJob?.status == BatchJobStatus.thermalPaused;

  bool get batchThermalPaused =>
      _activeJob?.status == BatchJobStatus.thermalPaused;

  /// True while a batch is queued, running, or paused. The library hero uses this.
  bool get showsLibraryProgress {
    if (_cancelRequested || _trackedJobId == null) return false;
    final status = _activeJob?.status;
    if (_isLiveBatchStatus(status)) return true;
    return _phase == BloatRadarPhase.shrinking;
  }

  /// Percent for a file that is actively encoding. Queued files return null.
  int? compressingPercentFor(String assetId) {
    if (batchLockFor(assetId) != GalleryBatchLock.running) return null;
    final itemId = _itemIdForAsset(assetId);
    if (itemId == null) return null;
    final fraction = (_itemFraction[itemId] ?? 0).clamp(0.0, 1.0);
    return (fraction * 100).round().clamp(0, 100);
  }

  /// Files in the active batch cannot be selected again until they finish.
  GalleryBatchLock batchLockFor(String assetId) {
    if (_trackedJobId == null || _cancelRequested) return GalleryBatchLock.none;
    final itemId = _itemIdForAsset(assetId);
    if (itemId == null) return GalleryBatchLock.none;
    final status = _itemStatus[itemId];
    if (status == BatchItemStatus.running) return GalleryBatchLock.running;
    if (status == null || status == BatchItemStatus.queued) {
      return GalleryBatchLock.queued;
    }
    return GalleryBatchLock.none;
  }

  bool isSelectionLocked(String assetId) =>
      batchLockFor(assetId) != GalleryBatchLock.none;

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
    _ensureJobListeners();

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
    await reattachActiveShrink();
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
    _errorReportPresented = false;
    _scanRetryArmed = false;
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
        final chunk = await _scanner.fetchHeaderChunk(offset, chunkSize);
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
      _rawFault = e.toString();
      _errorReportPresented = false;
      _scanRetryArmed = false;
      _safeNotify();
    }
  }

  void selectBucket(BloatBucketId id) {
    _activeBucket = id;
    _safeNotify();
  }

  /// Switches list/grid without clearing [selectedIds], the bucket, or sort.
  void setViewMode(RadarViewMode mode) {
    if (_viewMode == mode) return;
    _viewMode = mode;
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
    if (isSelectionLocked(assetId)) return;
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
        if (isSelectionLocked(id)) continue;
        _selectedIds.add(id);
      } else {
        _selectedIds.remove(id);
      }
    }
    _safeNotify();
  }

  BulkSelectionResult selectAllOver50MbInActiveBucket() {
    final matches = visibleItems
        .where(
            (item) => item.sizeBytes > BloatScoreCalculator.selectAllMinBytes)
        .toList(growable: false);
    if (FreemiumGate.bulkSelectionRequiresLifetime(
      isLifetimeUnlocked: isLifetimeUnlocked(),
      matchingCount: matches.length,
    )) {
      return BulkSelectionResult.lifetimeRequired;
    }
    for (final item in matches) {
      if (isSelectionLocked(item.assetId)) continue;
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

  Future<void> cancelPreview(String assetId) => _scanner.cancelPreview(assetId);

  Future<int> cleanupPreviewTemps() => _scanner.cleanupPreviewTemps();

  MediaScannerGateway get scannerGateway => _scanner;

  Future<BatchJobSnapshot?> shrinkSelected({
    bool overnight = false,
    bool skipCloudOnly = false,
    void Function()? onArmed,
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
    final assetByItem = <String, String>{};
    for (final id in _selectedIds) {
      if (compressingPercentFor(id) != null) continue;
      final scored = byId[id];
      BatchItemInput input;
      if (scored != null) {
        input = mapScoredToBatchItem(scored);
      } else {
        final header = _headersById[id];
        if (header == null) continue;
        input = mapScoredToBatchItem(
          ScoredMediaItem(
            header: header,
            bloatScore: _scoreCalculator.score(header),
          ),
        );
      }
      items.add(input);
      assetByItem[input.itemId] = id;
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
    return _enqueue(
      items,
      assetByItem: assetByItem,
      overnight: overnight,
      onArmed: onArmed,
    );
  }

  Future<BatchJobSnapshot> _enqueue(
    List<BatchItemInput> items, {
    required Map<String, String> assetByItem,
    required bool overnight,
    void Function()? onArmed,
  }) async {
    _ensureJobListeners();
    final jobId =
        'job_${DateTime.now().millisecondsSinceEpoch}_${items.length}';
    _armShrinkSession(jobId, items, assetByItem);
    _safeNotify();
    onArmed?.call();
    try {
      final snapshot = await _batchQueue.enqueueBatch(
        EnqueueBatchRequest(
          jobId: jobId,
          trigger:
              overnight ? BatchJobTrigger.overnight : BatchJobTrigger.manual,
          preset: mapPreviewPresetToBatchPreset(_preset),
          outputFormat: BatchOutputFormat.autoOptimal,
          stripPrivacyMetadata: false,
          autoCommitToGallery: true,
          items: items,
        ),
      );
      if (_disposed) return snapshot;
      _enqueueFinished = true;
      if (_cancelRequested) {
        try {
          await _batchQueue.cancelJob(snapshot.jobId);
        } catch (error, stack) {
          debugPrint('AeroShrink cancel after enqueue failed: $error\n$stack');
        }
        _finishCancelled();
        return snapshot;
      }
      if (_userPaused) {
        try {
          await _batchQueue.pauseJob(snapshot.jobId);
        } catch (error, stack) {
          debugPrint('AeroShrink pause after enqueue failed: $error\n$stack');
        }
      }
      _onJobSnapshot(snapshot);
      return snapshot;
    } catch (error, stack) {
      debugPrint('AeroShrink enqueue failed: $error\n$stack');
      _trackedJobId = null;
      _trackedItems = <BatchItemInput>[];
      _itemFraction.clear();
      _itemStatus.clear();
      _assetIdByItemId.clear();
      _assetIdBySourceUri.clear();
      _currentItemId = null;
      _enqueueFinished = false;
      _phase = _readyPhase();
      _faultKey = AeroShrinkErrorMapper.faultKeyForThrown(error);
      _rawFault = null;
      _safeNotify();
      throw ShrinkEnqueueFailed(_faultKey!);
    }
  }

  void _armShrinkSession(
    String jobId,
    List<BatchItemInput> items,
    Map<String, String> assetByItem,
  ) {
    _trackedJobId = jobId;
    _trackedItems = List<BatchItemInput>.from(items);
    _itemFraction.clear();
    _itemStatus.clear();
    _assetIdByItemId
      ..clear()
      ..addAll(assetByItem);
    _assetIdBySourceUri.clear();
    for (final item in items) {
      final assetId = assetByItem[item.itemId];
      if (assetId != null) _assetIdBySourceUri[item.sourceUri] = assetId;
    }
    _currentItemId = items.isEmpty ? null : items.first.itemId;
    _selectedIds.removeWhere(isSelectionLocked);
    _activeJob = null;
    _enqueueFinished = false;
    _cancelRequested = false;
    _userPaused = false;
    _faultKey = null;
    _rawFault = null;
    if (_acknowledgedJobId == jobId) _acknowledgedJobId = null;
    if (_presentedJobId == jobId) _presentedJobId = null;
    _phase = BloatRadarPhase.shrinking;
  }

  Future<TrashOriginalsResult?> trashActiveJob() async {
    final job = _activeJob;
    if (job == null) return null;
    return _batchQueue.requestTrashOriginals(job.jobId);
  }

  Future<void> pauseOrResumeActiveShrink() async {
    final id = _trackedJobId;
    if (id == null || _cancelRequested) return;
    final resume = batchPaused;
    _userPaused = !resume;
    _safeNotify();
    if (!_enqueueFinished) return;
    try {
      if (resume) {
        await _batchQueue.resumeJob(id);
      } else {
        await _batchQueue.pauseJob(id);
      }
    } catch (error, stack) {
      debugPrint('AeroShrink pause/resume failed: $error\n$stack');
    }
  }

  Future<void> cancelActiveShrink() async {
    final id = _trackedJobId;
    if (id == null || _cancelRequested) return;
    _cancelRequested = true;
    _safeNotify();
    if (!_enqueueFinished) return;
    try {
      await _batchQueue.cancelJob(id);
    } catch (error, stack) {
      debugPrint('AeroShrink cancel failed: $error\n$stack');
    }
    _finishCancelled();
  }

  /// One-shot gate. Returns true only the first time this completed job is shown.
  bool markCompletionPresented() {
    if (_phase != BloatRadarPhase.completed) return false;
    final id = _activeJob?.jobId ?? _trackedJobId;
    if (id == null) return false;
    if (id == _presentedJobId || id == _acknowledgedJobId) return false;
    _presentedJobId = id;
    return true;
  }

  void attachBatchProgressRoute() {
    _progressRouteVisible = true;
  }

  void detachBatchProgressRoute() {
    _progressRouteVisible = false;
  }

  /// Leaves the completion screen for good. Bucket, sort, and view changes
  /// must not open it again.
  void acknowledgeShrinkSession({bool clearSelection = false}) {
    final id = _activeJob?.jobId ?? _trackedJobId;
    if (id != null) {
      _acknowledgedJobId = id;
      _presentedJobId = id;
    }
    _activeJob = null;
    _trackedJobId = null;
    _trackedItems = <BatchItemInput>[];
    _itemFraction.clear();
    _itemStatus.clear();
    _assetIdByItemId.clear();
    _assetIdBySourceUri.clear();
    _currentItemId = null;
    _enqueueFinished = false;
    _cancelRequested = false;
    _userPaused = false;
    _faultKey = null;
    _rawFault = null;
    _errorReportPresented = false;
    _scanRetryArmed = false;
    if (clearSelection) _selectedIds.clear();
    if (_phase == BloatRadarPhase.completed ||
        _phase == BloatRadarPhase.shrinking ||
        _phase == BloatRadarPhase.error) {
      _phase = _readyPhase();
    }
    _safeNotify();
  }

  void _finishCancelled() {
    final id = _trackedJobId;
    acknowledgeShrinkSession();
    if (id != null) _scheduleLibraryRefresh(id);
  }

  /// Picks up a batch that survived Back, process death, or a cold start.
  Future<void> reattachActiveShrink() async {
    if (_disposed) return;
    _ensureJobListeners();
    try {
      final jobs = await _batchQueue.listActiveAndRecentJobs(20);
      if (_disposed) return;
      for (final job in jobs) {
        if (!_isLiveBatchStatus(job.status)) continue;
        if (_trackedJobId == job.jobId) {
          _onJobSnapshot(job);
          return;
        }
        if (_trackedJobId == null) {
          await _adoptRecoveredJob(job);
        }
        return;
      }
    } catch (error, stack) {
      debugPrint('AeroShrink reattach failed: $error\n$stack');
    }
  }

  Future<void> _adoptRecoveredJob(BatchJobSnapshot snapshot) async {
    if (_disposed || _adopting || _trackedJobId != null) return;
    if (!_isLiveBatchStatus(snapshot.status)) return;
    _adopting = true;
    try {
      final rows = await _batchQueue.listJobItems(snapshot.jobId);
      if (_disposed || _trackedJobId != null) return;
      if (!_isLiveBatchStatus(snapshot.status)) return;
      final inputs = <BatchItemInput>[];
      final assetByItem = <String, String>{};
      for (final row in rows) {
        inputs.add(
          BatchItemInput(
            itemId: row.itemId,
            sourceUri: row.sourceUri,
            displayName: row.displayName,
            mediaType: row.mediaType,
            originalSizeBytes: row.originalSizeBytes,
          ),
        );
        final assetId = _assetIdForSource(row.sourceUri);
        if (assetId != null) assetByItem[row.itemId] = assetId;
      }
      _armShrinkSession(snapshot.jobId, inputs, assetByItem);
      for (final row in rows) {
        _itemStatus[row.itemId] = row.status;
        _itemFraction[row.itemId] = row.progress.clamp(0.0, 1.0).toDouble();
        if (row.status == BatchItemStatus.running) {
          _currentItemId = row.itemId;
        }
      }
      _activeJob = snapshot;
      _enqueueFinished = true;
      if (snapshot.status == BatchJobStatus.paused ||
          snapshot.status == BatchJobStatus.thermalPaused) {
        _userPaused = true;
      }
      _selectedIds.removeWhere(isSelectionLocked);
      _safeNotify();
    } catch (error, stack) {
      debugPrint('AeroShrink adopt job failed: $error\n$stack');
    } finally {
      _adopting = false;
    }
  }

  void _onJobSnapshot(BatchJobSnapshot snapshot) {
    if (snapshot.jobId == _acknowledgedJobId) return;
    if (_trackedJobId == null) {
      if (_isLiveBatchStatus(snapshot.status)) {
        unawaited(_adoptRecoveredJob(snapshot));
      }
      return;
    }
    if (snapshot.jobId != _trackedJobId) return;
    if (_activeJob != null &&
        _activeJob!.jobId == snapshot.jobId &&
        snapshot.updatedAtEpochMs < _activeJob!.updatedAtEpochMs) {
      return;
    }
    if (_activeJob != null &&
        _activeJob!.jobId == snapshot.jobId &&
        _phase == BloatRadarPhase.completed &&
        snapshot.status != BatchJobStatus.completed &&
        snapshot.status != BatchJobStatus.awaitingTrash) {
      return;
    }
    _activeJob = snapshot;
    _enqueueFinished = true;
    switch (snapshot.status) {
      case BatchJobStatus.failed:
        _phase = BloatRadarPhase.error;
        _faultKey = null;
        _rawFault = snapshot.lastErrorMessage;
      case BatchJobStatus.awaitingTrash:
      case BatchJobStatus.completed:
        _phase = BloatRadarPhase.completed;
        _userPaused = false;
        _lastSavings = _cloudCalculator.estimate(snapshot.totalBytesSaved);
        _scheduleLibraryRefresh(snapshot.jobId);
      case BatchJobStatus.cancelled:
        _finishCancelled();
        return;
      case BatchJobStatus.paused:
      case BatchJobStatus.thermalPaused:
        _userPaused = true;
        if (_phase != BloatRadarPhase.completed) {
          _phase = BloatRadarPhase.shrinking;
        }
      case BatchJobStatus.queued:
      case BatchJobStatus.running:
        if (snapshot.status == BatchJobStatus.running) {
          _userPaused = false;
        }
        if (_phase != BloatRadarPhase.completed && !_cancelRequested) {
          _phase = BloatRadarPhase.shrinking;
        }
    }
    _safeNotify();
  }

  void _onItemProgress(BatchItemProgressEvent event) {
    if (event.jobId == _acknowledgedJobId) return;
    if (_trackedJobId == null || event.jobId != _trackedJobId) {
      return;
    }
    final fraction = event.progress.clamp(0.0, 1.0).toDouble();
    _itemStatus[event.itemId] = event.status;
    final terminal = _isTerminalItem(event.status);
    _itemFraction[event.itemId] = terminal ? 1 : fraction;
    if (!terminal) _currentItemId = event.itemId;
    _selectedIds.removeWhere(isSelectionLocked);
    _safeNotify();
  }

  void _ensureJobListeners() {
    _jobSub ??= _batchQueue.jobSnapshotStream.listen(_onJobSnapshot);
    _itemSub ??= _batchQueue.itemProgressStream.listen(_onItemProgress);
  }

  BloatRadarPhase _readyPhase() {
    return _accessLevel == LibraryAccessLevel.limited
        ? BloatRadarPhase.limitedAccess
        : BloatRadarPhase.ready;
  }

  bool _isTerminalItem(BatchItemStatus status) {
    return status == BatchItemStatus.committed ||
        status == BatchItemStatus.skippedNoGain ||
        status == BatchItemStatus.failed ||
        status == BatchItemStatus.cancelled;
  }

  bool _isLiveBatchStatus(BatchJobStatus? status) {
    return status == BatchJobStatus.queued ||
        status == BatchJobStatus.running ||
        status == BatchJobStatus.paused ||
        status == BatchJobStatus.thermalPaused;
  }

  String? _itemIdForAsset(String assetId) {
    for (final entry in _assetIdByItemId.entries) {
      if (entry.value == assetId) return entry.key;
    }
    return null;
  }

  String? assetIdForSource(String sourceUri) => _assetIdForSource(sourceUri);

  /// Attaches a batch that is still running when the user opens it from history.
  Future<void> adoptLiveJobIfIdle(BatchJobSnapshot snapshot) async {
    if (!_isLiveBatchStatus(snapshot.status)) return;
    if (_trackedJobId == snapshot.jobId) return;
    if (_trackedJobId != null) return;
    await _adoptRecoveredJob(snapshot);
  }

  String? _assetIdForSource(String sourceUri) {
    final known = _assetIdBySourceUri[sourceUri];
    if (known != null) return known;
    for (final header in _headersById.values) {
      if (header.sourceUri == sourceUri) return header.assetId;
    }
    return null;
  }

  void _scheduleLibraryRefresh(String jobId) {
    if (_libraryRefreshedForJobId == jobId) return;
    _libraryRefreshedForJobId = jobId;
    unawaited(refreshLibraryInPlace());
  }

  /// Updates library totals without clearing the selection or the batch session.
  Future<void> refreshLibraryInPlace() async {
    if (_disposed) return;
    try {
      final summary = await _scanner.scanLibraryHeaders();
      if (_disposed) return;
      _lastHeaderScanDurationMs = summary.scanDurationMs;
      final next = <String, ScannedMediaHeader>{};
      var offset = 0;
      while (offset < summary.totalItems) {
        final chunk = await _scanner.fetchHeaderChunk(offset, chunkSize);
        if (_disposed) return;
        for (final header in chunk) {
          next[header.assetId] = header;
        }
        offset += chunk.length;
        if (chunk.isEmpty) break;
      }
      _headersById
        ..clear()
        ..addAll(next);
      _accessLevel = summary.accessLevel;
      _recomputeScores();
      _safeNotify();
    } catch (error, stack) {
      debugPrint('AeroShrink in-place refresh failed: $error\n$stack');
    }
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
    _itemSub?.cancel();
    _accessSub?.cancel();
    unawaited(_scanner.cleanupPreviewTemps());
    _scanner.dispose();
    super.dispose();
  }
}
