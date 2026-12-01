import 'package:aeroshrink/app/aeroshrink_app.dart';
import 'package:aeroshrink/core/contracts/media_engine_gateway.dart';
import 'package:aeroshrink/core/generated/media_engine_api.g.dart';
import 'package:aeroshrink/features/engine_debug/engine_debug_controller.dart';
import 'package:aeroshrink/features/engine_debug/engine_debug_strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'engine_debug_controller_test.dart';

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
        errorMessage: 'Phase 1 stub active',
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

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(platformBrightness: Brightness.dark),
        child: AeroShrinkApp(debugController: controller),
      ),
    );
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
    await tester.scrollUntilVisible(
      find.byKey(const Key('manual_path_field')),
      200,
      scrollable: listScrollable,
    );
    await tester.enterText(
      find.byKey(const Key('manual_path_field')),
      '/data/local/tmp/sample.mp4',
    );
    await tester.tap(find.byKey(const Key('apply_manual_path_button')));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.byKey(const Key('run_compression_button')),
      200,
      scrollable: listScrollable,
    );
    await tester.tap(find.byKey(const Key('run_compression_button')));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.byKey(const Key('compression_result_card')),
      200,
      scrollable: listScrollable,
    );
    expect(find.byKey(const Key('compression_result_card')), findsOneWidget);
    expect(find.text('unsupportedCodec'), findsOneWidget);
    expect(find.text(EngineDebugStrings.notApplicable), findsOneWidget);

    controller.dispose();
    gateway.dispose();
  });
}
