import 'dart:async';

import 'package:aeroshrink/core/contracts/batch_queue_gateway.dart';
import 'package:aeroshrink/core/generated/batch_queue_api.g.dart';
import 'package:aeroshrink/features/batch_queue/batch_queue_debug_panel.dart';
import 'package:aeroshrink/features/batch_queue/batch_queue_repository.dart';
import 'package:aeroshrink/features/batch_queue/batch_queue_strings.dart';
import 'package:aeroshrink/features/engine_debug/engine_debug_controller.dart';
import 'package:aeroshrink/features/engine_debug/engine_debug_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../engine_debug/engine_debug_controller_test.dart';

BatchJobSnapshot _makeJob({
  required String jobId,
  BatchJobTrigger trigger = BatchJobTrigger.manual,
  BatchJobStatus status = BatchJobStatus.running,
  int createdAtEpochMs = 1700000000000,
  int updatedAtEpochMs = 1700000001000,
  int totalCount = 10,
  int queuedCount = 4,
  int runningCount = 1,
  int committedCount = 5,
  int skippedNoGainCount = 0,
  int failedCount = 0,
  int cancelledCount = 0,
  int totalOriginalBytes = 100 * 1024 * 1024,
  int totalCompressedBytes = 35 * 1024 * 1024,
  int totalBytesSaved = 65 * 1024 * 1024,
  double overallProgress = 0.5,
  BatchThermalState currentThermalState = BatchThermalState.nominal,
  int thermalCooldownSecondsRemaining = 0,
  int pendingTrashCount = 5,
  bool trashCompleted = false,
  String? lastErrorMessage,
}) {
  return BatchJobSnapshot(
    jobId: jobId,
    trigger: trigger,
    status: status,
    createdAtEpochMs: createdAtEpochMs,
    updatedAtEpochMs: updatedAtEpochMs,
    totalCount: totalCount,
    queuedCount: queuedCount,
    runningCount: runningCount,
    committedCount: committedCount,
    skippedNoGainCount: skippedNoGainCount,
    failedCount: failedCount,
    cancelledCount: cancelledCount,
    totalOriginalBytes: totalOriginalBytes,
    totalCompressedBytes: totalCompressedBytes,
    totalBytesSaved: totalBytesSaved,
    overallProgress: overallProgress,
    currentThermalState: currentThermalState,
    thermalCooldownSecondsRemaining: thermalCooldownSecondsRemaining,
    pendingTrashCount: pendingTrashCount,
    trashCompleted: trashCompleted,
    lastErrorMessage: lastErrorMessage,
  );
}

BatchItemSnapshot _makeItem({
  required String itemId,
  required String jobId,
  String displayName = 'IMG_001.jpg',
  BatchMediaType mediaType = BatchMediaType.image,
  BatchItemStatus status = BatchItemStatus.queued,
  double progress = 0.0,
}) {
  return BatchItemSnapshot(
    itemId: itemId,
    jobId: jobId,
    sourceUri: 'content://media/external/images/media/$itemId',
    displayName: displayName,
    mediaType: mediaType,
    status: status,
    errorCode: BatchErrorCode.none,
    originalSizeBytes: 10 * 1024 * 1024,
    compressedSizeBytes: 3 * 1024 * 1024,
    progress: progress,
    committedUri: status == BatchItemStatus.committed
        ? 'content://media/external/images/media/new_$itemId'
        : null,
  );
}

SafetyNetRecord _makeSafetyNetRecord({
  required String recordId,
  required String jobId,
  SafetyNetTrashStatus trashStatus = SafetyNetTrashStatus.pending,
  int filesCommitted = 5,
  int filesTrashed = 0,
  int trashExpiresAtEpochMs = 0,
  int totalBytesSaved = 65 * 1024 * 1024,
}) {
  return SafetyNetRecord(
    recordId: recordId,
    jobId: jobId,
    trigger: BatchJobTrigger.manual,
    createdAtEpochMs: 1700000000000,
    trashExpiresAtEpochMs: trashExpiresAtEpochMs,
    filesCommitted: filesCommitted,
    filesTrashed: filesTrashed,
    filesSkippedNoGain: 1,
    filesFailed: 0,
    totalOriginalBytes: 100 * 1024 * 1024,
    totalCompressedBytes: 35 * 1024 * 1024,
    totalBytesSaved: totalBytesSaved,
    trashStatus: trashStatus,
  );
}

