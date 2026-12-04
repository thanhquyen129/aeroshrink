import 'dart:async';

import 'package:aeroshrink/core/contracts/batch_queue_gateway.dart';
import 'package:aeroshrink/core/contracts/media_scanner_gateway.dart';
import 'package:aeroshrink/core/generated/batch_queue_api.g.dart';
import 'package:aeroshrink/core/generated/media_scanner_api.g.dart';
import 'package:aeroshrink/features/batch_queue/batch_queue_repository.dart';
import 'package:aeroshrink/features/bloat_radar/bloat_radar_controller.dart';
import 'package:aeroshrink/features/bloat_radar/bloat_radar_home_page.dart';
import 'package:aeroshrink/features/engine_debug/engine_debug_controller.dart';
import 'package:aeroshrink/features/preview/before_after_preview_page.dart';
import 'package:aeroshrink/features/shrink_flow/preset_page.dart';
import 'package:aeroshrink/l10n/aeroshrink_strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../engine_debug/engine_debug_controller_test.dart';

ScannedMediaHeader _header({
  required String id,
  int sizeBytes = 80 * 1024 * 1024,
  ScanMediaKind kind = ScanMediaKind.video,
}) {
  return ScannedMediaHeader(
    assetId: id,
    sourceUri: 'content://media/external/video/media/$id',
    displayName: '$id.mp4',
    kind: kind,
    sizeBytes: sizeBytes,
    width: 1920,
    height: 1080,
    durationMs: 20000,
    createdAtEpochMs: DateTime.now()
        .subtract(const Duration(days: 400))
        .millisecondsSinceEpoch,
    isFavorite: false,
    isCloudOnly: false,
    sizeResolved: true,
    albumName: 'Camera',
    mimeType: kind == ScanMediaKind.video ? 'video/mp4' : 'image/jpeg',
  );
}

class RecordingScanner implements MediaScannerGateway {
  LibraryAccessLevel accessLevel;
  final List<ScannedMediaHeader> headers;
  final List<String> cancelPreviewCalls = <String>[];
  int cleanupCalls = 0;
  ScanPreviewStatus previewStatus;
  final _accessController = StreamController<LibraryAccessLevel>.broadcast();

  RecordingScanner({
    required this.accessLevel,
    required this.headers,
    this.previewStatus = ScanPreviewStatus.skippedNoGain,
  });

  @override
  Future<LibraryAccessLevel> requestLibraryAccess() async {
    accessLevel = LibraryAccessLevel.authorized;
    _accessController.add(accessLevel);
    return accessLevel;
  }

  @override
  Future<LibraryAccessLevel> getLibraryAccessLevel() async => accessLevel;

  @override
  Future<LibraryAccessLevel> openLimitedLibraryPicker() async {
    accessLevel = LibraryAccessLevel.authorized;
    _accessController.add(accessLevel);
    return accessLevel;
  }

  @override
  Future<LibraryScanSummary> scanLibraryHeaders() async => LibraryScanSummary(
        totalItems: headers.length,
        totalBytes: headers.fold<int>(0, (sum, h) => sum + h.sizeBytes),
        scanDurationMs: 12,
        scannedAtEpochMs: DateTime.now().millisecondsSinceEpoch,
        accessLevel: accessLevel,
        limitedSelectionCount:
            accessLevel == LibraryAccessLevel.limited ? headers.length : null,
      );

  @override
  Future<List<ScannedMediaHeader>> fetchHeaderChunk(int offset, int limit) async {
    if (offset >= headers.length) return const [];
    return headers.skip(offset).take(limit).toList(growable: false);
  }

  @override
  Future<List<ScannedMediaHeader>> enrichHeaderSizes(List<String> assetIds) async {
    return headers.where((h) => assetIds.contains(h.assetId)).toList();
  }

  final List<int> lastThumbnailMaxEdges = <int>[];

  @override
  Future<List<ThumbnailResult>> loadThumbnails(
    List<ThumbnailRequest> requests,
  ) async {
    for (final request in requests) {
      lastThumbnailMaxEdges.add(request.maxEdgePx);
    }
    // Return null bytes for commercial flow (grid uses placeholder icon).
    return requests
        .map(
          (r) => ThumbnailResult(
            assetId: r.assetId,
            jpegBytes: null,
            width: 0,
            height: 0,
          ),
        )
        .toList();
  }

