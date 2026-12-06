import 'dart:async';

import 'package:aeroshrink/core/contracts/batch_queue_gateway.dart';
import 'package:aeroshrink/core/contracts/media_scanner_gateway.dart';
import 'package:aeroshrink/core/generated/batch_queue_api.g.dart';
import 'package:aeroshrink/core/generated/media_scanner_api.g.dart';
import 'package:aeroshrink/features/batch_queue/batch_queue_repository.dart';
import 'package:aeroshrink/features/bloat_radar/bloat_radar_controller.dart';
import 'package:aeroshrink/features/safety_net/compression_history_page.dart';
import 'package:aeroshrink/features/safety_net/reclaim_originals_page.dart';
import 'package:aeroshrink/l10n/aeroshrink_locales.dart';
import 'package:aeroshrink/l10n/aeroshrink_strings.dart';
import 'package:aeroshrink/theme/aeroshrink_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('history trash shows the snackbar and cancel keeps the batch waiting',
      (tester) async {
    final batch = _HistoryBatch();
    final repo = BatchQueueRepository(gateway: batch);
    final controller = BloatRadarController(
      scanner: _QuietScanner(),
      batchQueue: batch,
    );
    addTearDown(repo.dispose);
    addTearDown(controller.dispose);
    addTearDown(batch.dispose);

    await tester.pumpWidget(_app(CompressionHistoryPage(
      controller: controller,
      repository: repo,
    )));
    await tester.pumpAndSettle();

    expect(find.text('Waiting to remove originals'), findsOneWidget);
    expect(find.byKey(const Key('history-pending-badge')), findsNothing);

    await tester.tap(find.byKey(const Key('history-job-job-1')));
    await tester.pumpAndSettle();
    batch.nextStatus = TrashOutcomeStatus.userCancelled;
    await tester.tap(find.byKey(const Key('history-trash-job')));
    await tester.pumpAndSettle();
    expect(find.text('Moved to trash'), findsNothing);
    expect(find.byKey(const Key('history-trash-job')), findsOneWidget);

    batch.nextStatus = TrashOutcomeStatus.trashed;
    await tester.tap(find.byKey(const Key('history-trash-job')));
    await tester.pumpAndSettle();
    expect(find.text('Moved to trash'), findsOneWidget);
    expect(batch.trashCalls, 2);
  });

  testWidgets('reclaim scan trashes only the two selected originals', (tester) async {
    final batch = _ReclaimBatch();
    final repo = BatchQueueRepository(gateway: batch);
    final controller = BloatRadarController(
      scanner: _QuietScanner(),
      batchQueue: batch,
    );
    addTearDown(repo.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_app(ReclaimOriginalsPage(
      controller: controller,
      repository: repo,
    )));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('reclaim-row-a')), findsOneWidget);
    expect(find.byKey(const Key('reclaim-row-b')), findsOneWidget);
    expect(find.byKey(const Key('reclaim-row-c')), findsOneWidget);
    expect(find.textContaining('orig-missing'), findsNothing);
    expect(find.textContaining('copy-missing'), findsNothing);

    await tester.tap(find.byKey(const Key('reclaim-row-a')));
    await tester.tap(find.byKey(const Key('reclaim-row-b')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('reclaim-trash')));
    await tester.pumpAndSettle();

    expect(batch.trashedUris, ['content://orig/a', 'content://orig/b']);
    expect(find.text('Moved to trash'), findsOneWidget);
  });
}

Widget _app(Widget home) {
  return MaterialApp(
    theme: AeroShrinkTheme.light(),
    locale: const Locale('en'),
    localizationsDelegates: aeroshrinkLocalizationDelegates,
    supportedLocales: AeroShrinkLocales.supported,
    home: home,
  );
}

