import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/contracts/batch_queue_gateway.dart';
import '../../core/generated/batch_queue_api.g.dart';
import '../../l10n/aeroshrink_error_mapper.dart';
import '../../l10n/aeroshrink_strings.dart';

final class BatchQueueRepository extends ChangeNotifier {
  BatchQueueRepository({
    required BatchQueueGateway gateway,
    int defaultJobsLimit = 25,
    int defaultSafetyNetLimit = 50,
  })  : _gateway = gateway,
        _defaultJobsLimit = defaultJobsLimit,
        _defaultSafetyNetLimit = defaultSafetyNetLimit;

  final BatchQueueGateway _gateway;
  final int _defaultJobsLimit;
  final int _defaultSafetyNetLimit;

  StreamSubscription<BatchJobSnapshot>? _jobSnapshotSubscription;
  StreamSubscription<BatchItemProgressEvent>? _itemProgressSubscription;
  StreamSubscription<BedsideModeStatus>? _bedsideModeSubscription;
  StreamSubscription<TrashConfirmationEvent>? _trashConfirmationSubscription;

  final List<BatchJobSnapshot> _jobs = <BatchJobSnapshot>[];
  final List<BatchJobSnapshot> _recoveredJobs = <BatchJobSnapshot>[];
  final Map<String, List<BatchItemSnapshot>> _jobItemsByJobId =
      <String, List<BatchItemSnapshot>>{};
  final Map<String, BatchItemProgressEvent> _liveItemProgressByItemId =
      <String, BatchItemProgressEvent>{};

  final List<SafetyNetRecord> _safetyNetHistory = <SafetyNetRecord>[];
  final Map<String, List<SafetyNetItemMapping>> _safetyNetMappingsByJobId =
      <String, List<SafetyNetItemMapping>>{};

  OvernightScheduleConfig? _overnightConfig;
  BedsideModeStatus? _bedsideModeStatus;
  TrashOriginalsResult? _lastTrashResult;
  TrashConfirmationEvent? _pendingTrashConfirmation;

  bool _isInitialized = false;
  bool _isLoading = false;
  bool _isSavingOvernightConfig = false;
  bool _isUpdatingBedsideMode = false;
  String? _trashingJobId;
  final Set<String> _inFlightJobIds = <String>{};
  String? _lastErrorMessage;
  bool _isDisposed = false;

  void _safeNotify() {
    if (!_isDisposed) {
      notifyListeners();
    }
  }

  List<BatchJobSnapshot> get jobs => List<BatchJobSnapshot>.unmodifiable(_jobs);

  List<BatchJobSnapshot> get activeJobs => List<BatchJobSnapshot>.unmodifiable(
        _jobs.where(
          (job) =>
              job.status == BatchJobStatus.queued ||
              job.status == BatchJobStatus.running ||
              job.status == BatchJobStatus.paused ||
              job.status == BatchJobStatus.thermalPaused ||
              job.status == BatchJobStatus.awaitingTrash,
        ),
      );

  List<BatchJobSnapshot> get recoveredJobs =>
      List<BatchJobSnapshot>.unmodifiable(_recoveredJobs);

  Map<String, List<BatchItemSnapshot>> get jobItemsByJobId =>
      Map<String, List<BatchItemSnapshot>>.unmodifiable(
        _jobItemsByJobId.map(
          (key, value) => MapEntry<String, List<BatchItemSnapshot>>(
            key,
            List<BatchItemSnapshot>.unmodifiable(value),
          ),
        ),
      );

  List<BatchItemSnapshot> itemsForJob(String jobId) {
    final items = _jobItemsByJobId[jobId];
    if (items == null) {
      return const <BatchItemSnapshot>[];
    }
    return List<BatchItemSnapshot>.unmodifiable(items);
  }

  Map<String, BatchItemProgressEvent> get liveItemProgressByItemId =>
      Map<String, BatchItemProgressEvent>.unmodifiable(
        _liveItemProgressByItemId,
      );

  BatchItemProgressEvent? liveProgressForItem(String itemId) {
    return _liveItemProgressByItemId[itemId];
  }

  int get aggregateBytesSaved {
    var total = 0;
    for (final job in _jobs) {
      if (job.totalBytesSaved > 0) {
        total += job.totalBytesSaved;
      }
    }
    return total;
  }

