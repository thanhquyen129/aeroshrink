import 'package:aeroshrink/core/contracts/batch_queue_gateway.dart';
import 'package:aeroshrink/core/contracts/media_scanner_gateway.dart';
import 'package:aeroshrink/core/generated/batch_queue_api.g.dart';
import 'package:aeroshrink/core/generated/media_scanner_api.g.dart';
import 'package:aeroshrink/features/bloat_radar/bloat_radar_controller.dart';
import 'package:aeroshrink/features/shrink_flow/error_report_draft.dart';
import 'package:aeroshrink/features/shrink_flow/error_report_page.dart';
import 'package:aeroshrink/l10n/aeroshrink_locales.dart';
import 'package:aeroshrink/l10n/aeroshrink_strings.dart';
import 'package:aeroshrink/platform/system_mailbox.dart';
import 'package:aeroshrink/theme/aeroshrink_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('draft redacts private paths and keeps the code', () {
    const raw = 'outputValidationFailed\n'
        'Encoded duration drifted /storage/emulated/0/DCIM/a.mp4 '
        'content://media/external/video/media/55';
    final cleaned = ErrorReportDraft.redact(raw);
    expect(cleaned.contains('/storage/emulated'), isFalse);
    expect(cleaned.contains('content://…/55'), isTrue);
    expect(cleaned.contains('outputValidationFailed'), isTrue);
    expect(ErrorReportDraft.clip('abc', 2), 'a…');
  });

  test('scan failure shows the report once, then a retry state', () async {
    final scanner = _ThrowingScanner();
    final batch = _QuietBatch();
    final controller = BloatRadarController(
      scanner: scanner,
      batchQueue: batch,
    );
    await controller.initialize();
    expect(controller.phase, BloatRadarPhase.error);
    expect(controller.markErrorReportPresented(), isTrue);
    expect(controller.markErrorReportPresented(), isFalse);
    controller.dismissErrorReport();
    expect(controller.scanRetryArmed, isTrue);
    expect(controller.phase, BloatRadarPhase.error);
    expect(controller.markErrorReportPresented(), isFalse);
    controller.dispose();
    batch.dispose();
    scanner.dispose();
  });

  for (final tag in const ['vi', 'en', 'ar']) {
    testWidgets('error report $tag shows the contact sentence and mail fields', (tester) async {
      final strings = AeroShrinkStrings(tag);
      final mailbox = _RecordingMailbox();
      final controller = BloatRadarController(
        scanner: _ThrowingScanner(),
        batchQueue: _QuietBatch(),
      );
      addTearDown(controller.dispose);
      final draft = ErrorReportDraft(
        subject: strings.errMailSubject,
        codeBlock: 'outputValidationFailed\nEncoded duration drifted by 600ms',
        details: 'version: 1.0.0+1\nlocale: $tag\nstep: 95%\nmedia: video',
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AeroShrinkTheme.light(),
          darkTheme: AeroShrinkTheme.dark(),
          locale: Locale(tag),
          localizationsDelegates: aeroshrinkLocalizationDelegates,
          supportedLocales: AeroShrinkLocales.supported,
          home: ErrorReportPage(
            controller: controller,
            draft: draft,
            mailbox: mailbox,
          ),
        ),
      );
      await tester.pump();

      expect(find.byKey(const Key('error-report-page')), findsOneWidget);
      expect(find.text(strings.errContactDeveloper), findsWidgets);
      expect(find.text(strings.errGeneric), findsNothing);
      expect(find.text(ErrorReportDraft.recipient), findsOneWidget);
      expect(find.text(strings.errMailSubject), findsWidgets);
      expect(find.textContaining('outputValidationFailed'), findsOneWidget);
      expect(find.textContaining('version: 1.0.0+1'), findsOneWidget);
      expect(
        Directionality.of(tester.element(find.byKey(const Key('error-report-page')))),
        tag == 'ar' ? TextDirection.rtl : TextDirection.ltr,
      );
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const Key('error-mail-send')));
      await tester.pump();
      await tester.pump();
      expect(mailbox.recipient, ErrorReportDraft.recipient);
      expect(mailbox.subject, strings.errMailSubject);
      expect(mailbox.body, contains('outputValidationFailed'));
      expect(mailbox.body, contains('version: 1.0.0+1'));
    });
  }

  testWidgets('missing mail app copies the report and shows the fallback', (tester) async {
    final mailbox = _RecordingMailbox(opened: false);
    final controller = BloatRadarController(
      scanner: _ThrowingScanner(),
      batchQueue: _QuietBatch(),
    );
    addTearDown(controller.dispose);
    const draft = ErrorReportDraft(
      subject: 'Error report from AeroShrink',
      codeBlock: 'insufficientStorage\nNo space left on device',
      details: 'step: 98%',
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: AeroShrinkTheme.light(),
        locale: const Locale('en'),
        localizationsDelegates: aeroshrinkLocalizationDelegates,
        supportedLocales: AeroShrinkLocales.supported,
        home: ErrorReportPage(
          controller: controller,
          draft: draft,
          mailbox: mailbox,
        ),
      ),
    );
    await tester.pump();
    String? clipboardText;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          final args = call.arguments;
          if (args is Map) clipboardText = args['text'] as String?;
          return null;
        }
        if (call.method == 'Clipboard.getData') {
          return <String, dynamic>{'text': clipboardText};
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
    });
    await tester.ensureVisible(find.byKey(const Key('error-mail-send')));
    await tester.tap(find.byKey(const Key('error-mail-send')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(mailbox.body, contains('insufficientStorage'));
    expect(find.byKey(const Key('error-mail-fallback')), findsOneWidget);
    expect(clipboardText, contains('insufficientStorage'));
    expect(clipboardText, contains(ErrorReportDraft.recipient));
    expect(tester.takeException(), isNull);
  });
}

