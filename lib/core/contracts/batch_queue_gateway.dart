import 'dart:async';

import 'package:flutter/services.dart';

import '../generated/batch_queue_api.g.dart';

typedef BatchItemProgressEvent = ({
  String jobId,
  String itemId,
  double progress,
  BatchItemStatus status,
});

typedef TrashConfirmationEvent = ({
  String jobId,
  int pendingCount,
});

abstract interface class BatchQueueGateway {
  Future<BatchJobSnapshot> enqueueBatch(EnqueueBatchRequest request);
  Future<BatchJobSnapshot?> getJobSnapshot(String jobId);
  Future<List<BatchJobSnapshot>> listActiveAndRecentJobs(int limit);
  Future<List<BatchItemSnapshot>> listJobItems(String jobId);
  Future<void> pauseJob(String jobId);
  Future<void> resumeJob(String jobId);
  Future<void> cancelJob(String jobId);
  Future<List<BatchJobSnapshot>> recoverAndResumeInterruptedJobs();

  /// Explicit user-confirmed OS Trash request. Never invoked automatically.
  Future<TrashOriginalsResult> requestTrashOriginals(String jobId);
  Future<List<GalleryUriProbe>> probeGalleryUris(List<String> uris);
  Future<TrashOriginalsResult> requestTrashUris(
    String jobId,
    List<String> originalUris,
  );
  Future<List<SafetyNetRecord>> listSafetyNetHistory(int limit);
  Future<List<SafetyNetItemMapping>> listSafetyNetMappings(String jobId);

  Future<void> configureOvernightShrink(OvernightScheduleConfig config);
  Future<OvernightScheduleConfig> getOvernightConfig();
  Future<void> cancelOvernightShrink();

  Future<BedsideModeStatus> startBedsideMode(String jobId);
  Future<BedsideModeStatus> stopBedsideMode(String reason);
  Future<BedsideModeStatus> getBedsideModeStatus();

  Stream<BatchJobSnapshot> get jobSnapshotStream;
  Stream<BatchItemProgressEvent> get itemProgressStream;
  Stream<BedsideModeStatus> get bedsideModeStream;
  Stream<TrashConfirmationEvent> get trashConfirmationStream;

  void dispose();
}

