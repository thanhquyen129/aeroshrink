import 'package:aeroshrink/app/aeroshrink_app.dart';
import 'package:aeroshrink/core/contracts/batch_queue_gateway.dart';
import 'package:aeroshrink/core/contracts/media_engine_gateway.dart';
import 'package:aeroshrink/core/contracts/media_scanner_gateway.dart';
import 'package:aeroshrink/core/generated/batch_queue_api.g.dart';
import 'package:aeroshrink/core/generated/media_scanner_api.g.dart';
import 'package:aeroshrink/features/batch_queue/batch_queue_repository.dart';
import 'package:aeroshrink/features/bloat_radar/bloat_radar_controller.dart';
import 'package:aeroshrink/features/engine_debug/engine_debug_controller.dart';
import 'package:aeroshrink/l10n/aeroshrink_strings.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'features/engine_debug/engine_debug_controller_test.dart';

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

void main() {
  testWidgets('AeroShrinkApp boots into Bloat Radar home', (tester) async {
    final gateway = FakeMediaEngineGateway();
    final debugController = EngineDebugController(
      gateway: gateway,
      filePicker: FilePickerAdapter(),
    );
    final batchGateway = _FakeBatchGateway();
    final repo = BatchQueueRepository(gateway: batchGateway);
    final scanner = _FakeScannerGateway();
    final bloat = BloatRadarController(
      scanner: scanner,
      batchQueue: batchGateway,
    );

    await tester.pumpWidget(
      AeroShrinkApp(
        debugController: debugController,
        bloatRadarController: bloat,
        batchQueueRepository: repo,
      ),
    );
    await tester.pump();
    expect(find.text('AeroShrink'), findsOneWidget);

    debugController.dispose();
    bloat.dispose();
    repo.dispose();
    gateway.dispose();
  });

  testWidgets('EN and VI string delegates load', (tester) async {
    final en = await const AeroShrinkStringsDelegate().load(const Locale('en'));
    final vi = await const AeroShrinkStringsDelegate().load(const Locale('vi'));
    expect(en.bucketMostBloated, 'Most Bloated');
    expect(vi.bucketMostBloated, 'Béo phì nhất');
  });
}
