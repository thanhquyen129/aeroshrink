import 'dart:async';

import 'package:aeroshrink/core/contracts/batch_queue_gateway.dart';
import 'package:aeroshrink/core/contracts/media_scanner_gateway.dart';
import 'package:aeroshrink/core/generated/batch_queue_api.g.dart';
import 'package:aeroshrink/core/generated/media_scanner_api.g.dart';
import 'package:aeroshrink/features/batch_queue/batch_queue_repository.dart';
import 'package:aeroshrink/features/bloat_radar/bloat_radar_controller.dart';
import 'package:aeroshrink/features/bloat_radar/bloat_radar_home_page.dart';
import 'package:aeroshrink/features/bloat_radar/radar_view_store.dart';
import 'package:aeroshrink/l10n/aeroshrink_locales.dart';
import 'package:aeroshrink/l10n/aeroshrink_strings.dart';
import 'package:aeroshrink/theme/aeroshrink_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fake_billing_gateway.dart';

void main() {
  testWidgets('running and queued files stay out of the selection', (tester) async {
    final scanner = _Scanner();
    final batch = _Batch();
    final controller = BloatRadarController(scanner: scanner, batchQueue: batch);
    final repo = BatchQueueRepository(gateway: batch);
    addTearDown(controller.dispose);
    addTearDown(repo.dispose);
    addTearDown(scanner.dispose);

    await _pump(tester, controller, repo, const Locale('en'));
    await controller.initialize();
    await tester.pumpAndSettle();

    controller.toggleSelection('busy');
    await controller.shrinkSelected();
    await tester.pump();

    expect(controller.selectedIds.contains('busy'), isFalse);
    expect(find.text('(waiting…)'), findsWidgets);

    final itemId = batch.lastEnqueue!.items
        .firstWhere((item) => item.sourceUri.endsWith('/busy'))
        .itemId;
    batch.progress.add((
      jobId: batch.lastEnqueue!.jobId,
      itemId: itemId,
      progress: 0.42,
      status: BatchItemStatus.running,
    ));
    await tester.pump();
    await tester.pump();

    expect(controller.compressingPercentFor('busy'), 42);
    expect(find.text('(compressing 42%)'), findsOneWidget);
    expect(controller.selectedIds.contains('busy'), isFalse);

    await tester.tap(find.byKey(const ValueKey<String>('item-compressing-busy')));
    await tester.pumpAndSettle();
    expect(controller.selectedIds.contains('busy'), isFalse);
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    if (navigator.canPop()) {
      navigator.pop();
      await tester.pumpAndSettle();
    }

    await tester.tap(find.text('Select all >50MB'));
    await tester.pump();
    expect(controller.selectedIds.contains('busy'), isFalse);
    expect(controller.selectedIds.contains('idle'), isTrue);

    controller.setViewMode(RadarViewMode.thumb);
    await tester.pumpAndSettle();
    final thumbLabel = find.byKey(const ValueKey<String>('item-compressing-busy'));
    await tester.ensureVisible(thumbLabel);
    await tester.pumpAndSettle();
    expect(thumbLabel, findsOneWidget);
    await tester.tap(thumbLabel);
    await tester.pumpAndSettle();
    expect(controller.selectedIds.contains('busy'), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('arabic 1.3 scale does not overflow a locked thumb', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final scanner = _Scanner();
    final batch = _Batch();
    final controller = BloatRadarController(scanner: scanner, batchQueue: batch);
    final repo = BatchQueueRepository(gateway: batch);
    addTearDown(controller.dispose);
    addTearDown(repo.dispose);
    addTearDown(scanner.dispose);

    await _pump(
      tester,
      controller,
      repo,
      const Locale('ar'),
      textScale: 1.3,
    );
    await controller.initialize();
    await tester.pumpAndSettle();
    controller.setViewMode(RadarViewMode.thumb);
    controller.toggleSelection('busy');
    await controller.shrinkSelected();
    await tester.pumpAndSettle();

    expect(find.text('(قيد الانتظار…)'), findsWidgets);
    expect(controller.selectedIds.contains('busy'), isFalse);
    expect(tester.takeException(), isNull);
  });
}

Future<void> _pump(
  WidgetTester tester,
  BloatRadarController controller,
  BatchQueueRepository repo,
  Locale locale, {
  double textScale = 1,
}) {
  return tester.pumpWidget(
    MaterialApp(
      theme: AeroShrinkTheme.light(),
      locale: locale,
      localizationsDelegates: aeroshrinkLocalizationDelegates,
      supportedLocales: AeroShrinkLocales.supported,
      builder: (context, child) {
        final rtl = locale.languageCode == 'ar';
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
          ),
          child: Directionality(
            textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
            child: child ?? const SizedBox.shrink(),
          ),
        );
      },
      home: BloatRadarHomePage(
        controller: controller,
        batchQueueRepository: repo,
        monetization: fakeMonetization(),
      ),
    ),
  );
}

