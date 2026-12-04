import 'dart:async';
import 'dart:typed_data';

import 'package:aeroshrink/core/contracts/media_scanner_gateway.dart';
import 'package:aeroshrink/core/generated/media_scanner_api.g.dart';
import 'package:aeroshrink/features/batch_queue/batch_queue_repository.dart';
import 'package:aeroshrink/features/bloat_radar/bloat_radar_controller.dart';
import 'package:aeroshrink/features/bloat_radar/bloat_radar_home_page.dart';
import 'package:aeroshrink/features/bloat_radar/bloat_sort.dart';
import 'package:aeroshrink/features/engine_debug/engine_debug_controller.dart';
import 'package:aeroshrink/features/preview/before_after_preview_page.dart';
import 'package:aeroshrink/features/preview/quick_lightbox_page.dart';
import 'package:aeroshrink/l10n/aeroshrink_strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../engine_debug/engine_debug_controller_test.dart';
import 'bloat_radar_commercial_flow_test.dart' show RecordingBatchGateway;

ScannedMediaHeader _header({
  required String id,
  required int sizeBytes,
  required int createdAtEpochMs,
  ScanMediaKind kind = ScanMediaKind.image,
}) {
  return ScannedMediaHeader(
    assetId: id,
    sourceUri: 'content://media/external/images/media/$id',
    displayName: '$id.jpg',
    kind: kind,
    sizeBytes: sizeBytes,
    width: 4000,
    height: 3000,
    durationMs: kind == ScanMediaKind.video ? 3000 : 0,
    createdAtEpochMs: createdAtEpochMs,
    isFavorite: false,
    isCloudOnly: false,
    sizeResolved: true,
    albumName: 'Camera',
    mimeType: 'image/jpeg',
  );
}

class _ThumbScanner implements MediaScannerGateway {
  _ThumbScanner({required this.headers});