final class FakeBatchQueueGateway implements BatchQueueGateway {
  final StreamController<BatchJobSnapshot> jobSnapshotController =
      StreamController<BatchJobSnapshot>.broadcast();
  final StreamController<BatchItemProgressEvent> itemProgressController =
      StreamController<BatchItemProgressEvent>.broadcast();
  final StreamController<BedsideModeStatus> bedsideModeController =
      StreamController<BedsideModeStatus>.broadcast();
  final StreamController<TrashConfirmationEvent> trashConfirmationController =
      StreamController<TrashConfirmationEvent>.broadcast();

  final Map<String, BatchJobSnapshot> jobsById = <String, BatchJobSnapshot>{};
  final Map<String, List<BatchItemSnapshot>> itemsByJobId =
      <String, List<BatchItemSnapshot>>{};
  final List<SafetyNetRecord> safetyNetHistory = <SafetyNetRecord>[];
  final Map<String, List<SafetyNetItemMapping>> mappingsByJobId =
      <String, List<SafetyNetItemMapping>>{};

  List<BatchJobSnapshot> recoveredJobsToReturn = <BatchJobSnapshot>[];
  OvernightScheduleConfig overnightConfig = OvernightScheduleConfig(
    enabled: false,
    windowStartHour: 23,
    windowStartMinute: 0,
    windowEndHour: 6,
    windowEndMinute: 0,
    minMediaAgeMonths: 3,
    maxFilesPerNight: 200,
    minBatteryPercent: 20,
  );
  BedsideModeStatus bedsideStatus = BedsideModeStatus(
    isActive: false,
    isCharging: true,
    batteryLevelPercent: 85,
    thermalState: BatchThermalState.nominal,
    screenDimmed: false,
    idleTimerDisabled: false,
  );

  int recoverCallCount = 0;
  int pauseCallCount = 0;
  int resumeCallCount = 0;
  int cancelCallCount = 0;
  int trashCallCount = 0;
  int configureOvernightCallCount = 0;
  int cancelOvernightCallCount = 0;
  String? lastBedsideStopReason;

  Object? errorOnPause;
  Object? errorOnOvernightConfigure;
  Future<TrashOriginalsResult> Function(String jobId)? onTrashOriginals;
  Completer<List<BatchJobSnapshot>>? pendingRecoverCompleter;

  @override
  Stream<BatchJobSnapshot> get jobSnapshotStream =>
      jobSnapshotController.stream;

  @override
  Stream<BatchItemProgressEvent> get itemProgressStream =>
      itemProgressController.stream;

  @override
  Stream<BedsideModeStatus> get bedsideModeStream =>
      bedsideModeController.stream;

  @override
  Stream<TrashConfirmationEvent> get trashConfirmationStream =>
      trashConfirmationController.stream;

  @override
  Future<List<BatchJobSnapshot>> recoverAndResumeInterruptedJobs() async {
    recoverCallCount += 1;
    if (pendingRecoverCompleter != null) {
      return pendingRecoverCompleter!.future;
    }
    return List<BatchJobSnapshot>.from(recoveredJobsToReturn);
  }

  @override
  Future<BatchJobSnapshot> enqueueBatch(EnqueueBatchRequest request) async {
    final snapshot = _makeJob(
      jobId: request.jobId,
      trigger: request.trigger,
      status: BatchJobStatus.queued,
      totalCount: request.items.length,
      queuedCount: request.items.length,
      runningCount: 0,
      committedCount: 0,
      totalOriginalBytes: request.items.fold<int>(
        0,
        (sum, item) => sum + item.originalSizeBytes,
      ),
      totalCompressedBytes: 0,
      totalBytesSaved: 0,
      overallProgress: 0.0,
      pendingTrashCount: 0,
    );
    jobsById[request.jobId] = snapshot;
    itemsByJobId[request.jobId] = request.items
        .map(
          (item) => BatchItemSnapshot(
            itemId: item.itemId,
            jobId: request.jobId,
            sourceUri: item.sourceUri,
            displayName: item.displayName,
            mediaType: item.mediaType,
            status: BatchItemStatus.queued,
            errorCode: BatchErrorCode.none,
            originalSizeBytes: item.originalSizeBytes,
            compressedSizeBytes: 0,
            progress: 0.0,
          ),
        )
        .toList();
    return snapshot;
  }

  @override
  Future<BatchJobSnapshot?> getJobSnapshot(String jobId) async {
    return jobsById[jobId];
  }

  @override
  Future<List<BatchJobSnapshot>> listActiveAndRecentJobs(int limit) async {
    return jobsById.values.take(limit).toList();
  }

  @override
  Future<List<BatchItemSnapshot>> listJobItems(String jobId) async {
    return List<BatchItemSnapshot>.from(
      itemsByJobId[jobId] ?? const <BatchItemSnapshot>[],
    );
  }

