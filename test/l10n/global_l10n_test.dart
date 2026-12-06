import 'package:aeroshrink/core/generated/batch_queue_api.g.dart';
import 'package:aeroshrink/core/generated/billing_api.g.dart';
import 'package:aeroshrink/core/generated/media_engine_api.g.dart';
import 'package:aeroshrink/core/generated/media_scanner_api.g.dart';
import 'package:aeroshrink/app/aeroshrink_app.dart';
import 'package:aeroshrink/core/contracts/batch_queue_gateway.dart';
import 'package:aeroshrink/core/contracts/media_scanner_gateway.dart';
import 'package:aeroshrink/features/bloat_radar/bloat_radar_controller.dart';
import 'package:aeroshrink/features/bloat_radar/bloat_radar_home_page.dart';
import 'package:aeroshrink/features/batch_queue/batch_queue_repository.dart';
import 'package:aeroshrink/l10n/aeroshrink_error_mapper.dart';
import 'package:aeroshrink/l10n/aeroshrink_locales.dart';
import 'package:aeroshrink/l10n/aeroshrink_strings.dart';
import 'package:aeroshrink/l10n/locale_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_billing_gateway.dart';

void main() {
  test('18 locales ship 215 non-empty keys with matching placeholders', () {
    expect(AeroShrinkL10nData.orderedTags, hasLength(18));
    expect(AeroShrinkL10nData.keys, hasLength(215));
    final english = AeroShrinkL10nData.table('en');
    final placeholder = RegExp(r'\{([A-Za-z][A-Za-z0-9]*)\}');
    for (final tag in AeroShrinkL10nData.orderedTags) {
      final table = AeroShrinkL10nData.table(tag);
      expect(table.length, 215, reason: tag);
      for (final key in AeroShrinkL10nData.keys) {
        final value = table[key];
        expect(value, isNotNull, reason: '$tag.$key');
        expect(value!.trim(), isNotEmpty, reason: '$tag.$key');
        final expected = placeholder
            .allMatches(english[key]!)
            .map((match) => match.group(1))
            .toSet();
        final actual = placeholder
            .allMatches(value)
            .map((match) => match.group(1))
            .toSet();
        expect(actual, expected, reason: '$tag.$key');
      }
    }
    expect(AeroShrinkL10nData.autonyms['vi'], 'Tiếng Việt');
    expect(AeroShrinkL10nData.autonyms['ar'], 'العربية');
    expect(AeroShrinkL10nData.rtlTags, {'ar'});
  });

  test('device locale fallback matches Chinese script, Portuguese, and English', () {
    expect(
      AeroShrinkLocales.resolve(const Locale('zh', 'TW')),
      'zh-Hant',
    );
    expect(
      AeroShrinkLocales.resolve(
        const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
      ),
      'zh-Hant',
    );
    expect(
      AeroShrinkLocales.resolve(const Locale('zh', 'HK')),
      'zh-Hant',
    );
    expect(
      AeroShrinkLocales.resolve(const Locale('zh', 'CN')),
      'zh-Hans',
    );
    expect(
      AeroShrinkLocales.resolve(
        const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
      ),
      'zh-Hans',
    );
    expect(AeroShrinkLocales.resolve(const Locale('pt', 'BR')), 'pt');
    expect(AeroShrinkLocales.resolve(const Locale('pt', 'PT')), 'pt');
    expect(AeroShrinkLocales.resolve(const Locale('xx')), 'en');
    expect(AeroShrinkLocales.resolve(const Locale('ja')), 'ja');
  });

  test('LocaleController persists an override and ignores unknown tags', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final store = MemoryLocaleStore();
    final controller = LocaleController(store: store);
    expect(controller.savedOverride, kAppLocaleSystem);
    await controller.setOverride('ja');
    expect(controller.savedOverride, 'ja');
    expect(controller.effectiveTag, 'ja');
    expect(store.value, 'ja');
    await controller.setOverride('xx');
    expect(controller.savedOverride, kAppLocaleSystem);
    await controller.setOverride(kAppLocaleSystem);
    expect(controller.effectiveTag, 'en');
    controller.dispose();
  });

  test('cloud amount hides VND outside Vietnamese', () {
    const vi = AeroShrinkStrings('vi');
    const ja = AeroShrinkStrings('ja');
    expect(
      vi.cloudMoneyClause(vnd: '10K–20K VND', usd: r'$1–$2'),
      contains('VND'),
    );
    expect(
      ja.cloudMoneyClause(vnd: '10K–20K VND', usd: r'$1–$2'),
      isNot(contains('VND')),
    );
    const en = AeroShrinkStrings('en');
    final enClause = en.cloudMoneyClause(vnd: '10K–20K VND', usd: r'$1–$2');
    expect(enClause, isNot(contains('VND')));
    expect(enClause, r'~$1–$2');
    final viLine = vi.applyAmountTemplate('cloudMaterial', vi.cloudMoneyClause(
      vnd: '10K–20K VND',
      usd: r'$1–$2',
    ));
    expect(viLine, 'Tiết kiệm ~10K–20K VND / ~\$1–\$2/năm trên iCloud / Google One');
    expect(viLine.contains('~~'), isFalse);
  });

  test('error mapper hides raw English store and engine text', () {
    const leaks = <String>[
      'Lifetime product is not available from the store.',
      'hardwareEncoderBusy',
      'Store is unreachable. Lifetime status was not changed.',
      'Asset not in index.',
      'Preview failed',
      'Exception: hardwareEncoderBusy',
    ];
    for (final tag in const ['vi', 'ja', 'ar']) {
      final strings = AeroShrinkStrings(tag);
      for (final leak in leaks) {
        final mapped = AeroShrinkErrorMapper.sanitize(strings, leak);
        expect(mapped, isNot(leak), reason: '$tag <- $leak');
        expect(mapped.contains('Lifetime product is not available'), isFalse);
        expect(mapped.contains('hardwareEncoderBusy'), isFalse);
        expect(mapped.contains('Asset not in index'), isFalse);
        expect(mapped.contains('Exception:'), isFalse);
      }
      expect(
        AeroShrinkErrorMapper.billing(
          strings: strings,
          code: BillingErrorCode.productNotFound,
          state: BillingPurchaseState.error,
          raw: 'Lifetime product is not available from the store.',
        ),
        strings.errBillingProductMissing,
      );
      expect(
        AeroShrinkErrorMapper.compression(
          strings: strings,
          code: CompressionErrorCode.hardwareEncoderBusy,
          raw: 'Hardware video encoder is currently busy with another task.',
        ),
        strings.errEncoderBusy,
      );
      expect(
        AeroShrinkErrorMapper.batch(
          strings: strings,
          code: BatchErrorCode.galleryCommitFailed,
          raw: 'Unable to save to the photo library.',
        ),
        strings.errGalleryCommitFailed,
      );
      expect(
        AeroShrinkErrorMapper.preview(
          strings: strings,
          status: ScanPreviewStatus.failed,
          raw: 'Preview failed',
        ),
        strings.previewFailed,
      );
      expect(strings.errGeneric.contains('Something went wrong'), isFalse);
    }
  });

  testWidgets('language picker switches copy and Arabic is RTL', (tester) async {
    final locale = LocaleController(store: MemoryLocaleStore());
    final batchGateway = _FakeBatchGateway();
    final repo = BatchQueueRepository(gateway: batchGateway);
    final scanner = _FakeScannerGateway();
    final money = fakeMonetization();
    final bloat = BloatRadarController(
      scanner: scanner,
      batchQueue: batchGateway,
    );

    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      AeroShrinkApp(
        localeController: locale,
        monetization: money,
        bloatRadarController: bloat,
        batchQueueRepository: repo,
      ),
    );
    await tester.pump();

    expect(Directionality.of(tester.element(find.byType(BloatRadarHomePage))), TextDirection.ltr);
    await tester.tap(find.byTooltip('Language'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('App Language'), findsOneWidget);
    expect(find.text('System default'), findsOneWidget);
    expect(find.text('Tiếng Việt'), findsOneWidget);
    expect(find.text('العربية'), findsOneWidget);

    await tester.tap(find.text('العربية'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('تم تحديث اللغة'), findsOneWidget);
    expect(
      Directionality.of(tester.element(find.byType(BloatRadarHomePage))),
      TextDirection.rtl,
    );

    locale.dispose();
    money.dispose();
    bloat.dispose();
    repo.dispose();
  });
}