  @override
  Future<PreviewResult> prepareBeforeAfterPreview(PreviewRequest request) async {
    return PreviewResult(
      assetId: request.assetId,
      status: previewStatus,
      beforeDisplayPath: null,
      afterTempPath: null,
      originalSizeBytes: 10 * 1024 * 1024,
      compressedSizeBytes: 9500000,
      savedRatio: 0.05,
      errorMessage: previewStatus == ScanPreviewStatus.skippedNoGain
          ? null
          : null,
    );
  }

  @override
  Future<void> cancelPreview(String assetId) async {
    cancelPreviewCalls.add(assetId);
  }

  @override
  Future<int> cleanupPreviewTemps() async {
    cleanupCalls += 1;
    return 0;
  }

  @override
  Future<PreviewTextureHandle> createPreviewTexture() async =>
      PreviewTextureHandle(textureId: 7);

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
  Stream<LibraryAccessLevel> get accessLevelStream => _accessController.stream;

  @override
  void dispose() {
    _accessController.close();
  }
}

class RecordingBatchGateway implements BatchQueueGateway {
  EnqueueBatchRequest? lastEnqueue;

  @override
  Future<BatchJobSnapshot> enqueueBatch(EnqueueBatchRequest request) async {
    lastEnqueue = request;
    return BatchJobSnapshot(
      jobId: request.jobId,
      trigger: request.trigger,
      status: BatchJobStatus.running,
      createdAtEpochMs: 1,
      updatedAtEpochMs: 1,
      totalCount: request.items.length,
      queuedCount: request.items.length,
      runningCount: 0,
      committedCount: 0,
      skippedNoGainCount: 0,
      failedCount: 0,
      cancelledCount: 0,
      totalOriginalBytes: request.items.fold<int>(
        0,
        (sum, i) => sum + i.originalSizeBytes,
      ),
      totalCompressedBytes: 0,
      totalBytesSaved: 0,
      overallProgress: 0,
      currentThermalState: BatchThermalState.nominal,
      thermalCooldownSecondsRemaining: 0,
      pendingTrashCount: 0,
      trashCompleted: false,
    );
  }

  @override
  Future<BatchJobSnapshot?> getJobSnapshot(String jobId) async => null;

  @override
  Future<List<BatchJobSnapshot>> listActiveAndRecentJobs(int limit) async =>
      const [];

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
  Future<TrashOriginalsResult> requestTrashOriginals(String jobId) async {
    throw UnimplementedError();
  }

  @override
  Future<List<SafetyNetRecord>> listSafetyNetHistory(int limit) async =>
      const [];

  @override
  Future<List<SafetyNetItemMapping>> listSafetyNetMappings(String jobId) async =>
      const [];

  @override
  Future<void> configureOvernightShrink(OvernightScheduleConfig config) async {}

  @override
  Future<OvernightScheduleConfig> getOvernightConfig() async =>
      OvernightScheduleConfig(enabled: false);

  @override
  Future<void> cancelOvernightShrink() async {}

  @override
  Future<BedsideModeStatus> startBedsideMode(String jobId) async {
    throw UnimplementedError();
  }

  @override
  Future<BedsideModeStatus> stopBedsideMode(String reason) async {
    throw UnimplementedError();
  }

  @override
  Future<BedsideModeStatus> getBedsideModeStatus() async {
    throw UnimplementedError();
  }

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
  void dispose() {}
}

Widget _wrap({
  required BloatRadarController controller,
  required EngineDebugController debugController,
  required BatchQueueRepository repo,
  Locale locale = const Locale('en'),
}) {
  return MaterialApp(
    locale: locale,
    localizationsDelegates: aeroshrinkLocalizationDelegates,
    supportedLocales: const [Locale('en'), Locale('vi')],
    home: BloatRadarHomePage(
      controller: controller,
      debugController: debugController,
      batchQueueRepository: repo,
    ),
  );
}