  @override
  Future<void> pauseJob(String jobId) async {
    pauseCallCount += 1;
    if (errorOnPause != null) {
      throw errorOnPause!;
    }
    final existing = jobsById[jobId];
    if (existing != null) {
      jobsById[jobId] = _makeJob(
        jobId: existing.jobId,
        trigger: existing.trigger,
        status: BatchJobStatus.paused,
        updatedAtEpochMs: existing.updatedAtEpochMs + 100,
        totalCount: existing.totalCount,
        committedCount: existing.committedCount,
        totalBytesSaved: existing.totalBytesSaved,
        overallProgress: existing.overallProgress,
        pendingTrashCount: existing.pendingTrashCount,
      );
    }
  }

  @override
  Future<void> resumeJob(String jobId) async {
    resumeCallCount += 1;
    final existing = jobsById[jobId];
    if (existing != null) {
      jobsById[jobId] = _makeJob(
        jobId: existing.jobId,
        trigger: existing.trigger,
        status: BatchJobStatus.running,
        updatedAtEpochMs: existing.updatedAtEpochMs + 100,
        totalCount: existing.totalCount,
        committedCount: existing.committedCount,
        totalBytesSaved: existing.totalBytesSaved,
        overallProgress: existing.overallProgress,
        pendingTrashCount: existing.pendingTrashCount,
      );
    }
  }

  @override
  Future<void> cancelJob(String jobId) async {
    cancelCallCount += 1;
    final existing = jobsById[jobId];
    if (existing != null) {
      jobsById[jobId] = _makeJob(
        jobId: existing.jobId,
        trigger: existing.trigger,
        status: BatchJobStatus.cancelled,
        updatedAtEpochMs: existing.updatedAtEpochMs + 100,
        totalCount: existing.totalCount,
        committedCount: existing.committedCount,
        totalBytesSaved: existing.totalBytesSaved,
        overallProgress: existing.overallProgress,
        pendingTrashCount: existing.pendingTrashCount,
      );
    }
  }

  @override
  Future<TrashOriginalsResult> requestTrashOriginals(String jobId) async {
    trashCallCount += 1;
    if (onTrashOriginals != null) {
      return onTrashOriginals!(jobId);
    }
    return TrashOriginalsResult(
      jobId: jobId,
      status: TrashOutcomeStatus.nothingToTrash,
      requestedCount: 0,
      trashedCount: 0,
      skippedNonGalleryCount: 0,
      bytesMarkedForTrash: 0,
      trashExpiresAtEpochMs: 0,
    );
  }

  @override
  Future<List<SafetyNetRecord>> listSafetyNetHistory(int limit) async {
    return safetyNetHistory.take(limit).toList();
  }

  @override
  Future<List<SafetyNetItemMapping>> listSafetyNetMappings(String jobId) async {
    return List<SafetyNetItemMapping>.from(
      mappingsByJobId[jobId] ?? const <SafetyNetItemMapping>[],
    );
  }

  @override
  Future<void> configureOvernightShrink(OvernightScheduleConfig config) async {
    configureOvernightCallCount += 1;
    if (errorOnOvernightConfigure != null) {
      throw errorOnOvernightConfigure!;
    }
    overnightConfig = config;
  }

  @override
  Future<OvernightScheduleConfig> getOvernightConfig() async {
    return overnightConfig;
  }

  @override
  Future<void> cancelOvernightShrink() async {
    cancelOvernightCallCount += 1;
    overnightConfig = OvernightScheduleConfig(
      enabled: false,
      windowStartHour: overnightConfig.windowStartHour,
      windowStartMinute: overnightConfig.windowStartMinute,
      windowEndHour: overnightConfig.windowEndHour,
      windowEndMinute: overnightConfig.windowEndMinute,
      minMediaAgeMonths: overnightConfig.minMediaAgeMonths,
      preset: overnightConfig.preset,
      outputFormat: overnightConfig.outputFormat,
      maxFilesPerNight: overnightConfig.maxFilesPerNight,
      minBatteryPercent: overnightConfig.minBatteryPercent,
    );
  }

  @override
  Future<BedsideModeStatus> startBedsideMode(String jobId) async {
    bedsideStatus = BedsideModeStatus(
      isActive: true,
      isCharging: true,
      batteryLevelPercent: 88,
      thermalState: BatchThermalState.nominal,
      screenDimmed: true,
      idleTimerDisabled: true,
      activeJobId: jobId,
    );
    return bedsideStatus;
  }

