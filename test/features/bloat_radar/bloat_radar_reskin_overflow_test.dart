import 'dart:async';

import 'package:aeroshrink/core/contracts/batch_queue_gateway.dart';
import 'package:aeroshrink/core/contracts/media_scanner_gateway.dart';
import 'package:aeroshrink/core/generated/batch_queue_api.g.dart';
import 'package:aeroshrink/core/generated/media_scanner_api.g.dart';
import 'package:aeroshrink/features/batch_queue/batch_queue_repository.dart';
import 'package:aeroshrink/features/bloat_radar/bloat_radar_controller.dart';
import 'package:aeroshrink/features/bloat_radar/bloat_radar_home_page.dart';
import 'package:aeroshrink/features/bloat_radar/column_select_range.dart';
import 'package:aeroshrink/l10n/aeroshrink_locales.dart';
import 'package:aeroshrink/l10n/aeroshrink_strings.dart';
import 'package:aeroshrink/theme/aeroshrink_theme.dart';
import 'package:aeroshrink/theme/aeroshrink_theme_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fake_billing_gateway.dart';

void main() {
  test('one-column selectRange uses min/max indexes, not a 3-column stride', () {
    String idAt(int index) => 'a$index';

    expect(
      assetIdsInColumnRange(
        itemCount: 5,
        anchorIndex: 1,
        currentIndex: 3,
        idAt: idAt,
      ),
      <String>['a1', 'a2', 'a3'],
    );
    expect(
      assetIdsInColumnRange(
        itemCount: 5,
        anchorIndex: 4,
        currentIndex: 2,
        idAt: idAt,
      ),
      <String>['a2', 'a3', 'a4'],
    );
    expect(
      assetIdsInColumnRange(
        itemCount: 3,
        anchorIndex: -4,
        currentIndex: 99,
        idAt: idAt,
      ),
      <String>['a0', 'a1', 'a2'],
    );
    expect(
      assetIdsInColumnRange(
        itemCount: 0,
        anchorIndex: 0,
        currentIndex: 1,
        idAt: idAt,
      ),
      isEmpty,
    );
  });

  testWidgets(
    'home lays out with no overflow in light/dark, Arabic RTL, and German 1.3x',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const cases = <(ThemeMode, Locale)>[
        (ThemeMode.light, Locale('ar')),
        (ThemeMode.dark, Locale('ar')),
        (ThemeMode.light, Locale('de')),
        (ThemeMode.dark, Locale('de')),
      ];

      final theme = AeroShrinkThemeController(
        now: () => DateTime(2026, 12, 6, 21),
        store: MemoryThemePreferenceStore(),
        observeLifecycle: false,
      );
      addTearDown(theme.dispose);

      for (final item in cases) {
        final scanner = _Scanner();
        final batch = _Batch();
        final controller = BloatRadarController(
          scanner: scanner,
          batchQueue: batch,
        );
        final repo = BatchQueueRepository(gateway: batch);
        final money = fakeMonetization();
        await tester.pumpWidget(
          MaterialApp(
            theme: AeroShrinkTheme.light(),
            darkTheme: AeroShrinkTheme.dark(),
            themeMode: item.$1,
            locale: item.$2,
            localizationsDelegates: aeroshrinkLocalizationDelegates,
            supportedLocales: AeroShrinkLocales.supported,
            builder: (context, child) {
              final media = MediaQuery.of(context);
              final rtl = item.$2.languageCode == 'ar';
              return MediaQuery(
                data: media.copyWith(textScaler: const TextScaler.linear(1.3)),
                child: Directionality(
                  textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
                  child: child ?? const SizedBox.shrink(),
                ),
              );
            },
            home: AeroShrinkThemeScope(
              controller: theme,
              child: BloatRadarHomePage(
                controller: controller,
                batchQueueRepository: repo,
                monetization: money,
              ),
            ),
          ),
        );
        await controller.initialize();
        await tester.pumpAndSettle();
        controller.toggleSelection('long');
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byKey(const Key('theme-toggle')), findsOneWidget);
        expect(find.byType(BloatRadarHomePage), findsOneWidget);
        expect(
          Directionality.of(tester.element(find.byType(BloatRadarHomePage))),
          item.$2.languageCode == 'ar' ? TextDirection.rtl : TextDirection.ltr,
        );
        expect(find.byIcon(Icons.zoom_in), findsWidgets);
        expect(find.byIcon(Icons.local_fire_department_rounded), findsWidgets);

        controller.dispose();
        scanner.dispose();
        repo.dispose();
        money.dispose();
      }
    },
  );
}

ScannedMediaHeader _header({
  required String id,
  required String name,
  required int sizeBytes,
  ScanMediaKind kind = ScanMediaKind.video,
  bool cloud = false,
}) {
  return ScannedMediaHeader(
    assetId: id,
    sourceUri: 'content://media/$id',
    displayName: name,
    kind: kind,
    sizeBytes: sizeBytes,
    width: 3840,
    height: 2160,
    durationMs: kind == ScanMediaKind.image ? 0 : 74000,
    createdAtEpochMs: 1,
    isFavorite: false,
    isCloudOnly: cloud,
    sizeResolved: true,
    albumName: 'Camera',
    mimeType: 'video/mp4',
  );
}

class _Scanner implements MediaScannerGateway {
  final _access = StreamController<LibraryAccessLevel>.broadcast();
  final headers = <ScannedMediaHeader>[
    _header(
      id: 'long',
      name: 'Urlaubsvideo_Familienfeier_VierK_Sommerabend_Final.mp4',
      sizeBytes: 280 * 1024 * 1024,
    ),
    _header(
      id: 'still',
      name: 'Geburtstag_Motion_48MP.jpg',
      sizeBytes: 14 * 1024 * 1024,
      kind: ScanMediaKind.image,
    ),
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
      totalBytes: headers.fold<int>(0, (sum, item) => sum + item.sizeBytes),
      scanDurationMs: 4,
      scannedAtEpochMs: 1,
      accessLevel: LibraryAccessLevel.authorized,
    );
  }

  @override
  Future<List<ScannedMediaHeader>> fetchHeaderChunk(int offset, int limit) async {
    if (offset >= headers.length) return const [];
    return headers.skip(offset).take(limit).toList(growable: false);
  }

  @override
  Future<List<ScannedMediaHeader>> enrichHeaderSizes(List<String> assetIds) async =>
      const [];

  @override
  Future<List<ThumbnailResult>> loadThumbnails(
    List<ThumbnailRequest> requests,
  ) async {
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
  Future<PreviewResult> prepareBeforeAfterPreview(PreviewRequest request) {
    throw UnimplementedError();
  }

  @override
  Future<void> cancelPreview(String assetId) async {}

  @override
  Future<int> cleanupPreviewTemps() async => 0;

  @override
  Future<PreviewTextureHandle> createPreviewTexture() {
    throw UnimplementedError();
  }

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
  Future<BatchJobSnapshot> enqueueBatch(EnqueueBatchRequest request) {
    throw UnimplementedError();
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
  Future<OvernightScheduleConfig> getOvernightConfig() async {
    return OvernightScheduleConfig(enabled: false);
  }

  @override
  Future<void> cancelOvernightShrink() async {}

  @override
  Future<BedsideModeStatus> startBedsideMode(String jobId) {
    throw UnimplementedError();
  }

  @override
  Future<BedsideModeStatus> stopBedsideMode(String reason) {
    throw UnimplementedError();
  }

  @override
  Future<BedsideModeStatus> getBedsideModeStatus() {
    throw UnimplementedError();
  }

  @override
  void dispose() {}
}