  int get safetyNetTotalBytesSaved {
    var total = 0;
    for (final record in _safetyNetHistory) {
      if (record.totalBytesSaved > 0) {
        total += record.totalBytesSaved;
      }
    }
    return total;
  }

  List<SafetyNetRecord> get safetyNetHistory =>
      List<SafetyNetRecord>.unmodifiable(_safetyNetHistory);

  List<SafetyNetItemMapping> safetyNetMappingsForJob(String jobId) {
    final mappings = _safetyNetMappingsByJobId[jobId];
    if (mappings == null) {
      return const <SafetyNetItemMapping>[];
    }
    return List<SafetyNetItemMapping>.unmodifiable(mappings);
  }

  OvernightScheduleConfig? get overnightConfig => _overnightConfig;
  BedsideModeStatus? get bedsideModeStatus => _bedsideModeStatus;
  TrashOriginalsResult? get lastTrashResult => _lastTrashResult;
  TrashConfirmationEvent? get pendingTrashConfirmation =>
      _pendingTrashConfirmation;

  bool get isInitialized => _isInitialized;
  bool get isLoading => _isLoading;
  bool get isSavingOvernightConfig => _isSavingOvernightConfig;
  bool get isUpdatingBedsideMode => _isUpdatingBedsideMode;
  String? get trashingJobId => _trashingJobId;
  bool isJobActionInFlight(String jobId) => _inFlightJobIds.contains(jobId);
  String? get lastErrorMessage => _lastErrorMessage;

  /// User-facing batch error. The diagnostic [lastErrorMessage] stays raw for logs.
  String? localizedLastError(AeroShrinkStrings strings) {
    final raw = _lastErrorMessage;
    if (raw == null || raw.trim().isEmpty) return null;
    return AeroShrinkErrorMapper.sanitize(strings, raw);
  }

  String? localizedSnapshotError(
    AeroShrinkStrings strings,
    BatchJobSnapshot snapshot,
  ) {
    final raw = snapshot.lastErrorMessage;
    if (raw == null || raw.trim().isEmpty) return null;
    return AeroShrinkErrorMapper.sanitize(strings, raw);
  }

  void clearError() {
    if (_lastErrorMessage != null) {
      _lastErrorMessage = null;
      _safeNotify();
    }
  }

  void _ensureListenersAttached() {
    _jobSnapshotSubscription ??= _gateway.jobSnapshotStream.listen(
      _handleJobSnapshotEvent,
      onError: (Object error) {
        _lastErrorMessage = error.toString();
        _safeNotify();
      },
    );

    _itemProgressSubscription ??= _gateway.itemProgressStream.listen(
      _handleItemProgressEvent,
      onError: (Object error) {
        _lastErrorMessage = error.toString();
        _safeNotify();
      },
    );

    _bedsideModeSubscription ??= _gateway.bedsideModeStream.listen(
      _handleBedsideModeEvent,
      onError: (Object error) {
        _lastErrorMessage = error.toString();
        _safeNotify();
      },
    );

    _trashConfirmationSubscription ??=
        _gateway.trashConfirmationStream.listen(
      _handleTrashConfirmationEvent,
      onError: (Object error) {
        _lastErrorMessage = error.toString();
        _safeNotify();
      },
    );
  }

  void _handleJobSnapshotEvent(BatchJobSnapshot snapshot) {
    if (_isDisposed) {
      return;
    }
    _upsertJob(snapshot);
    if (_pendingTrashConfirmation?.jobId == snapshot.jobId &&
        (snapshot.pendingTrashCount <= 0 || snapshot.trashCompleted)) {
      _pendingTrashConfirmation = null;
    }
    _safeNotify();
  }

  void _handleItemProgressEvent(BatchItemProgressEvent event) {
    if (_isDisposed) {
      return;
    }
    final clampedProgress = event.progress.clamp(0.0, 1.0);
    final normalized = (
      jobId: event.jobId,
      itemId: event.itemId,
      progress: clampedProgress,
      status: event.status,
    );
    _liveItemProgressByItemId[event.itemId] = normalized;

    final existingItems = _jobItemsByJobId[event.jobId];
    if (existingItems != null) {
      final index = existingItems.indexWhere(
        (item) => item.itemId == event.itemId,
      );
      if (index >= 0) {
        final existing = existingItems[index];
        existingItems[index] = BatchItemSnapshot(
          itemId: existing.itemId,
          jobId: existing.jobId,
          sourceUri: existing.sourceUri,
          displayName: existing.displayName,
          mediaType: existing.mediaType,
          status: event.status,
          errorCode: existing.errorCode,
          originalSizeBytes: existing.originalSizeBytes,
          compressedSizeBytes: existing.compressedSizeBytes,
          progress: clampedProgress,
          committedUri: existing.committedUri,
          errorMessage: existing.errorMessage,
        );
      }
    }
    _safeNotify();
  }