  @override
  Future<BedsideModeStatus> stopBedsideMode(String reason) async {
    lastBedsideStopReason = reason;
    bedsideStatus = BedsideModeStatus(
      isActive: false,
      isCharging: true,
      batteryLevelPercent: 88,
      thermalState: BatchThermalState.nominal,
      screenDimmed: false,
      idleTimerDisabled: false,
      stopReason: reason,
    );
    return bedsideStatus;
  }

  @override
  Future<BedsideModeStatus> getBedsideModeStatus() async {
    return bedsideStatus;
  }

  @override
  void dispose() {
    jobSnapshotController.close();
    itemProgressController.close();
    bedsideModeController.close();
    trashConfirmationController.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PigeonBatchQueueGateway', () {
    test('forwards all 4 progress callbacks to broadcast streams and disposes safely', () async {
      final gateway = PigeonBatchQueueGateway();

      final snapshots = <BatchJobSnapshot>[];
      final itemEvents = <BatchItemProgressEvent>[];
      final bedsideEvents = <BedsideModeStatus>[];
      final trashEvents = <TrashConfirmationEvent>[];

      final sub1 = gateway.jobSnapshotStream.listen(snapshots.add);
      final sub2 = gateway.itemProgressStream.listen(itemEvents.add);
      final sub3 = gateway.bedsideModeStream.listen(bedsideEvents.add);
      final sub4 = gateway.trashConfirmationStream.listen(trashEvents.add);

      final job = _makeJob(jobId: 'job_stream_1');
      gateway.onJobSnapshotUpdated(job);
      gateway.onItemProgressUpdated(
        'job_stream_1',
        'item_1',
        0.75,
        BatchItemStatus.running,
      );
      gateway.onBedsideModeChanged(
        BedsideModeStatus(
          isActive: true,
          isCharging: true,
          batteryLevelPercent: 95,
          thermalState: BatchThermalState.nominal,
          screenDimmed: true,
          idleTimerDisabled: true,
          activeJobId: 'job_stream_1',
        ),
      );
      gateway.onTrashConfirmationRequired('job_stream_1', 5);

      await Future<void>.delayed(Duration.zero);

      expect(snapshots, hasLength(1));
      expect(snapshots.first.jobId, 'job_stream_1');
      expect(itemEvents, hasLength(1));
      expect(itemEvents.first.itemId, 'item_1');
      expect(itemEvents.first.progress, closeTo(0.75, 0.001));
      expect(itemEvents.first.status, BatchItemStatus.running);
      expect(bedsideEvents, hasLength(1));
      expect(bedsideEvents.first.isActive, isTrue);
      expect(trashEvents, hasLength(1));
      expect(trashEvents.first.pendingCount, 5);

      gateway.dispose();
      // Calling dispose twice and emitting after dispose must be safe no-ops.
      gateway.dispose();
      gateway.onJobSnapshotUpdated(job);
      gateway.onItemProgressUpdated(
        'job_stream_1',
        'item_2',
        1.0,
        BatchItemStatus.committed,
      );
      gateway.onTrashConfirmationRequired('job_stream_1', 1);

      await sub1.cancel();
      await sub2.cancel();
      await sub3.cancel();
      await sub4.cancel();
    });
  });

  group('BatchQueueRepository', () {
    late FakeBatchQueueGateway gateway;
    late BatchQueueRepository repository;

    setUp(() {
      gateway = FakeBatchQueueGateway();
      repository = BatchQueueRepository(gateway: gateway);
    });

    tearDown(() {
      repository.dispose();
      gateway.dispose();
    });

    test('initialize recovers interrupted jobs, loads state, and never auto-trashes', () async {
      final recovered = _makeJob(
        jobId: 'job_recovered',
        status: BatchJobStatus.running,
        totalBytesSaved: 20 * 1024 * 1024,
      );
      gateway.recoveredJobsToReturn = <BatchJobSnapshot>[recovered];
      gateway.jobsById[recovered.jobId] = recovered;
      gateway.safetyNetHistory.add(
        _makeSafetyNetRecord(
          recordId: 'sn_1',
          jobId: recovered.jobId,
          trashStatus: SafetyNetTrashStatus.pending,
        ),
      );

      await repository.initialize();

      expect(gateway.recoverCallCount, 1);
      expect(gateway.trashCallCount, 0);
      expect(repository.isInitialized, isTrue);
      expect(repository.recoveredJobs, hasLength(1));
      expect(repository.jobs.first.jobId, 'job_recovered');
      expect(repository.aggregateBytesSaved, 20 * 1024 * 1024);
      expect(repository.overnightConfig?.enabled, isFalse);
      expect(repository.safetyNetHistory, hasLength(1));
      expect(repository.bedsideModeStatus?.isActive, isFalse);
      expect(repository.lastErrorMessage, isNull);
    });

    test('enqueueBatch and live snapshot/item streams update progress & aggregate savings', () async {
      await repository.initialize();

      final request = EnqueueBatchRequest(
        jobId: 'job_live',
        trigger: BatchJobTrigger.manual,
        preset: BatchPreset.smartBalance,
        outputFormat: BatchOutputFormat.autoOptimal,
        stripPrivacyMetadata: false,
        autoCommitToGallery: true,
        items: <BatchItemInput>[
          BatchItemInput(
            itemId: 'item_a',
            sourceUri: '/storage/emulated/0/DCIM/IMG_A.jpg',
            displayName: 'IMG_A.jpg',
            mediaType: BatchMediaType.image,
            originalSizeBytes: 12 * 1024 * 1024,
          ),
        ],
      );

      final enqueued = await repository.enqueueBatch(request);
      expect(enqueued, isNotNull);
      expect(repository.jobs.first.jobId, 'job_live');
      expect(gateway.trashCallCount, 0);

      await repository.refreshJobItems('job_live');
      expect(repository.itemsForJob('job_live'), hasLength(1));

      // Live item progress event updates both live map and loaded item snapshot.
      gateway.itemProgressController.add((
        jobId: 'job_live',
        itemId: 'item_a',
        progress: 0.65,
        status: BatchItemStatus.running,
      ));

      // Live job snapshot event updates aggregate bytes saved and thermal state.
      gateway.jobSnapshotController.add(
        _makeJob(
          jobId: 'job_live',
          status: BatchJobStatus.awaitingTrash,
          totalCount: 1,
          queuedCount: 0,
          runningCount: 0,
          committedCount: 1,
          totalOriginalBytes: 12 * 1024 * 1024,
          totalCompressedBytes: 4 * 1024 * 1024,
          totalBytesSaved: 8 * 1024 * 1024,
          overallProgress: 1.0,
          currentThermalState: BatchThermalState.fair,
          pendingTrashCount: 1,
        ),
      );

      gateway.trashConfirmationController.add((
        jobId: 'job_live',
        pendingCount: 1,
      ));

      await Future<void>.delayed(Duration.zero);

      expect(repository.liveProgressForItem('item_a')?.progress, closeTo(0.65, 0.001));
      expect(repository.itemsForJob('job_live').first.status, BatchItemStatus.running);
      expect(repository.jobs.first.status, BatchJobStatus.awaitingTrash);
      expect(repository.jobs.first.currentThermalState, BatchThermalState.fair);
      expect(repository.aggregateBytesSaved, 8 * 1024 * 1024);
      expect(repository.pendingTrashConfirmation?.jobId, 'job_live');
      expect(gateway.trashCallCount, 0);
    });

    test('pauseJob, resumeJob, cancelJob transition snapshots and surface errors cleanly', () async {
      gateway.jobsById['job_ctrl'] = _makeJob(
        jobId: 'job_ctrl',
        status: BatchJobStatus.running,
      );
      await repository.initialize();

      await repository.pauseJob('job_ctrl');
      expect(gateway.pauseCallCount, 1);
      expect(repository.jobs.first.status, BatchJobStatus.paused);

      await repository.resumeJob('job_ctrl');
      expect(gateway.resumeCallCount, 1);
      expect(repository.jobs.first.status, BatchJobStatus.running);

      await repository.cancelJob('job_ctrl');
      expect(gateway.cancelCallCount, 1);
      expect(repository.jobs.first.status, BatchJobStatus.cancelled);

      // Verify zero silent catch: error surfaces in lastErrorMessage.
      gateway.errorOnPause = StateError('Queue mutex unavailable');
      await repository.pauseJob('job_ctrl');
      expect(repository.lastErrorMessage, contains('Queue mutex unavailable'));

      repository.clearError();
      expect(repository.lastErrorMessage, isNull);
    });

    test('requestTrashOriginals handles trashed, userCancelled, and Android <11 requiresManualConfirmation', () async {
      const jobId = 'job_trash_flow';
      gateway.jobsById[jobId] = _makeJob(
        jobId: jobId,
        status: BatchJobStatus.awaitingTrash,
        overallProgress: 1.0,
        pendingTrashCount: 3,
      );
      gateway.safetyNetHistory.add(
        _makeSafetyNetRecord(
          recordId: 'sn_trash',
          jobId: jobId,
          trashStatus: SafetyNetTrashStatus.pending,
          filesCommitted: 3,
          filesTrashed: 0,
        ),
      );
      gateway.mappingsByJobId[jobId] = <SafetyNetItemMapping>[
        SafetyNetItemMapping(
          mappingId: 'map_1',
          jobId: jobId,
          itemId: 'item_1',
          originalUri: 'content://media/external/images/media/101',
          compressedUri: 'content://media/external/images/media/201',
          displayName: 'IMG_101.jpg',
          originalSizeBytes: 8 * 1024 * 1024,
          compressedSizeBytes: 2 * 1024 * 1024,
          committedAtEpochMs: 1700000000000,
        ),
      ];

      await repository.initialize();

      // 1. User cancels OS trash prompt -> originals kept untouched.
      gateway.onTrashOriginals = (id) async {
        gateway.safetyNetHistory
          ..clear()
          ..add(
            _makeSafetyNetRecord(
              recordId: 'sn_trash',
              jobId: id,
              trashStatus: SafetyNetTrashStatus.userCancelled,
              filesCommitted: 3,
              filesTrashed: 0,
            ),
          );
        return TrashOriginalsResult(
          jobId: id,
          status: TrashOutcomeStatus.userCancelled,
          requestedCount: 3,
          trashedCount: 0,
          skippedNonGalleryCount: 0,
          bytesMarkedForTrash: 0,
          trashExpiresAtEpochMs: 0,
          message: 'User tapped Deny on OS Trash sheet.',
        );
      };

      final cancelled = await repository.requestTrashOriginals(jobId);
      expect(cancelled?.status, TrashOutcomeStatus.userCancelled);
      expect(repository.lastTrashResult?.status, TrashOutcomeStatus.userCancelled);
      expect(
        repository.safetyNetHistory.first.trashStatus,
        SafetyNetTrashStatus.userCancelled,
      );

      // 2. Android API 26-29 fallback -> requiresManualConfirmation (never silent delete).
      gateway.onTrashOriginals = (id) async {
        gateway.safetyNetHistory
          ..clear()
          ..add(
            _makeSafetyNetRecord(
              recordId: 'sn_trash',
              jobId: id,
              trashStatus: SafetyNetTrashStatus.manualRequired,
              filesCommitted: 3,
              filesTrashed: 0,
            ),
          );
        return TrashOriginalsResult(
          jobId: id,
          status: TrashOutcomeStatus.requiresManualConfirmation,
          requestedCount: 3,
          trashedCount: 0,
          skippedNonGalleryCount: 0,
          bytesMarkedForTrash: 0,
          trashExpiresAtEpochMs: 0,
          message: 'API 29 lacks MediaStore.createTrashRequest.',
        );
      };

      final manual = await repository.requestTrashOriginals(jobId);
      expect(manual?.status, TrashOutcomeStatus.requiresManualConfirmation);
      expect(
        repository.safetyNetHistory.first.trashStatus,
        SafetyNetTrashStatus.manualRequired,
      );

      // 3. Confirmed OS Trash (Android API 30+ / iOS Recently Deleted 30 days).
      const thirtyDaysMs = 30 * 24 * 60 * 60 * 1000;
      const expiresAtMs = 1700000000000 + thirtyDaysMs;
      gateway.onTrashOriginals = (id) async {
        gateway.jobsById[id] = _makeJob(
          jobId: id,
          status: BatchJobStatus.completed,
          overallProgress: 1.0,
          pendingTrashCount: 0,
          trashCompleted: true,
        );
        gateway.safetyNetHistory
          ..clear()
          ..add(
            _makeSafetyNetRecord(
              recordId: 'sn_trash',
              jobId: id,
              trashStatus: SafetyNetTrashStatus.trashed,
              filesCommitted: 3,
              filesTrashed: 3,
              trashExpiresAtEpochMs: expiresAtMs,
            ),
          );
        gateway.mappingsByJobId[id] = <SafetyNetItemMapping>[
          SafetyNetItemMapping(
            mappingId: 'map_1',
            jobId: id,
            itemId: 'item_1',
            originalUri: 'content://media/external/images/media/101',
            compressedUri: 'content://media/external/images/media/201',
            displayName: 'IMG_101.jpg',
            originalSizeBytes: 8 * 1024 * 1024,
            compressedSizeBytes: 2 * 1024 * 1024,
            committedAtEpochMs: 1700000000000,
            trashedAtEpochMs: 1700000000000,
            trashExpiresAtEpochMs: expiresAtMs,
          ),
        ];
        return TrashOriginalsResult(
          jobId: id,
          status: TrashOutcomeStatus.trashed,
          requestedCount: 3,
          trashedCount: 3,
          skippedNonGalleryCount: 0,
          bytesMarkedForTrash: 24 * 1024 * 1024,
          trashExpiresAtEpochMs: expiresAtMs,
        );
      };

      final trashed = await repository.requestTrashOriginals(jobId);
      expect(trashed?.status, TrashOutcomeStatus.trashed);
      expect(trashed?.trashExpiresAtEpochMs, expiresAtMs);
      expect(repository.jobs.first.status, BatchJobStatus.completed);
      expect(repository.jobs.first.trashCompleted, isTrue);
      expect(
        repository.safetyNetHistory.first.trashStatus,
        SafetyNetTrashStatus.trashed,
      );
      expect(repository.safetyNetHistory.first.trashExpiresAtEpochMs, expiresAtMs);
      expect(
        repository.safetyNetMappingsForJob(jobId).first.trashExpiresAtEpochMs,
        expiresAtMs,
      );
    });

    test('configureOvernightShrink and cancelOvernightShrink update persisted schedule', () async {
      await repository.initialize();
      expect(repository.overnightConfig?.enabled, isFalse);

      await repository.configureOvernightShrink(
        OvernightScheduleConfig(
          enabled: true,
          windowStartHour: 22,
          windowStartMinute: 30,
          windowEndHour: 5,
          windowEndMinute: 30,
          minMediaAgeMonths: 6,
          maxFilesPerNight: 150,
          minBatteryPercent: 25,
        ),
      );

      expect(gateway.configureOvernightCallCount, 1);
      expect(repository.overnightConfig?.enabled, isTrue);
      expect(repository.overnightConfig?.windowStartHour, 22);
      expect(repository.overnightConfig?.minMediaAgeMonths, 6);

      await repository.cancelOvernightShrink();
      expect(gateway.cancelOvernightCallCount, 1);
      expect(repository.overnightConfig?.enabled, isFalse);

      gateway.errorOnOvernightConfigure = Exception('WorkManager rejected');
      await repository.configureOvernightShrink(
        OvernightScheduleConfig(enabled: true),
      );
      expect(repository.lastErrorMessage, contains('WorkManager rejected'));
    });

    test('startBedsideMode, stopBedsideMode, and auto-stop stream update status', () async {
      await repository.initialize();

      final started = await repository.startBedsideMode('job_bedside');
      expect(started?.isActive, isTrue);
      expect(repository.bedsideModeStatus?.screenDimmed, isTrue);
      expect(repository.bedsideModeStatus?.idleTimerDisabled, isTrue);

      // Simulate native auto-stop when user unplugs charger.
      gateway.bedsideModeController.add(
        BedsideModeStatus(
          isActive: false,
          isCharging: false,
          batteryLevelPercent: 84,
          thermalState: BatchThermalState.nominal,
          screenDimmed: false,
          idleTimerDisabled: false,
          stopReason: 'unplugged',
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(repository.bedsideModeStatus?.isActive, isFalse);
      expect(repository.bedsideModeStatus?.isCharging, isFalse);
      expect(repository.bedsideModeStatus?.stopReason, 'unplugged');

      await repository.startBedsideMode('job_bedside');
      final stopped = await repository.stopBedsideMode('user_stopped');
      expect(stopped?.isActive, isFalse);
      expect(gateway.lastBedsideStopReason, 'user_stopped');
    });

    test('handles dispose cleanly while initialize recovery is in flight', () async {
      final completer = Completer<List<BatchJobSnapshot>>();
      gateway.pendingRecoverCompleter = completer;

      final initFuture = repository.initialize();
      repository.dispose();
      completer.complete(<BatchJobSnapshot>[]);
      await initFuture;
    });
  });

  group('BatchQueueDebugPanel widget tests', () {
    testWidgets(
      'renders active job, Move Originals to Trash button, Android <11 notice, Overnight, Bedside, and 30-day Safety Net card',
      (tester) async {
        final gateway = FakeBatchQueueGateway();
        const jobId = 'job_ui_1';
        gateway.jobsById[jobId] = _makeJob(
          jobId: jobId,
          status: BatchJobStatus.awaitingTrash,
          overallProgress: 1.0,
          currentThermalState: BatchThermalState.fair,
          pendingTrashCount: 4,
        );
        gateway.itemsByJobId[jobId] = <BatchItemSnapshot>[
          _makeItem(
            itemId: 'item_1',
            jobId: jobId,
            displayName: 'VID_4K_001.mp4',
            mediaType: BatchMediaType.video,
            status: BatchItemStatus.committed,
            progress: 1.0,
          ),
        ];
        gateway.safetyNetHistory.add(
          _makeSafetyNetRecord(
            recordId: 'sn_ui_1',
            jobId: jobId,
            trashStatus: SafetyNetTrashStatus.pending,
            filesCommitted: 4,
            filesTrashed: 0,
          ),
        );
        gateway.mappingsByJobId[jobId] = <SafetyNetItemMapping>[
          SafetyNetItemMapping(
            mappingId: 'map_ui_1',
            jobId: jobId,
            itemId: 'item_1',
            originalUri: 'content://media/1',
            compressedUri: 'content://media/2',
            displayName: 'VID_4K_001.mp4',
            originalSizeBytes: 50 * 1024 * 1024,
            compressedSizeBytes: 15 * 1024 * 1024,
            committedAtEpochMs: 1700000000000,
          ),
        ];
        gateway.onTrashOriginals = (id) async {
          gateway.safetyNetHistory
            ..clear()
            ..add(
              _makeSafetyNetRecord(
                recordId: 'sn_ui_1',
                jobId: id,
                trashStatus: SafetyNetTrashStatus.manualRequired,
                filesCommitted: 4,
                filesTrashed: 0,
              ),
            );
          return TrashOriginalsResult(
            jobId: id,
            status: TrashOutcomeStatus.requiresManualConfirmation,
            requestedCount: 4,
            trashedCount: 0,
            skippedNonGalleryCount: 0,
            bytesMarkedForTrash: 0,
            trashExpiresAtEpochMs: 0,
          );
        };

        final repository = BatchQueueRepository(gateway: gateway);
        await repository.initialize();

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                key: const Key('test_scroll'),
                child: BatchQueueDebugPanel(repository: repository),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('batch_queue_debug_panel')), findsOneWidget);
        expect(find.text(jobId), findsWidgets);
        expect(find.text(BatchQueueStrings.thermalFair), findsOneWidget);
        expect(
          find.byKey(const Key('batch_trash_button_$jobId')),
          findsOneWidget,
        );
        expect(
          find.textContaining(BatchQueueStrings.moveOriginalsToTrashButton),
          findsOneWidget,
        );

        // Tap explicit "Move Originals to Trash" button.
        await tester.tap(find.byKey(const Key('batch_trash_button_$jobId')));
        await tester.pumpAndSettle();

        expect(gateway.trashCallCount, 1);
        expect(
          find.text(BatchQueueStrings.trashOutcomeRequiresManualConfirmation),
          findsOneWidget,
        );

        // Verify 30-Day Safety Net History card and mapping inspection.
        final scrollable = find.byType(Scrollable).first;
        await tester.scrollUntilVisible(
          find.byKey(const Key('safety_net_history_card')),
          150,
          scrollable: scrollable,
        );
        expect(find.text(BatchQueueStrings.safetyNetSectionTitle), findsOneWidget);
        expect(
          find.text(BatchQueueStrings.safetyNetStatusManualRequired),
          findsOneWidget,
        );

        await tester.scrollUntilVisible(
          find.byKey(const Key('safety_net_mappings_button_$jobId')),
          150,
          scrollable: scrollable,
        );
        await tester.tap(
          find.byKey(const Key('safety_net_mappings_button_$jobId')),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('VID_4K_001.mp4'), findsOneWidget);

        repository.dispose();
        gateway.dispose();
      },
    );

    testWidgets(
      'EngineDebugScreen mounts BatchQueueDebugPanel when batchQueueRepository is provided',
      (tester) async {
        final mediaGateway = FakeMediaEngineGateway();
        final debugController = EngineDebugController(
          gateway: mediaGateway,
          filePicker: FakeDebugFilePicker(),
        );
        final batchGateway = FakeBatchQueueGateway();
        final batchRepository = BatchQueueRepository(gateway: batchGateway);
        await batchRepository.initialize();

        await tester.pumpWidget(
          MaterialApp(
            home: EngineDebugScreen(
              controller: debugController,
              batchQueueRepository: batchRepository,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final listScrollable = find
            .descendant(
              of: find.byKey(const Key('engine_debug_list')),
              matching: find.byType(Scrollable),
            )
            .first;

        await tester.scrollUntilVisible(
          find.byKey(const Key('batch_queue_debug_panel')),
          200,
          scrollable: listScrollable,
        );
        expect(find.byKey(const Key('batch_queue_debug_panel')), findsOneWidget);

        batchRepository.dispose();
        batchGateway.dispose();
        debugController.dispose();
        mediaGateway.dispose();
      },
    );
  });
}