ScannedMediaHeader _header(String id, int bytes) {
  return ScannedMediaHeader(
    assetId: id,
    sourceUri: 'content://media/$id',
    displayName: id,
    kind: ScanMediaKind.video,
    sizeBytes: bytes,
    width: 1920,
    height: 1080,
    durationMs: 8000,
    createdAtEpochMs: 1,
    isFavorite: false,
    isCloudOnly: false,
    sizeResolved: true,
  );
}

class _Scanner implements MediaScannerGateway {
  final _access = StreamController<LibraryAccessLevel>.broadcast();
  final headers = <ScannedMediaHeader>[
    _header('busy', 80 * 1024 * 1024),
    _header('idle', 80 * 1024 * 1024),
  ];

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
  Future<LibraryScanSummary> scanLibraryHeaders() async {
    return LibraryScanSummary(
      totalItems: headers.length,
      totalBytes: 1,
      scanDurationMs: 1,
      scannedAtEpochMs: 1,
      accessLevel: LibraryAccessLevel.authorized,
    );
  }

  @override
  Future<List<ScannedMediaHeader>> fetchHeaderChunk(int offset, int limit) async {
    if (offset >= headers.length) return const [];
    return headers.skip(offset).take(limit).toList();
  }

  @override
  Future<List<ScannedMediaHeader>> enrichHeaderSizes(List<String> assetIds) async =>
      const [];

  @override
  Future<List<ThumbnailResult>> loadThumbnails(List<ThumbnailRequest> requests) async =>
      const [];

  @override
  Future<PreviewResult> prepareBeforeAfterPreview(PreviewRequest request) {
    throw UnimplementedError();
  }

  @override
  Future<void> cancelPreview(String assetId) async {}

  @override
  Future<int> cleanupPreviewTemps() async => 0;

  @override
  Future<PreviewTextureHandle> createPreviewTexture() =>
      throw UnimplementedError();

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
  Stream<LibraryAccessLevel> get accessLevelStream => _access.stream;

  @override
  void dispose() {
    _access.close();
  }
}

class _Batch implements BatchQueueGateway {
  final jobs = StreamController<BatchJobSnapshot>.broadcast();
  final progress = StreamController<BatchItemProgressEvent>.broadcast();
  EnqueueBatchRequest? lastEnqueue;

  @override
  Stream<BatchJobSnapshot> get jobSnapshotStream => jobs.stream;

  @override
  Stream<BatchItemProgressEvent> get itemProgressStream => progress.stream;

  @override
  Stream<BedsideModeStatus> get bedsideModeStream => const Stream.empty();

  @override
  Stream<TrashConfirmationEvent> get trashConfirmationStream =>
      const Stream.empty();

  @override
  Future<BatchJobSnapshot> enqueueBatch(EnqueueBatchRequest request) async {
    lastEnqueue = request;
    return BatchJobSnapshot(
      jobId: request.jobId,
      trigger: request.trigger,
      status: BatchJobStatus.running,
      createdAtEpochMs: 1,
      updatedAtEpochMs: 2,
      totalCount: request.items.length,
      queuedCount: request.items.length,
      runningCount: 0,
      committedCount: 0,
      skippedNoGainCount: 0,
      failedCount: 0,
      cancelledCount: 0,
      totalOriginalBytes: 1,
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
  Future<TrashOriginalsResult> requestTrashOriginals(String jobId) {
    throw UnimplementedError();
  }

  @override
  Future<List<GalleryUriProbe>> probeGalleryUris(List<String> uris) async =>
      const [];

  @override
  Future<TrashOriginalsResult> requestTrashUris(
    String jobId,
    List<String> originalUris,
  ) {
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
  Future<BedsideModeStatus> startBedsideMode(String jobId) =>
      throw UnimplementedError();

  @override
  Future<BedsideModeStatus> stopBedsideMode(String reason) =>
      throw UnimplementedError();

  @override
  Future<BedsideModeStatus> getBedsideModeStatus() =>
      throw UnimplementedError();

  @override
  void dispose() {
    jobs.close();
    progress.close();
  }
}
