import 'dart:async';

import 'package:aeroshrink/core/contracts/batch_queue_gateway.dart';
import 'package:aeroshrink/core/contracts/media_scanner_gateway.dart';
import 'package:aeroshrink/core/generated/batch_queue_api.g.dart';
import 'package:aeroshrink/core/generated/media_scanner_api.g.dart';
import 'package:aeroshrink/features/batch_queue/batch_queue_repository.dart';
import 'package:aeroshrink/features/bloat_radar/bloat_radar_controller.dart';
import 'package:aeroshrink/features/bloat_radar/bloat_radar_home_page.dart';
import 'package:aeroshrink/features/bloat_radar/bloat_score.dart';
import 'package:aeroshrink/features/bloat_radar/bloat_sort.dart';
import 'package:aeroshrink/features/bloat_radar/radar_view_store.dart';
import 'package:aeroshrink/l10n/aeroshrink_locales.dart';
import 'package:aeroshrink/l10n/aeroshrink_strings.dart';
import 'package:aeroshrink/theme/aeroshrink_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fake_billing_gateway.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('live item progress moves the batch fraction before the job snapshot',
      () async {
    final scanner = _Scanner(
      headers: [_header(id: 'p', name: 'anh.jpg', kind: ScanMediaKind.image)],
    );
    final batch = _Batch();
    final controller =
        BloatRadarController(scanner: scanner, batchQueue: batch);
    await controller.initialize();
    controller.toggleSelection('p');
    batch.gate = Completer<void>();

    final pending = controller.shrinkSelected();
    expect(controller.phase, BloatRadarPhase.shrinking);
    expect(controller.batchFraction, 0);
    expect(controller.batchCursor, 1);
    expect(controller.batchTotal, 1);
    expect(controller.batchCurrentName, 'anh.jpg');

    final item = batch.lastEnqueue!.items.single;
    batch.emitProgress(
      jobId: batch.lastEnqueue!.jobId,
      itemId: item.itemId,
      progress: 0.42,
    );
    await Future<void>.delayed(Duration.zero);
    expect(controller.batchFraction, closeTo(0.42, 0.001));
    expect((controller.batchFraction * 100).round(), 42);

    batch.gate!.complete();
    await pending;
    expect(controller.batchFraction, closeTo(0.42, 0.001));

    controller.dispose();
    scanner.dispose();
    await batch.close();
  });

  testWidgets('shrink shows a progress bar immediately and follows onProgress',
      (
    tester,
  ) async {
    final harness = await _pumpReady(
      tester,
      headers: [
        _header(
            id: 'img',
            name: 'anh.jpg',
            kind: ScanMediaKind.image,
            sizeBytes: 180000),
      ],
    );
    harness.batch.gate = Completer<void>();

    await tester.tap(find.text('anh.jpg'));
    await tester.pump();
    await tester.tap(find.textContaining('Tiếp: Preset'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Nén ngay'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byKey(const Key('batch-progress-page')), findsOneWidget);
    expect(find.byKey(const Key('batch-progress-bar')), findsOneWidget);
    expect(find.text('0%'), findsOneWidget);
    expect(find.byKey(const Key('batch-progress-pause')), findsOneWidget);
    expect(find.byKey(const Key('batch-progress-cancel')), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const Key('batch-progress-file'))).data,
      'anh.jpg',
    );
    expect(
      tester.widget<Text>(find.byKey(const Key('batch-progress-count'))).data,
      '1 / 1',
    );

    final request = harness.batch.lastEnqueue!;
    harness.batch.emitProgress(
      jobId: request.jobId,
      itemId: request.items.single.itemId,
      progress: 0.42,
    );
    await tester.pump();
    expect(find.text('42%'), findsOneWidget);

    await harness.disposeAll();
  });

  testWidgets(
      'system back from completion returns home and buckets do not reopen it', (
    tester,
  ) async {
    final harness = await _openCompletion(tester);
    expect(find.byKey(const Key('completion-close')), findsOneWidget);
    expect(find.byKey(const Key('completion-page')), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('completion-page')), findsNothing);
    expect(find.text('đã giải phóng'), findsNothing);
    expect(find.byType(BloatRadarHomePage), findsOneWidget);

    await tester.tap(find.text('Video >100MB'));
    await tester.pump();
    await tester.tap(find.text('48MP / RAW'));
    await tester.pump();
    await tester.tap(find.text('Béo phì nhất'));
    await tester.pump();

    expect(find.byKey(const Key('completion-page')), findsNothing);
    expect(find.text('đã giải phóng'), findsNothing);
    expect(harness.controller.phase, isNot(BloatRadarPhase.completed));

    await harness.disposeAll();
  });

  testWidgets('trash success snacks and returns home; cancel and manual stay', (
    tester,
  ) async {
    final harness = await _openCompletion(tester);
    expect(harness.controller.selectedCount, 0);

    harness.batch.trashStatus = TrashOutcomeStatus.userCancelled;
    await tester.tap(find.byKey(const Key('completion-trash')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('completion-page')), findsOneWidget);
    expect(find.text('Đã chuyển vào thùng rác'), findsNothing);

    harness.batch.trashStatus = TrashOutcomeStatus.requiresManualConfirmation;
    await tester.tap(find.byKey(const Key('completion-trash')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('completion-page')), findsOneWidget);
    expect(find.text('Đã chuyển vào thùng rác'), findsNothing);
    expect(find.text('Cần dọn tay'), findsOneWidget);

    ScaffoldMessenger.of(
      tester.element(find.byKey(const Key('completion-page'))),
    ).clearSnackBars();
    await tester.pump();

    harness.batch.trashStatus = TrashOutcomeStatus.trashed;
    await tester.tap(find.byKey(const Key('completion-trash')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Đã chuyển vào thùng rác'), findsOneWidget);
    expect(find.byKey(const Key('completion-page')), findsNothing);
    expect(find.byType(BloatRadarHomePage), findsOneWidget);
    expect(harness.controller.selectedCount, 0);
    expect(harness.controller.phase, isNot(BloatRadarPhase.completed));

    await tester.tap(find.text('Video >100MB'));
    await tester.pump();
    await tester.tap(find.text('48MP / RAW'));
    await tester.pump();
    expect(find.byKey(const Key('completion-page')), findsNothing);

    await harness.disposeAll();
  });

  testWidgets(
      'close button leaves completion and later bucket changes stay home', (
    tester,
  ) async {
    final harness = await _openCompletion(tester);
    await tester.tap(find.byKey(const Key('completion-close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('completion-page')), findsNothing);

    await tester.tap(find.text('Video >100MB'));
    await tester.pump();
    await tester.tap(find.text('Béo phì nhất'));
    await tester.pump();
    expect(find.text('đã giải phóng'), findsNothing);

    await harness.disposeAll();
  });

  testWidgets('list and thumb keep selection, bucket, and sort at 1.3x Arabic',
      (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final store = MemoryRadarViewStore();
    final headers = [
      _header(
        id: 'a',
        name: 'عطلة_فيديو_طويل_جدا_للعائلة_نهاية_الصيف.mp4',
        sizeBytes: 220 * 1024 * 1024,
      ),
      _header(
        id: 'b',
        name: 'صورة_خام_عالية_الدقة_٤٨.jpg',
        kind: ScanMediaKind.image,
        sizeBytes: 48 * 1024 * 1024,
      ),
      _header(
        id: 'c',
        name: 'لقطة_شاشة_طويلة_الاسم.png',
        kind: ScanMediaKind.screenshot,
        sizeBytes: 9 * 1024 * 1024,
      ),
    ];
    final harness = await _pumpReady(
      tester,
      headers: headers,
      locale: const Locale('ar'),
      textScale: 1.3,
      viewStore: store,
    );
    harness.controller.toggleSelection('a');
    harness.controller.selectRange(const ['b', 'c'], selected: true);
    harness.controller.setSortMode(BloatSortMode.dateNewestFirst);
    harness.controller.selectBucket(BloatBucketId.mostBloated);
    await tester.pump();

    expect(find.byKey(const Key('radar-media-list')), findsOneWidget);
    expect(find.byIcon(Icons.grid_view_rounded), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const Key('radar-view-toggle')));
    await tester.pump();

    expect(harness.controller.viewMode, RadarViewMode.thumb);
    expect(harness.controller.selectedIds, {'a', 'b', 'c'});
    expect(harness.controller.activeBucket, BloatBucketId.mostBloated);
    expect(harness.controller.sortMode, BloatSortMode.dateNewestFirst);
    expect(store.mode, RadarViewMode.thumb);
    expect(find.byKey(const Key('radar-media-grid')), findsOneWidget);
    expect(find.byIcon(Icons.view_list_rounded), findsOneWidget);
    expect(
      Directionality.of(tester.element(find.byType(BloatRadarHomePage))),
      TextDirection.rtl,
    );

    final first =
        tester.getTopLeft(find.byKey(const ValueKey('radar-thumb-a')));
    final second =
        tester.getTopLeft(find.byKey(const ValueKey('radar-thumb-b')));
    final third =
        tester.getTopLeft(find.byKey(const ValueKey('radar-thumb-c')));
    expect(first.dy, second.dy);
    expect(second.dy, third.dy);
    expect(first.dx, isNot(second.dx));
    expect(tester.takeException(), isNull);

    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('radar-thumb-a')),
        matching: find.byIcon(Icons.zoom_in),
      ),
    );
    await tester.pumpAndSettle();
    expect(
        find.text('عطلة_فيديو_طويل_جدا_للعائلة_نهاية_الصيف.mp4'), findsWidgets);

    await tester.tap(find.byTooltip('إغلاق'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('radar-view-toggle')));
    await tester.pump();
    expect(harness.controller.viewMode, RadarViewMode.list);
    expect(harness.controller.selectedIds, {'a', 'b', 'c'});
    expect(harness.controller.activeBucket, BloatBucketId.mostBloated);
    expect(store.mode, RadarViewMode.list);
    expect(find.byKey(const Key('radar-media-list')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await harness.disposeAll();
  });

  testWidgets(
      'recovered batch shows library progress and back keeps it running', (
    tester,
  ) async {
    final batch = _Batch()
      ..seededJob = _snapshot(
        jobId: 'job_live',
        status: BatchJobStatus.running,
        total: 1,
        progress: 0.1,
        updated: 4,
      )
      ..seededItems = <BatchItemSnapshot>[
        BatchItemSnapshot(
          itemId: 'it-live',
          jobId: 'job_live',
          sourceUri: 'content://media/img',
          displayName: 'anh.jpg',
          mediaType: BatchMediaType.image,
          status: BatchItemStatus.running,
          errorCode: BatchErrorCode.none,
          originalSizeBytes: 180000,
          compressedSizeBytes: 0,
          progress: 0.1,
        ),
      ];
    final harness = await _pumpReady(
      tester,
      headers: [
        _header(
          id: 'img',
          name: 'anh.jpg',
          kind: ScanMediaKind.image,
          sizeBytes: 180000,
        ),
      ],
      batch: batch,
    );

    expect(find.text('Tiến trình đang chạy...'), findsOneWidget);
    expect(find.byKey(const Key('library-progress')), findsOneWidget);
    final uses = tester.getTopLeft(find.textContaining('Thư viện dùng'));
    final bar = tester.getTopLeft(find.byKey(const Key('library-progress')));
    expect(bar.dy, greaterThan(uses.dy));

    batch.emitProgress(jobId: 'job_live', itemId: 'it-live', progress: 0.42);
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('42%'), findsWidgets);
    expect(find.text('(đang nén 42%)'), findsOneWidget);

    await tester.tap(find.byKey(const Key('library-progress')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const Key('batch-progress-page')), findsOneWidget);

    await tester.tap(find.byKey(const Key('batch-progress-back')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('batch-progress-page')), findsNothing);
    expect(find.byKey(const Key('library-progress')), findsOneWidget);
    expect(harness.controller.phase, BloatRadarPhase.shrinking);
    expect(batch.cancelIds, isEmpty);

    await harness.disposeAll();
  });

  testWidgets('compressing label tracks list, thumb, and Arabic 1.3x', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final batch = _Batch()
      ..seededJob = _snapshot(
        jobId: 'job_live',
        status: BatchJobStatus.running,
        total: 1,
        progress: 0.42,
        updated: 4,
      )
      ..seededItems = <BatchItemSnapshot>[
        BatchItemSnapshot(
          itemId: 'it-live',
          jobId: 'job_live',
          sourceUri: 'content://media/img',
          displayName: 'anh.jpg',
          mediaType: BatchMediaType.image,
          status: BatchItemStatus.running,
          errorCode: BatchErrorCode.none,
          originalSizeBytes: 180000,
          compressedSizeBytes: 0,
          progress: 0.42,
        ),
      ];
    final harness = await _pumpReady(
      tester,
      headers: [
        _header(
          id: 'img',
          name: 'anh.jpg',
          kind: ScanMediaKind.image,
          sizeBytes: 180000,
        ),
      ],
      batch: batch,
    );

    final label = find.text('(đang nén 42%)');
    final size = find.text('175.8 KB');
    expect(label, findsOneWidget);
    expect((tester.getTopLeft(label).dy - tester.getTopLeft(size).dy).abs(),
        lessThan(8));

    await tester.tap(find.byKey(const Key('radar-view-toggle')));
    await tester.pump();
    expect(find.byKey(const Key('radar-media-grid')), findsOneWidget);
    expect(
        tester.getTopLeft(label).dy, greaterThan(tester.getTopLeft(size).dy));
    expect(tester.takeException(), isNull);

    batch.emitProgress(jobId: 'job_live', itemId: 'it-live', progress: 0.85);
    await tester.pump();
    expect(find.text('(đang nén 85%)'), findsOneWidget);
    expect(find.text('(đang nén 42%)'), findsNothing);

    final arabic = _Batch()
      ..seededJob = batch.seededJob
      ..seededItems = batch.seededItems;
    final rtl = await _pumpReady(
      tester,
      headers: [
        _header(
          id: 'img',
          name: 'صورة.jpg',
          kind: ScanMediaKind.image,
          sizeBytes: 180000,
        ),
      ],
      locale: const Locale('ar'),
      textScale: 1.3,
      batch: arabic,
    );
    expect(find.text('(يتم الضغط 42%)'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(
      Directionality.of(tester.element(find.byType(BloatRadarHomePage))),
      TextDirection.rtl,
    );
    await rtl.disposeAll();
    await harness.disposeAll();
  });
}

Future<_Harness> _openCompletion(WidgetTester tester) async {
  final harness = await _pumpReady(
    tester,
    headers: [
      _header(
          id: 'img',
          name: 'anh.jpg',
          kind: ScanMediaKind.image,
          sizeBytes: 180000),
    ],
  );
  await tester.tap(find.text('anh.jpg'));
  await tester.pump();
  await tester.tap(find.textContaining('Tiếp: Preset'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Nén ngay'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  expect(find.byKey(const Key('batch-progress-page')), findsOneWidget);

  final request = harness.batch.lastEnqueue!;
  harness.batch.emitProgress(
    jobId: request.jobId,
    itemId: request.items.single.itemId,
    progress: 1,
  );
  harness.batch.jobs.add(
    _snapshot(
      jobId: request.jobId,
      status: BatchJobStatus.awaitingTrash,
      total: 1,
      progress: 1,
      updated: 5,
      committed: 1,
      saved: 90000,
    ),
  );
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  expect(find.byKey(const Key('completion-page')), findsOneWidget);
  expect(find.textContaining('Google Photos'), findsOneWidget);
  return harness;
}

Future<_Harness> _pumpReady(
  WidgetTester tester, {
  required List<ScannedMediaHeader> headers,
  Locale locale = const Locale('vi'),
  double textScale = 1,
  RadarViewStore? viewStore,
  _Batch? batch,
}) async {
  final scanner = _Scanner(headers: headers);
  batch ??= _Batch();
  final controller = BloatRadarController(scanner: scanner, batchQueue: batch);
  final repo = BatchQueueRepository(gateway: batch);
  final money = fakeMonetization();
  final nav = _NavLog();
  await tester.pumpWidget(
    MaterialApp(
      navigatorObservers: [nav],
      theme: AeroShrinkTheme.light(),
      darkTheme: AeroShrinkTheme.dark(),
      locale: locale,
      localizationsDelegates: aeroshrinkLocalizationDelegates,
      supportedLocales: AeroShrinkLocales.supported,
      builder: (context, child) {
        final media = MediaQuery.of(context);
        final rtl = locale.languageCode == 'ar';
        return MediaQuery(
          data: media.copyWith(textScaler: TextScaler.linear(textScale)),
          child: Directionality(
            textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
            child: child ?? const SizedBox.shrink(),
          ),
        );
      },
      home: BloatRadarHomePage(
        controller: controller,
        batchQueueRepository: repo,
        monetization: money,
        viewStore: viewStore ?? MemoryRadarViewStore(),
      ),
    ),
  );
  await controller.initialize();
  await tester.pumpAndSettle();
  return _Harness(scanner, batch, controller, repo, money, nav);
}

class _NavLog extends NavigatorObserver {
  final events = <String>[];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    events.add('push ${route.settings.name ?? route.runtimeType}');
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    events.add(
      'replace ${oldRoute?.runtimeType} -> ${newRoute?.runtimeType}',
    );
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    events.add('pop ${route.runtimeType}');
  }
}

class _Harness {
  _Harness(
    this.scanner,
    this.batch,
    this.controller,
    this.repo,
    this.money,
    this.nav,
  );

  final _Scanner scanner;
  final _Batch batch;
  final BloatRadarController controller;
  final BatchQueueRepository repo;
  final dynamic money;
  final _NavLog nav;

  Future<void> disposeAll() async {
    controller.dispose();
    scanner.dispose();
    repo.dispose();
    money.dispose();
    await batch.close();
  }
}

ScannedMediaHeader _header({
  required String id,
  required String name,
  int sizeBytes = 80 * 1024 * 1024,
  ScanMediaKind kind = ScanMediaKind.video,
}) {
  return ScannedMediaHeader(
    assetId: id,
    sourceUri: 'content://media/$id',
    displayName: name,
    kind: kind,
    sizeBytes: sizeBytes,
    width: kind == ScanMediaKind.video ? 3840 : 4000,
    height: kind == ScanMediaKind.video ? 2160 : 3000,
    durationMs: kind == ScanMediaKind.video ? 20000 : 0,
    createdAtEpochMs: 1700000000000,
    isFavorite: false,
    isCloudOnly: false,
    sizeResolved: true,
    albumName: 'Camera',
    mimeType: kind == ScanMediaKind.video ? 'video/mp4' : 'image/jpeg',
  );
}

class _Scanner implements MediaScannerGateway {
  _Scanner({required this.headers});

  final List<ScannedMediaHeader> headers;
  final _access = StreamController<LibraryAccessLevel>.broadcast();
  bool _closed = false;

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
      totalBytes: headers.fold<int>(0, (sum, item) => sum + item.sizeBytes),
      scanDurationMs: 4,
      scannedAtEpochMs: 1,
      accessLevel: LibraryAccessLevel.authorized,
    );
  }

  @override
  Future<List<ScannedMediaHeader>> fetchHeaderChunk(
      int offset, int limit) async {
    if (offset >= headers.length) return const [];
    return headers.skip(offset).take(limit).toList(growable: false);
  }

  @override
  Future<List<ScannedMediaHeader>> enrichHeaderSizes(
          List<String> assetIds) async =>
      const [];

  @override
  Future<List<ThumbnailResult>> loadThumbnails(
      List<ThumbnailRequest> requests) async {
    return requests
        .map(
          (request) => ThumbnailResult(
            assetId: request.assetId,
            jpegBytes: null,
            width: 0,
            height: 0,
          ),
        )
        .toList(growable: false);
  }

  @override
  Future<PreviewResult> prepareBeforeAfterPreview(
      PreviewRequest request) async {
    return PreviewResult(
      assetId: request.assetId,
      status: ScanPreviewStatus.failed,
      originalSizeBytes: 0,
      compressedSizeBytes: 0,
      savedRatio: 0,
    );
  }

  @override
  Future<void> cancelPreview(String assetId) async {}

  @override
  Future<int> cleanupPreviewTemps() async => 0;

  @override
  Future<PreviewTextureHandle> createPreviewTexture() async =>
      PreviewTextureHandle(textureId: 1);

  @override
  Future<void> setPreviewTextureSource(
      int textureId, String absolutePath) async {}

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
    if (_closed) return;
    _closed = true;
    _access.close();
  }
}