void main() {
  testWidgets('shows denied permission CTA and grants access', (tester) async {
    final scanner = RecordingScanner(
      accessLevel: LibraryAccessLevel.denied,
      headers: const [],
    );
    final batch = RecordingBatchGateway();
    final controller = BloatRadarController(scanner: scanner, batchQueue: batch);
    final debug = EngineDebugController(
      gateway: FakeMediaEngineGateway(),
      filePicker: FakeDebugFilePicker(),
    );
    final repo = BatchQueueRepository(gateway: batch);

    await tester.pumpWidget(
      _wrap(controller: controller, debugController: debug, repo: repo),
    );
    await controller.initialize();
    await tester.pumpAndSettle();

    expect(find.text('Grant access'), findsOneWidget);
    await tester.tap(find.text('Grant access'));
    await tester.pumpAndSettle();

    controller.dispose();
    scanner.dispose();
    debug.dispose();
    repo.dispose();
  });

  testWidgets('limited access shows Select more CTA', (tester) async {
    final scanner = RecordingScanner(
      accessLevel: LibraryAccessLevel.limited,
      headers: [_header(id: '1')],
    );
    final batch = RecordingBatchGateway();
    final controller = BloatRadarController(scanner: scanner, batchQueue: batch);
    final debug = EngineDebugController(
      gateway: FakeMediaEngineGateway(),
      filePicker: FakeDebugFilePicker(),
    );
    final repo = BatchQueueRepository(gateway: batch);

    await tester.pumpWidget(
      _wrap(controller: controller, debugController: debug, repo: repo),
    );
    await controller.initialize();
    await tester.pumpAndSettle();

    expect(find.text('Select more photos'), findsOneWidget);

    controller.dispose();
    scanner.dispose();
    debug.dispose();
    repo.dispose();
  });

  testWidgets('3-Tap flow Bucket -> Preset -> Shrink Now enqueues batch', (
    tester,
  ) async {
    final scanner = RecordingScanner(
      accessLevel: LibraryAccessLevel.authorized,
      headers: [
        _header(id: '11', sizeBytes: 120 * 1024 * 1024),
        _header(id: '12', sizeBytes: 90 * 1024 * 1024),
      ],
    );
    final batch = RecordingBatchGateway();
    final controller = BloatRadarController(scanner: scanner, batchQueue: batch);
    final debug = EngineDebugController(
      gateway: FakeMediaEngineGateway(),
      filePicker: FakeDebugFilePicker(),
    );
    final repo = BatchQueueRepository(gateway: batch);

    await tester.pumpWidget(
      _wrap(controller: controller, debugController: debug, repo: repo),
    );
    await controller.initialize();
    await tester.pumpAndSettle();

    await tester.tap(find.text('Select all >50 MB'));
    await tester.pumpAndSettle();
    expect(controller.selectedCount, greaterThan(0));

    await tester.tap(find.textContaining('Next: Preset'));
    await tester.pumpAndSettle();
    expect(find.byType(PresetPage), findsOneWidget);

    await tester.tap(find.text('Shrink Now'));
    await tester.pumpAndSettle();

    expect(batch.lastEnqueue, isNotNull);
    expect(batch.lastEnqueue!.items, isNotEmpty);
    expect(batch.lastEnqueue!.preset, BatchPreset.smartBalance);

    controller.dispose();
    scanner.dispose();
    debug.dispose();
    repo.dispose();
  });

  testWidgets('Before/After skippedNoGain cleans up on pop', (tester) async {
    final scanner = RecordingScanner(
      accessLevel: LibraryAccessLevel.authorized,
      headers: [_header(id: '99', kind: ScanMediaKind.image)],
      previewStatus: ScanPreviewStatus.skippedNoGain,
    );

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: aeroshrinkLocalizationDelegates,
        home: BeforeAfterPreviewPage(
          scanner: scanner,
          assetId: '99',
          kind: ScanMediaKind.image,
          preset: ScanPreviewPreset.smartBalance,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('skippedNoGain'), findsOneWidget);

    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    expect(scanner.cancelPreviewCalls, contains('99'));
    expect(scanner.cleanupCalls, greaterThan(0));

    scanner.dispose();
  });

  testWidgets('VI locale loads commercial strings', (tester) async {
    final scanner = RecordingScanner(
      accessLevel: LibraryAccessLevel.denied,
      headers: const [],
    );
    final batch = RecordingBatchGateway();
    final controller = BloatRadarController(scanner: scanner, batchQueue: batch);
    final debug = EngineDebugController(
      gateway: FakeMediaEngineGateway(),
      filePicker: FakeDebugFilePicker(),
    );
    final repo = BatchQueueRepository(gateway: batch);

    await tester.pumpWidget(
      _wrap(
        controller: controller,
        debugController: debug,
        repo: repo,
        locale: const Locale('vi'),
      ),
    );
    await controller.initialize();
    await tester.pumpAndSettle();

    expect(find.text('Cấp quyền'), findsOneWidget);

    controller.dispose();
    scanner.dispose();
    debug.dispose();
    repo.dispose();
  });
}