class _QuietScanner implements MediaScannerGateway {
  @override
  Future<LibraryAccessLevel> getLibraryAccessLevel() async =>
      LibraryAccessLevel.authorized;
  @override
  Future<LibraryAccessLevel> requestLibraryAccess() async =>
      LibraryAccessLevel.authorized;
  @override
  Future<LibraryAccessLevel> openLimitedLibraryPicker() async =>
      LibraryAccessLevel.authorized;
  @override
  Future<LibraryScanSummary> scanLibraryHeaders() async => LibraryScanSummary(
        totalItems: 0,
        totalBytes: 0,
        scanDurationMs: 1,
        scannedAtEpochMs: 1,
        accessLevel: LibraryAccessLevel.authorized,
      );
  @override
  Future<List<ScannedMediaHeader>> fetchHeaderChunk(int offset, int limit) async =>
      const [];
  @override
  Future<List<ScannedMediaHeader>> enrichHeaderSizes(List<String> assetIds) async =>
      const [];
  @override
  Future<List<ThumbnailResult>> loadThumbnails(List<ThumbnailRequest> requests) async =>
      const [];
  @override
  Future<PreviewResult> prepareBeforeAfterPreview(PreviewRequest request) =>
      throw UnimplementedError();
  @override
  Future<void> cancelPreview(String assetId) async {}
  @override
  Future<int> cleanupPreviewTemps() async => 0;
  @override
  Future<PreviewTextureHandle> createPreviewTexture() => throw UnimplementedError();
  @override
  Future<void> setPreviewTextureSource(int textureId, String absolutePath) async {}
  @override
  Future<void> playPreviewTexture(int textureId) async {}
  @override
  Future<void> pausePreviewTexture(int textureId) async {}
  @override
  Future<void> disposePreviewTexture(int textureId) async {}
  @override
  Stream<({double progress, int itemsIndexed})> get scanProgressStream =>
      const Stream.empty();
  @override
  Stream<LibraryAccessLevel> get accessLevelStream => const Stream.empty();
  @override
  void dispose() {}
}

class _HistoryBatch implements BatchQueueGateway {
  TrashOutcomeStatus nextStatus = TrashOutcomeStatus.userCancelled;
  int trashCalls = 0;

  @override
  Future<List<BatchJobSnapshot>> listActiveAndRecentJobs(int limit) async => [
        _job(trashCalls > 0 && nextStatus == TrashOutcomeStatus.trashed),
      ];

  @override
  Future<List<SafetyNetRecord>> listSafetyNetHistory(int limit) async => [
        SafetyNetRecord(
          recordId: 'rec',
          jobId: 'job-1',
          trigger: BatchJobTrigger.manual,
          createdAtEpochMs: 1700000000000,
          trashExpiresAtEpochMs: 0,
          filesCommitted: 2,
          filesTrashed:
              trashCalls > 0 && nextStatus == TrashOutcomeStatus.trashed ? 2 : 0,
          filesSkippedNoGain: 0,
          filesFailed: 0,
          totalOriginalBytes: 4000,
          totalCompressedBytes: 1000,
          totalBytesSaved: 3000,
          trashStatus: trashCalls > 0 && nextStatus == TrashOutcomeStatus.trashed
              ? SafetyNetTrashStatus.trashed
              : SafetyNetTrashStatus.pending,
        ),
      ];

  @override
  Future<List<SafetyNetItemMapping>> listSafetyNetMappings(String jobId) async => [
        SafetyNetItemMapping(
          mappingId: 'm',
          jobId: jobId,
          itemId: 'i',
          originalUri: 'content://orig',
          compressedUri: 'content://out',
          displayName: 'Trip.jpg',
          originalSizeBytes: 2000,
          compressedSizeBytes: 500,
          committedAtEpochMs: 1,
        ),
      ];

  @override
  Future<TrashOriginalsResult> requestTrashOriginals(String jobId) async {
    trashCalls += 1;
    return TrashOriginalsResult(
      jobId: jobId,
      status: nextStatus,
      requestedCount: 2,
      trashedCount: nextStatus == TrashOutcomeStatus.trashed ? 2 : 0,
      skippedNonGalleryCount: 0,
      bytesMarkedForTrash: 2000,
      trashExpiresAtEpochMs: 99,
    );
  }

