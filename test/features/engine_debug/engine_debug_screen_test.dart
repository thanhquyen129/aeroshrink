import 'dart:async';

import 'package:aeroshrink/core/contracts/media_engine_gateway.dart';
import 'package:aeroshrink/core/generated/media_engine_api.g.dart';
import 'package:aeroshrink/features/engine_debug/engine_debug_controller.dart';
import 'package:aeroshrink/features/engine_debug/engine_debug_screen.dart';
import 'package:aeroshrink/features/engine_debug/engine_debug_strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'engine_debug_controller_test.dart';

Widget _wrapDebug(EngineDebugController controller) {
  return MaterialApp(
    theme: ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
    ),
    home: EngineDebugScreen(controller: controller),
  );
}

Future<void> _scrollToWidget(
  WidgetTester tester,
  Finder scrollable,
  Finder target,
) async {
  await tester.scrollUntilVisible(target, 150, scrollable: scrollable);
  await Scrollable.ensureVisible(
    tester.element(target),
    alignment: 0.5,
  );
  await tester.pump();
}

void main() {
  testWidgets('EngineDebugScreen renders panels, supports manual path, cleanup, and dark theme', (tester) async {
    final gateway = FakeMediaEngineGateway()
      ..thermalLevelToReturn = DeviceThermalLevel.nominal
      ..reclaimedBytesToReturn = 2048
      ..compressResultToReturn = CompressionResult(
        taskId: 'dbg_ui',
        status: CompressionStatus.failed,
        originalSizeBytes: 4096,
        compressedSizeBytes: 0,
        durationMs: 12,
        errorCode: CompressionErrorCode.unsupportedCodec,
        errorMessage: 'Video encode rejected for harness fixture',
      );
    final picker = FakeDebugFilePicker();
    final controller = EngineDebugController(
      gateway: gateway,
      filePicker: picker,
      fileInspector: (path) async => PickedMediaInfo(
        path: path,
        name: 'sample.mp4',
        sizeBytes: 4096,
      ),
    );
    await controller.initialize();

    await tester.pumpWidget(_wrapDebug(controller));
    await tester.pumpAndSettle();

    expect(find.text(EngineDebugStrings.screenTitle), findsOneWidget);
    expect(find.text(EngineDebugStrings.thermalNominal), findsOneWidget);

    await tester.tap(find.text(EngineDebugStrings.cleanupButton));
    await tester.pumpAndSettle();
    expect(find.textContaining('2.0 KB (2048 B)'), findsOneWidget);
    expect(picker.clearCalls, 1);

    final listScrollable = find
        .descendant(
          of: find.byKey(const Key('engine_debug_list')),
          matching: find.byType(Scrollable),
        )
        .first;
    await _scrollToWidget(
      tester,
      listScrollable,
      find.byKey(const Key('manual_path_field')),
    );
    await tester.enterText(
      find.byKey(const Key('manual_path_field')),
      '/data/local/tmp/sample.mp4',
    );
    await _scrollToWidget(
      tester,
      listScrollable,
      find.byKey(const Key('apply_manual_path_button')),
    );
    await tester.tap(find.byKey(const Key('apply_manual_path_button')));
    await tester.pumpAndSettle();

    await _scrollToWidget(
      tester,
      listScrollable,
      find.byKey(const Key('run_compression_button')),
    );
    await tester.tap(find.byKey(const Key('run_compression_button')));
    await tester.pumpAndSettle();

    await _scrollToWidget(
      tester,
      listScrollable,
      find.byKey(const Key('compression_result_card')),
    );
    expect(find.byKey(const Key('compression_result_card')), findsOneWidget);
    expect(find.text('unsupportedCodec'), findsOneWidget);
    expect(find.text(EngineDebugStrings.notApplicable), findsWidgets);

    controller.dispose();
    gateway.dispose();
  });

  testWidgets('EngineDebugScreen displays live video progress, cancel, WhatsApp 16MB chip, and busy probe', (tester) async {
    final completer = Completer<CompressionResult>();
    final gateway = FakeMediaEngineGateway()
      ..pendingCompressCompleter = completer
      ..overlappingVideoProbeResultToReturn = CompressionResult(
        taskId: 'dbg_busy_ui',
        status: CompressionStatus.failed,
        originalSizeBytes: 40 * 1024 * 1024,
        compressedSizeBytes: 0,
        durationMs: 1,
        errorCode: CompressionErrorCode.hardwareEncoderBusy,
        errorMessage: 'Hardware encoder busy',
      );
    final picker = FakeDebugFilePicker();
    final controller = EngineDebugController(
      gateway: gateway,
      filePicker: picker,
      fileInspector: (path) async => PickedMediaInfo(
        path: path,
        name: 'clip_4k60.mp4',
        sizeBytes: 40 * 1024 * 1024,
      ),
    );
    await controller.initialize();
    await controller.applyManualFilePath('/data/local/tmp/clip_4k60.mp4');

    await tester.pumpWidget(_wrapDebug(controller));
    await tester.pumpAndSettle();

    final listScrollable = find
        .descendant(
          of: find.byKey(const Key('engine_debug_list')),
          matching: find.byType(Scrollable),
        )
        .first;

    await _scrollToWidget(
      tester,
      listScrollable,
      find.byKey(const Key('preset_chip_whatsapp_16mb')),
    );
    await tester.tap(find.byKey(const Key('preset_chip_whatsapp_16mb')));
    await tester.pumpAndSettle();
    expect(controller.preset, CompressionPreset.targetSize);
    expect(controller.targetSizeBytes, 16 * 1024 * 1024);

    await _scrollToWidget(
      tester,
      listScrollable,
      find.byKey(const Key('run_compression_button')),
    );
    await tester.tap(find.byKey(const Key('run_compression_button')));
    await tester.pump();

    final activeTaskId = controller.activeTaskId!;
    gateway.progressController.add((taskId: activeTaskId, progress: 0.45));
    await tester.pump();

    await _scrollToWidget(
      tester,
      listScrollable,
      find.byKey(const Key('live_progress_indicator')),
    );
    expect(find.byKey(const Key('live_progress_indicator')), findsOneWidget);
    expect(find.textContaining('45.0%'), findsOneWidget);

    await _scrollToWidget(
      tester,
      listScrollable,
      find.byKey(const Key('probe_busy_button')),
    );
    await tester.tap(find.byKey(const Key('probe_busy_button')));
    await tester.pump();

    await _scrollToWidget(
      tester,
      listScrollable,
      find.byKey(const Key('concurrency_probe_card')),
    );
    expect(find.text('hardwareEncoderBusy'), findsOneWidget);

    completer.complete(
      CompressionResult(
        taskId: activeTaskId,
        status: CompressionStatus.success,
        originalSizeBytes: 40 * 1024 * 1024,
        compressedSizeBytes: 15 * 1024 * 1024,
        durationMs: 2500,
        errorCode: CompressionErrorCode.none,
        outputTempPath: '/cache/aeroshrink_work/out.mp4',
        outputMimeType: 'video/mp4',
      ),
    );
    await tester.pumpAndSettle();

    await _scrollToWidget(
      tester,
      listScrollable,
      find.byKey(const Key('compression_result_card')),
    );
    expect(find.text('2.67x'), findsOneWidget);
    expect(find.text('16.00 MB/s'), findsOneWidget);

    controller.dispose();
    gateway.dispose();
  });
}