  void _handleBedsideModeEvent(BedsideModeStatus status) {
    if (_isDisposed) {
      return;
    }
    _bedsideModeStatus = status;
    _safeNotify();
  }

  void _handleTrashConfirmationEvent(TrashConfirmationEvent event) {
    if (_isDisposed) {
      return;
    }
    _pendingTrashConfirmation = event;
    _safeNotify();
  }

  Future<void> initialize() async {
    if (_isDisposed) {
      return;
    }
    _ensureListenersAttached();
    _isLoading = true;
    _lastErrorMessage = null;
    _safeNotify();

    try {
      final recovered = await _gateway.recoverAndResumeInterruptedJobs();
      if (_isDisposed) {
        return;
      }
      _recoveredJobs
        ..clear()
        ..addAll(recovered);

      final results = await Future.wait<Object>(<Future<Object>>[
        _gateway.listActiveAndRecentJobs(_defaultJobsLimit),
        _gateway.getOvernightConfig(),
        _gateway.listSafetyNetHistory(_defaultSafetyNetLimit),
        _gateway.getBedsideModeStatus(),
      ]);
      if (_isDisposed) {
        return;
      }

      _replaceJobs(results[0] as List<BatchJobSnapshot>);
      _overnightConfig = results[1] as OvernightScheduleConfig;
      _replaceSafetyNetHistory(results[2] as List<SafetyNetRecord>);
      _bedsideModeStatus = results[3] as BedsideModeStatus;
      _isInitialized = true;
    } catch (error) {
      _lastErrorMessage = error.toString();
    } finally {
      _isLoading = false;
      _safeNotify();
    }
  }

  Future<BatchJobSnapshot?> enqueueBatch(EnqueueBatchRequest request) async {
    if (_isDisposed) {
      return null;
    }
    _ensureListenersAttached();
    _lastErrorMessage = null;
    _inFlightJobIds.add(request.jobId);
    _safeNotify();

    try {
      final snapshot = await _gateway.enqueueBatch(request);
      if (_isDisposed) {
        return null;
      }
      _upsertJob(snapshot);
      return snapshot;
    } catch (error) {
      _lastErrorMessage = error.toString();
      return null;
    } finally {
      _inFlightJobIds.remove(request.jobId);
      _safeNotify();
    }
  }

  Future<void> pauseJob(String jobId) async {
    await _runJobControlAction(jobId, () => _gateway.pauseJob(jobId));
  }

  Future<void> resumeJob(String jobId) async {
    await _runJobControlAction(jobId, () => _gateway.resumeJob(jobId));
  }

  Future<void> cancelJob(String jobId) async {
    await _runJobControlAction(jobId, () => _gateway.cancelJob(jobId));
  }

  Future<void> _runJobControlAction(
    String jobId,
    Future<void> Function() action,
  ) async {
    if (_isDisposed) {
      return;
    }
    _ensureListenersAttached();
    _lastErrorMessage = null;
    _inFlightJobIds.add(jobId);
    _safeNotify();

    try {
      await action();
      final refreshed = await _gateway.getJobSnapshot(jobId);
      if (_isDisposed) {
        return;
      }
      if (refreshed != null) {
        _upsertJob(refreshed);
      }
    } catch (error) {
      _lastErrorMessage = error.toString();
    } finally {
      _inFlightJobIds.remove(jobId);
      _safeNotify();
    }
  }

  Future<List<BatchItemSnapshot>> refreshJobItems(String jobId) async {
    if (_isDisposed) {
      return const <BatchItemSnapshot>[];
    }
    _ensureListenersAttached();
    _lastErrorMessage = null;
    _inFlightJobIds.add(jobId);
    _safeNotify();

    try {
      final items = await _gateway.listJobItems(jobId);
      if (_isDisposed) {
        return const <BatchItemSnapshot>[];
      }
      _jobItemsByJobId[jobId] = List<BatchItemSnapshot>.from(items);
      return itemsForJob(jobId);
    } catch (error) {
      _lastErrorMessage = error.toString();
      return itemsForJob(jobId);
    } finally {
      _inFlightJobIds.remove(jobId);
      _safeNotify();
    }
  }