  @override
  Future<BatchJobSnapshot?> getJobSnapshot(String jobId) async =>
      _job(nextStatus == TrashOutcomeStatus.trashed);

  @override
  Stream<BatchJobSnapshot> get jobSnapshotStream => const Stream.empty();
  @override
  Stream<BatchItemProgressEvent> get itemProgressStream => const Stream.empty();
  @override
  Stream<BedsideModeStatus> get bedsideModeStream => const Stream.empty();
  @override
  Stream<TrashConfirmationEvent> get trashConfirmationStream =>
      const Stream.empty();
  @override
  Future<BatchJobSnapshot> enqueueBatch(EnqueueBatchRequest request) =>
      throw UnimplementedError();
  @override
  Future<List<BatchItemSnapshot>> listJobItems(String jobId) async => const [];
  @override
  Future<void> pauseJob(String jobId) async {}
  @override
  Future<void> resumeJob(String jobId) async {}
  @override
  Future<void> cancelJob(String jobId) async {}
  @override
  Future<List<BatchJobSnapshot>> recoverAndResumeInterruptedJobs() async =>
      const [];
  @override
  Future<List<GalleryUriProbe>> probeGalleryUris(List<String> uris) async =>
      const [];
  @override
  Future<TrashOriginalsResult> requestTrashUris(
    String jobId,
    List<String> originalUris,
  ) =>
      requestTrashOriginals(jobId);
  @override
  Future<void> configureOvernightShrink(OvernightScheduleConfig config) async {}
  @override
  Future<OvernightScheduleConfig> getOvernightConfig() async =>
      OvernightScheduleConfig(enabled: false);
  @override
  Future<void> cancelOvernightShrink() async {}
  @override
  Future<BedsideModeStatus> startBedsideMode(String jobId) =>
      throw UnimplementedError();
  @override
  Future<BedsideModeStatus> stopBedsideMode(String reason) =>
      throw UnimplementedError();
  @override
  Future<BedsideModeStatus> getBedsideModeStatus() => throw UnimplementedError();
  @override
  void dispose() {}
}

BatchJobSnapshot _job(bool done) {
  return BatchJobSnapshot(
    jobId: 'job-1',
    trigger: BatchJobTrigger.manual,
    status: done ? BatchJobStatus.completed : BatchJobStatus.awaitingTrash,
    createdAtEpochMs: 1700000000000,
    updatedAtEpochMs: 1700000000100,
    totalCount: 2,
    queuedCount: 0,
    runningCount: 0,
    committedCount: 2,
    skippedNoGainCount: 0,
    failedCount: 0,
    cancelledCount: 0,
    totalOriginalBytes: 4000,
    totalCompressedBytes: 1000,
    totalBytesSaved: 3000,
    overallProgress: 1,
    currentThermalState: BatchThermalState.nominal,
    thermalCooldownSecondsRemaining: 0,
    pendingTrashCount: done ? 0 : 2,
    trashCompleted: done,
  );
}

class _ReclaimBatch implements BatchQueueGateway {
  List<String> trashedUris = const [];

  @override
  Future<List<SafetyNetRecord>> listSafetyNetHistory(int limit) async => [
        SafetyNetRecord(
          recordId: 'rec',
          jobId: 'job',
          trigger: BatchJobTrigger.manual,
          createdAtEpochMs: 5,
          trashExpiresAtEpochMs: 0,
          filesCommitted: 5,
          filesTrashed: 0,
          filesSkippedNoGain: 0,
          filesFailed: 0,
          totalOriginalBytes: 1,
          totalCompressedBytes: 1,
          totalBytesSaved: 1,
          trashStatus: SafetyNetTrashStatus.pending,
        ),
      ];