class _RecordingMailbox implements Mailbox {
  _RecordingMailbox({this.opened = true});

  final bool opened;
  String? recipient;
  String? subject;
  String? body;

  @override
  Future<DeviceSummary> deviceSummary() async => const DeviceSummary(
        version: '1.0.0+1',
        os: 'Android 14',
        model: 'SM-A356E',
      );

  @override
  Future<bool> openMailto({
    required String recipient,
    required String subject,
    required String body,
  }) async {
    this.recipient = recipient;
    this.subject = subject;
    this.body = body;
    return opened;
  }
}

class _ThrowingScanner implements MediaScannerGateway {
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
    throw StateError('scan failed');
  }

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
  Future<PreviewResult> prepareBeforeAfterPreview(PreviewRequest request) async {
    throw UnimplementedError();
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
  Stream<LibraryAccessLevel> get accessLevelStream => const Stream.empty();

  @override
  void dispose() {}
}

class _QuietBatch implements BatchQueueGateway {
  @override
  Future<BatchJobSnapshot> enqueueBatch(EnqueueBatchRequest request) {
    throw UnimplementedError();
  }

  @override
  Future<BatchJobSnapshot?> getJobSnapshot(String jobId) async => null;

  @override
  Future<List<BatchJobSnapshot>> listActiveAndRecentJobs(int limit) async => const [];

  @override
  Future<List<BatchItemSnapshot>> listJobItems(String jobId) async => const [];

  @override
  Future<void> pauseJob(String jobId) async {}

  @override
  Future<void> resumeJob(String jobId) async {}

  @override
  Future<void> cancelJob(String jobId) async {}

  @override
  Future<List<BatchJobSnapshot>> recoverAndResumeInterruptedJobs() async => const [];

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
  Future<List<SafetyNetRecord>> listSafetyNetHistory(int limit) async => const [];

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
  Stream<BatchJobSnapshot> get jobSnapshotStream => const Stream.empty();

  @override
  Stream<BatchItemProgressEvent> get itemProgressStream => const Stream.empty();

  @override
  Stream<BedsideModeStatus> get bedsideModeStream => const Stream.empty();

  @override
  Stream<TrashConfirmationEvent> get trashConfirmationStream => const Stream.empty();

  @override
  void dispose() {}
}