  /// Explicit user-initiated safe OS Trash flow.
  /// Never invoked automatically during batch completion or overnight runs.
  Future<TrashOriginalsResult?> requestTrashOriginals(String jobId) async {
    return _runTrash(
      jobId,
      () => _gateway.requestTrashOriginals(jobId),
    );
  }

  Future<List<GalleryUriProbe>> probeGalleryUris(List<String> uris) async {
    if (_isDisposed || uris.isEmpty) return const <GalleryUriProbe>[];
    _ensureListenersAttached();
    try {
      return await _gateway.probeGalleryUris(uris);
    } catch (error) {
      _lastErrorMessage = error.toString();
      _safeNotify();
      return const <GalleryUriProbe>[];
    }
  }

  Future<TrashOriginalsResult?> requestTrashUris(
    String jobId,
    List<String> originalUris,
  ) async {
    if (originalUris.isEmpty) return null;
    return _runTrash(
      jobId,
      () => _gateway.requestTrashUris(jobId, originalUris),
    );
  }

  Future<void> refreshJobsAndHistory() async {
    if (_isDisposed) return;
    _ensureListenersAttached();
    try {
      final results = await Future.wait<Object>(<Future<Object>>[
        _gateway.listActiveAndRecentJobs(_defaultJobsLimit),
        _gateway.listSafetyNetHistory(_defaultSafetyNetLimit),
      ]);
      if (_isDisposed) return;
      _replaceJobs(results[0] as List<BatchJobSnapshot>);
      _replaceSafetyNetHistory(results[1] as List<SafetyNetRecord>);
    } catch (error) {
      _lastErrorMessage = error.toString();
    } finally {
      _safeNotify();
    }
  }

  Future<TrashOriginalsResult?> _runTrash(
    String jobId,
    Future<TrashOriginalsResult> Function() action,
  ) async {
    if (_isDisposed || _trashingJobId != null) {
      return null;
    }
    _ensureListenersAttached();
    _trashingJobId = jobId;
    _lastErrorMessage = null;
    _safeNotify();

    try {
      final result = await action();
      if (_isDisposed) {
        return null;
      }
      _lastTrashResult = result;
      if (_pendingTrashConfirmation?.jobId == jobId &&
          (result.status == TrashOutcomeStatus.trashed ||
              result.status == TrashOutcomeStatus.nothingToTrash)) {
        _pendingTrashConfirmation = null;
      }

      final refreshed = await Future.wait<Object?>(<Future<Object?>>[
        _gateway.getJobSnapshot(jobId),
        _gateway.listSafetyNetHistory(_defaultSafetyNetLimit),
        _gateway.listSafetyNetMappings(jobId),
      ]);
      if (_isDisposed) {
        return result;
      }

      final updatedSnapshot = refreshed[0] as BatchJobSnapshot?;
      if (updatedSnapshot != null) {
        _upsertJob(updatedSnapshot);
      }
      _replaceSafetyNetHistory(refreshed[1]! as List<SafetyNetRecord>);
      _safetyNetMappingsByJobId[jobId] = List<SafetyNetItemMapping>.from(
        refreshed[2]! as List<SafetyNetItemMapping>,
      );
      return result;
    } catch (error) {
      _lastErrorMessage = error.toString();
      return null;
    } finally {
      _trashingJobId = null;
      _safeNotify();
    }
  }

  Future<void> refreshSafetyNetHistory({int? limit}) async {
    if (_isDisposed) {
      return;
    }
    _lastErrorMessage = null;
    _safeNotify();

    try {
      final history = await _gateway.listSafetyNetHistory(
        limit ?? _defaultSafetyNetLimit,
      );
      if (_isDisposed) {
        return;
      }
      _replaceSafetyNetHistory(history);
    } catch (error) {
      _lastErrorMessage = error.toString();
    } finally {
      _safeNotify();
    }
  }