class _FakeScannerGateway implements MediaScannerGateway {
  @override
  Future<LibraryAccessLevel> requestLibraryAccess() async =>
      LibraryAccessLevel.authorized;

  @override
  Future<LibraryAccessLevel> getLibraryAccessLevel() async =>
      LibraryAccessLevel.authorized;

  @override
  Future<LibraryAccessLevel> openLimitedLibraryPicker() async =>
      LibraryAccessLevel.authorized;

  @override
  Future<LibraryScanSummary> scanLibraryHeaders() async => LibraryScanSummary(
        totalItems: 0,
        totalBytes: 0,
        scanDurationMs: 1,
        scannedAtEpochMs: 0,
        accessLevel: LibraryAccessLevel.authorized,
      );

  @override
  Future<List<ScannedMediaHeader>> fetchHeaderChunk(int offset, int limit) async =>
      const [];

  @override
  Future<List<ScannedMediaHeader>> enrichHeaderSizes(List<String> assetIds) async =>
      const [];

  @override
  Future<List<ThumbnailResult>> loadThumbnails(
    List<ThumbnailRequest> requests,
  ) async =>
      const [];

  @override
  Future<PreviewResult> prepareBeforeAfterPreview(PreviewRequest request) async =>
      PreviewResult(
        assetId: request.assetId,
        status: ScanPreviewStatus.failed,
        originalSizeBytes: 0,
        compressedSizeBytes: 0,
        savedRatio: 0,
      );

  @override
  Future<void> cancelPreview(String assetId) async {}

  @override
  Future<int> cleanupPreviewTemps() async => 0;

  @override
  Future<PreviewTextureHandle> createPreviewTexture() async =>
      PreviewTextureHandle(textureId: 1);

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

class _FakeBatchGateway implements BatchQueueGateway {
  @override
  Future<BatchJobSnapshot> enqueueBatch(EnqueueBatchRequest request) async {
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
  Future<TrashOriginalsResult> requestTrashOriginals(String jobId) async {
    throw UnimplementedError();
  }

  @override
  Future<List<GalleryUriProbe>> probeGalleryUris(List<String> uris) async =>
      const [];

  @override
  Future<TrashOriginalsResult> requestTrashUris(
    String jobId,
    List<String> originalUris,
  ) async {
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