final class PigeonBatchQueueGateway
    implements BatchQueueGateway, BatchQueueProgressApi {
  PigeonBatchQueueGateway({
    BatchQueueHostApi? hostApi,
    BinaryMessenger? binaryMessenger,
  })  : _hostApi =
            hostApi ?? BatchQueueHostApi(binaryMessenger: binaryMessenger),
        _binaryMessenger = binaryMessenger {
    BatchQueueProgressApi.setUp(this, binaryMessenger: _binaryMessenger);
  }

  final BatchQueueHostApi _hostApi;
  final BinaryMessenger? _binaryMessenger;

  final StreamController<BatchJobSnapshot> _jobSnapshotController =
      StreamController<BatchJobSnapshot>.broadcast();
  final StreamController<BatchItemProgressEvent> _itemProgressController =
      StreamController<BatchItemProgressEvent>.broadcast();
  final StreamController<BedsideModeStatus> _bedsideModeController =
      StreamController<BedsideModeStatus>.broadcast();
  final StreamController<TrashConfirmationEvent> _trashConfirmationController =
      StreamController<TrashConfirmationEvent>.broadcast();

  bool _disposed = false;

  @override
  Stream<BatchJobSnapshot> get jobSnapshotStream =>
      _jobSnapshotController.stream;

  @override
  Stream<BatchItemProgressEvent> get itemProgressStream =>
      _itemProgressController.stream;

  @override
  Stream<BedsideModeStatus> get bedsideModeStream =>
      _bedsideModeController.stream;

  @override
  Stream<TrashConfirmationEvent> get trashConfirmationStream =>
      _trashConfirmationController.stream;

  @override
  Future<BatchJobSnapshot> enqueueBatch(EnqueueBatchRequest request) {
    return _hostApi.enqueueBatch(request);
  }

  @override
  Future<BatchJobSnapshot?> getJobSnapshot(String jobId) {
    return _hostApi.getJobSnapshot(jobId);
  }

  @override
  Future<List<BatchJobSnapshot>> listActiveAndRecentJobs(int limit) {
    return _hostApi.listActiveAndRecentJobs(limit);
  }

  @override
  Future<List<BatchItemSnapshot>> listJobItems(String jobId) {
    return _hostApi.listJobItems(jobId);
  }

  @override
  Future<void> pauseJob(String jobId) {
    return _hostApi.pauseJob(jobId);
  }

  @override
  Future<void> resumeJob(String jobId) {
    return _hostApi.resumeJob(jobId);
  }

  @override
  Future<void> cancelJob(String jobId) {
    return _hostApi.cancelJob(jobId);
  }

  @override
  Future<List<BatchJobSnapshot>> recoverAndResumeInterruptedJobs() {
    return _hostApi.recoverAndResumeInterruptedJobs();
  }

  @override
  Future<TrashOriginalsResult> requestTrashOriginals(String jobId) {
    return _hostApi.requestTrashOriginals(jobId);
  }

  @override
  Future<List<GalleryUriProbe>> probeGalleryUris(List<String> uris) {
    return _hostApi.probeGalleryUris(uris);
  }

  @override
  Future<TrashOriginalsResult> requestTrashUris(
    String jobId,
    List<String> originalUris,
  ) {
    return _hostApi.requestTrashUris(jobId, originalUris);
  }

  @override
  Future<List<SafetyNetRecord>> listSafetyNetHistory(int limit) {
    return _hostApi.listSafetyNetHistory(limit);
  }

  @override
  Future<List<SafetyNetItemMapping>> listSafetyNetMappings(String jobId) {
    return _hostApi.listSafetyNetMappings(jobId);
  }

  @override
  Future<void> configureOvernightShrink(OvernightScheduleConfig config) {
    return _hostApi.configureOvernightShrink(config);
  }

  @override
  Future<OvernightScheduleConfig> getOvernightConfig() {
    return _hostApi.getOvernightConfig();
  }

  @override
  Future<void> cancelOvernightShrink() {
    return _hostApi.cancelOvernightShrink();
  }

  @override
  Future<BedsideModeStatus> startBedsideMode(String jobId) {
    return _hostApi.startBedsideMode(jobId);
  }

  @override
  Future<BedsideModeStatus> stopBedsideMode(String reason) {
    return _hostApi.stopBedsideMode(reason);
  }

  @override
  Future<BedsideModeStatus> getBedsideModeStatus() {
    return _hostApi.getBedsideModeStatus();
  }

  @override
  void onJobSnapshotUpdated(BatchJobSnapshot snapshot) {
    if (!_disposed && !_jobSnapshotController.isClosed) {
      _jobSnapshotController.add(snapshot);
    }
  }

  @override
  void onItemProgressUpdated(
    String jobId,
    String itemId,
    double progress,
    BatchItemStatus status,
  ) {
    if (!_disposed && !_itemProgressController.isClosed) {
      _itemProgressController.add((
        jobId: jobId,
        itemId: itemId,
        progress: progress,
        status: status,
      ));
    }
  }

  @override
  void onBedsideModeChanged(BedsideModeStatus status) {
    if (!_disposed && !_bedsideModeController.isClosed) {
      _bedsideModeController.add(status);
    }
  }

  @override
  void onTrashConfirmationRequired(String jobId, int pendingCount) {
    if (!_disposed && !_trashConfirmationController.isClosed) {
      _trashConfirmationController.add((
        jobId: jobId,
        pendingCount: pendingCount,
      ));
    }
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    BatchQueueProgressApi.setUp(null, binaryMessenger: _binaryMessenger);
    _jobSnapshotController.close();
    _itemProgressController.close();
    _bedsideModeController.close();
    _trashConfirmationController.close();
  }
}