class _Batch implements BatchQueueGateway {
  final jobs = StreamController<BatchJobSnapshot>.broadcast();
  final progress = StreamController<BatchItemProgressEvent>.broadcast();
  Completer<void>? gate;
  EnqueueBatchRequest? lastEnqueue;
  TrashOutcomeStatus trashStatus = TrashOutcomeStatus.trashed;
  final pauseIds = <String>[];
  final cancelIds = <String>[];

  void emitProgress({
    required String jobId,
    required String itemId,
    required double progress,
  }) {
    this.progress.add((
      jobId: jobId,
      itemId: itemId,
      progress: progress,
      status: BatchItemStatus.running,
    ));
  }

  Future<void> close() async {
    await jobs.close();
    await progress.close();
  }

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
    final hold = gate;
    if (hold != null) await hold.future;
    return _snapshot(
      jobId: request.jobId,
      status: BatchJobStatus.queued,
      total: request.items.length,
      progress: 0,
      updated: 1,
    );
  }

  @override
  Future<void> pauseJob(String jobId) async {
    pauseIds.add(jobId);
  }

  @override
  Future<void> resumeJob(String jobId) async {}

  @override
  Future<void> cancelJob(String jobId) async {
    cancelIds.add(jobId);
  }

  @override
  Future<TrashOriginalsResult> requestTrashOriginals(String jobId) async {
    return TrashOriginalsResult(
      jobId: jobId,
      status: trashStatus,
      requestedCount: 1,
      trashedCount: trashStatus == TrashOutcomeStatus.trashed ? 1 : 0,
      skippedNonGalleryCount: 0,
      bytesMarkedForTrash: 90000,
      trashExpiresAtEpochMs: 0,
    );
  }

  @override
  Future<List<GalleryUriProbe>> probeGalleryUris(List<String> uris) async =>
      const [];

  @override
  Future<TrashOriginalsResult> requestTrashUris(
    String jobId,
    List<String> originalUris,
  ) {
    return requestTrashOriginals(jobId);
  }

  @override
  Future<BatchJobSnapshot?> getJobSnapshot(String jobId) async => null;

  BatchJobSnapshot? seededJob;
  List<BatchItemSnapshot> seededItems = const <BatchItemSnapshot>[];

  @override
  Future<List<BatchJobSnapshot>> listActiveAndRecentJobs(int limit) async {
    final job = seededJob;
    if (job == null) return const [];
    return <BatchJobSnapshot>[job];
  }

  @override
  Future<List<BatchItemSnapshot>> listJobItems(String jobId) async =>
      seededItems;

  @override
  Future<List<BatchJobSnapshot>> recoverAndResumeInterruptedJobs() async =>
      const [];

  @override
  Future<List<SafetyNetRecord>> listSafetyNetHistory(int limit) async =>
      const [];

  @override
  Future<List<SafetyNetItemMapping>> listSafetyNetMappings(
          String jobId) async =>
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
  void dispose() {}
}

BatchJobSnapshot _snapshot({
  required String jobId,
  required BatchJobStatus status,
  required int total,
  required double progress,
  required int updated,
  int committed = 0,
  int saved = 0,
}) {
  return BatchJobSnapshot(
    jobId: jobId,
    trigger: BatchJobTrigger.manual,
    status: status,
    createdAtEpochMs: 1,
    updatedAtEpochMs: updated,
    totalCount: total,
    queuedCount: 0,
    runningCount: status == BatchJobStatus.running ? 1 : 0,
    committedCount: committed,
    skippedNoGainCount: 0,
    failedCount: 0,
    cancelledCount: 0,
    totalOriginalBytes: 180000,
    totalCompressedBytes: committed > 0 ? 90000 : 0,
    totalBytesSaved: saved,
    overallProgress: progress,
    currentThermalState: BatchThermalState.nominal,
    thermalCooldownSecondsRemaining: 0,
    pendingTrashCount: status == BatchJobStatus.awaitingTrash ? 1 : 0,
    trashCompleted: false,
  );
}