  Future<List<SafetyNetItemMapping>> loadSafetyNetMappings(String jobId) async {
    if (_isDisposed) {
      return const <SafetyNetItemMapping>[];
    }
    _lastErrorMessage = null;
    _safeNotify();

    try {
      final mappings = await _gateway.listSafetyNetMappings(jobId);
      if (_isDisposed) {
        return const <SafetyNetItemMapping>[];
      }
      _safetyNetMappingsByJobId[jobId] =
          List<SafetyNetItemMapping>.from(mappings);
      return safetyNetMappingsForJob(jobId);
    } catch (error) {
      _lastErrorMessage = error.toString();
      return safetyNetMappingsForJob(jobId);
    } finally {
      _safeNotify();
    }
  }

  Future<void> configureOvernightShrink(OvernightScheduleConfig config) async {
    if (_isDisposed) {
      return;
    }
    _isSavingOvernightConfig = true;
    _lastErrorMessage = null;
    _safeNotify();

    try {
      await _gateway.configureOvernightShrink(config);
      final persisted = await _gateway.getOvernightConfig();
      if (_isDisposed) {
        return;
      }
      _overnightConfig = persisted;
    } catch (error) {
      _lastErrorMessage = error.toString();
    } finally {
      _isSavingOvernightConfig = false;
      _safeNotify();
    }
  }

  Future<void> cancelOvernightShrink() async {
    if (_isDisposed) {
      return;
    }
    _isSavingOvernightConfig = true;
    _lastErrorMessage = null;
    _safeNotify();

    try {
      await _gateway.cancelOvernightShrink();
      final persisted = await _gateway.getOvernightConfig();
      if (_isDisposed) {
        return;
      }
      _overnightConfig = persisted;
    } catch (error) {
      _lastErrorMessage = error.toString();
    } finally {
      _isSavingOvernightConfig = false;
      _safeNotify();
    }
  }

  Future<BedsideModeStatus?> startBedsideMode(String jobId) async {
    if (_isDisposed) {
      return null;
    }
    _ensureListenersAttached();
    _isUpdatingBedsideMode = true;
    _lastErrorMessage = null;
    _safeNotify();

    try {
      final status = await _gateway.startBedsideMode(jobId);
      if (_isDisposed) {
        return null;
      }
      _bedsideModeStatus = status;
      return status;
    } catch (error) {
      _lastErrorMessage = error.toString();
      return null;
    } finally {
      _isUpdatingBedsideMode = false;
      _safeNotify();
    }
  }

  Future<BedsideModeStatus?> stopBedsideMode(String reason) async {
    if (_isDisposed) {
      return null;
    }
    _ensureListenersAttached();
    _isUpdatingBedsideMode = true;
    _lastErrorMessage = null;
    _safeNotify();

    try {
      final status = await _gateway.stopBedsideMode(reason);
      if (_isDisposed) {
        return null;
      }
      _bedsideModeStatus = status;
      return status;
    } catch (error) {
      _lastErrorMessage = error.toString();
      return null;
    } finally {
      _isUpdatingBedsideMode = false;
      _safeNotify();
    }
  }

  void _replaceJobs(List<BatchJobSnapshot> snapshots) {
    _jobs
      ..clear()
      ..addAll(snapshots);
    _sortJobs();
  }

  void _upsertJob(BatchJobSnapshot snapshot) {
    final existingIndex = _jobs.indexWhere(
      (job) => job.jobId == snapshot.jobId,
    );
    if (existingIndex >= 0) {
      _jobs[existingIndex] = snapshot;
    } else {
      _jobs.add(snapshot);
    }
    _sortJobs();
  }

  void _sortJobs() {
    _jobs.sort((a, b) {
      final updatedCmp = b.updatedAtEpochMs.compareTo(a.updatedAtEpochMs);
      if (updatedCmp != 0) {
        return updatedCmp;
      }
      final createdCmp = b.createdAtEpochMs.compareTo(a.createdAtEpochMs);
      if (createdCmp != 0) {
        return createdCmp;
      }
      return a.jobId.compareTo(b.jobId);
    });
  }

  void _replaceSafetyNetHistory(List<SafetyNetRecord> records) {
    _safetyNetHistory
      ..clear()
      ..addAll(records);
  }

  @override
  void dispose() {
    if (_isDisposed) {
      return;
    }
    _isDisposed = true;
    _jobSnapshotSubscription?.cancel();
    _itemProgressSubscription?.cancel();
    _bedsideModeSubscription?.cancel();
    _trashConfirmationSubscription?.cancel();
    super.dispose();
  }
}