  final List<ScannedMediaHeader> headers;
  final List<int> maxEdges = <int>[];
  final _access = StreamController<LibraryAccessLevel>.broadcast();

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
        totalItems: headers.length,
        totalBytes: headers.fold<int>(0, (s, h) => s + h.sizeBytes),
        scanDurationMs: 42,
        scannedAtEpochMs: 1,
        accessLevel: LibraryAccessLevel.authorized,
      );

  @override
  Future<List<ScannedMediaHeader>> fetchHeaderChunk(int offset, int limit) async {
    if (offset >= headers.length) return const [];
    return headers.skip(offset).take(limit).toList(growable: false);
  }

  @override
  Future<List<ScannedMediaHeader>> enrichHeaderSizes(List<String> assetIds) async =>
      headers.where((h) => assetIds.contains(h.assetId)).toList();

  @override
  Future<List<ThumbnailResult>> loadThumbnails(
    List<ThumbnailRequest> requests,
  ) async {
    for (final r in requests) {
      maxEdges.add(r.maxEdgePx);
    }
    // 1x1 red JPEG — valid codec payload for widget Image.memory.
    final jpeg = Uint8List.fromList(const <int>[
      0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01,
      0x01, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0xFF, 0xDB, 0x00, 0x43,
      0x00, 0x08, 0x06, 0x06, 0x07, 0x06, 0x05, 0x08, 0x07, 0x07, 0x07, 0x09,
      0x09, 0x08, 0x0A, 0x0C, 0x14, 0x0D, 0x0C, 0x0B, 0x0B, 0x0C, 0x19, 0x12,
      0x13, 0x0F, 0x14, 0x1D, 0x1A, 0x1F, 0x1E, 0x1D, 0x1A, 0x1C, 0x1C, 0x20,
      0x24, 0x2E, 0x27, 0x20, 0x22, 0x2C, 0x23, 0x1C, 0x1C, 0x28, 0x37, 0x29,
      0x2C, 0x30, 0x31, 0x34, 0x34, 0x34, 0x1F, 0x27, 0x39, 0x3D, 0x38, 0x32,
      0x3C, 0x2E, 0x33, 0x34, 0x32, 0xFF, 0xC0, 0x00, 0x0B, 0x08, 0x00, 0x01,
      0x00, 0x01, 0x01, 0x01, 0x11, 0x00, 0xFF, 0xC4, 0x00, 0x14, 0x00, 0x01,
      0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
      0x00, 0x00, 0x00, 0x03, 0xFF, 0xC4, 0x00, 0x14, 0x10, 0x01, 0x00, 0x00,
      0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
      0x00, 0x00, 0xFF, 0xDA, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3F, 0x00,
      0x37, 0xFF, 0xD9,
    ]);
    return requests
        .map(
          (r) => ThumbnailResult(
            assetId: r.assetId,
            jpegBytes: jpeg,
            width: 64,
            height: 64,
          ),
        )
        .toList();
  }

  @override
  Future<PreviewResult> prepareBeforeAfterPreview(PreviewRequest request) async {
    return PreviewResult(
      assetId: request.assetId,
      status: ScanPreviewStatus.skippedNoGain,
      originalSizeBytes: 1,
      compressedSizeBytes: 1,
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

void main() {
  test('sort modes preserve selectedIds on controller', () async {
    final scanner = _ThumbScanner(
      headers: [
        _header(id: 'small', sizeBytes: 1 * 1024 * 1024, createdAtEpochMs: 300),
        _header(id: 'large', sizeBytes: 90 * 1024 * 1024, createdAtEpochMs: 100),
        _header(id: 'mid', sizeBytes: 40 * 1024 * 1024, createdAtEpochMs: 200),
      ],
    );
    final batch = RecordingBatchGateway();
    final controller = BloatRadarController(scanner: scanner, batchQueue: batch);
    await controller.initialize();

    controller.toggleSelection('mid');
    controller.toggleSelection('small');
    expect(controller.selectedIds, containsAll(['mid', 'small']));

    controller.setSortMode(BloatSortMode.sizeLargeToSmall);
    expect(controller.visibleItems.first.assetId, 'large');
    expect(controller.selectedIds, containsAll(['mid', 'small']));
    expect(controller.selectedCount, 2);

    controller.setSortMode(BloatSortMode.dateOldestFirst);
    expect(controller.visibleItems.map((e) => e.assetId).toList(), [
      'large',
      'mid',
      'small',
    ]);
    expect(controller.selectedIds, containsAll(['mid', 'small']));
    expect(controller.lastHeaderScanDurationMs, 42);

    controller.dispose();
    scanner.dispose();
  });

  testWidgets('quick lightbox opens, loads maxEdge 1440, routes to Before/After', (
    tester,
  ) async {
    final scanner = _ThumbScanner(
      headers: [
        _header(id: 'img1', sizeBytes: 12 * 1024 * 1024, createdAtEpochMs: 1),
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
      MaterialApp(
        localizationsDelegates: aeroshrinkLocalizationDelegates,
        supportedLocales: const [Locale('en'), Locale('vi')],
        home: BloatRadarHomePage(
          controller: controller,
          debugController: debug,
          batchQueueRepository: repo,
        ),
      ),
    );
    await controller.initialize();
    await tester.pumpAndSettle();

    // Tap size overlay on the grid tile (not the "Select all >50 MB" action).
    await tester.tap(find.text('12.0 MB'));
    await tester.pumpAndSettle();
    expect(controller.selectedCount, 1);
    expect(find.byType(BeforeAfterPreviewPage), findsNothing);

    await tester.tap(find.byTooltip('Quick preview'));
    await tester.pumpAndSettle();
    expect(find.byType(QuickLightboxPage), findsOneWidget);
    expect(scanner.maxEdges, contains(1440));
    expect(find.text('Compare Before/After'), findsOneWidget);

    await tester.tap(find.text('Compare Before/After'));
    await tester.pumpAndSettle();
    expect(find.byType(BeforeAfterPreviewPage), findsOneWidget);

    Navigator.of(tester.element(find.byType(BeforeAfterPreviewPage))).pop();
    await tester.pumpAndSettle();
    Navigator.of(tester.element(find.byType(QuickLightboxPage))).pop();
    await tester.pumpAndSettle();
    expect(controller.lightboxPreviewBytes('img1'), isNull);

    controller.dispose();
    scanner.dispose();
    debug.dispose();
    repo.dispose();
  });
}