  @override
  Future<List<SafetyNetItemMapping>> listSafetyNetMappings(String jobId) async => [
        _map('a', 'content://orig/a', 'content://out/a', 'Keep A'),
        _map('b', 'content://orig/b', 'content://out/b', 'Keep B'),
        _map('c', 'content://orig/c', 'content://out/c', 'Keep C'),
        _map('missing', 'content://orig/missing', 'content://out/missing', 'orig-missing'),
        _map('copy', 'content://orig/copy', 'content://out/copy', 'copy-missing'),
      ];

  @override
  Future<List<GalleryUriProbe>> probeGalleryUris(List<String> uris) async {
    return uris.map((uri) {
      final missingOriginal = uri.contains('orig/missing');
      final missingCopy = uri.contains('out/copy');
      final exists = !missingOriginal && !missingCopy;
      return GalleryUriProbe(
        uri: uri,
        exists: exists,
        sizeBytes: exists ? 100 : 0,
      );
    }).toList();
  }

  @override
  Future<TrashOriginalsResult> requestTrashUris(
    String jobId,
    List<String> originalUris,
  ) async {
    trashedUris = List<String>.from(originalUris);
    return TrashOriginalsResult(
      jobId: jobId,
      status: TrashOutcomeStatus.trashed,
      requestedCount: originalUris.length,
      trashedCount: originalUris.length,
      skippedNonGalleryCount: 0,
      bytesMarkedForTrash: 200,
      trashExpiresAtEpochMs: 1,
    );
  }

  @override
  Future<List<BatchJobSnapshot>> listActiveAndRecentJobs(int limit) async => const [];
  @override
  Future<BatchJobSnapshot?> getJobSnapshot(String jobId) async => null;
  @override
  Future<List<BatchItemSnapshot>> listJobItems(String jobId) async => const [];
  @override
  Stream<BatchJobSnapshot> get jobSnapshotStream => const Stream.empty();
  @override
  Stream<BatchItemProgressEvent> get itemProgressStream => const Stream.empty();
  @override
  Stream<BedsideModeStatus> get bedsideModeStream => const Stream.empty();
  @override
  Stream<TrashConfirmationEvent> get trashConfirmationStream =>
      const Stream.empty();
  @override
  Future<BatchJobSnapshot> enqueueBatch(EnqueueBatchRequest request) =>
      throw UnimplementedError();
  @override
  Future<void> pauseJob(String jobId) async {}
  @override
  Future<void> resumeJob(String jobId) async {}
  @override
  Future<void> cancelJob(String jobId) async {}
  @override
  Future<List<BatchJobSnapshot>> recoverAndResumeInterruptedJobs() async =>
      const [];
  @override
  Future<TrashOriginalsResult> requestTrashOriginals(String jobId) =>
      throw UnimplementedError();
  @override
  Future<void> configureOvernightShrink(OvernightScheduleConfig config) async {}
  @override
  Future<OvernightScheduleConfig> getOvernightConfig() async =>
      OvernightScheduleConfig(enabled: false);
  @override
  Future<void> cancelOvernightShrink() async {}
  @override
  Future<BedsideModeStatus> startBedsideMode(String jobId) =>
      throw UnimplementedError();
  @override
  Future<BedsideModeStatus> stopBedsideMode(String reason) =>
      throw UnimplementedError();
  @override
  Future<BedsideModeStatus> getBedsideModeStatus() => throw UnimplementedError();
  @override
  void dispose() {}
}

SafetyNetItemMapping _map(
  String id,
  String original,
  String compressed,
  String name,
) {
  return SafetyNetItemMapping(
    mappingId: id,
    jobId: 'job',
    itemId: id,
    originalUri: original,
    compressedUri: compressed,
    displayName: name,
    originalSizeBytes: 1000,
    compressedSizeBytes: 400,
    committedAtEpochMs: 1,
  );
}
