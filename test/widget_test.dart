import 'package:aeroshrink/app/aeroshrink_app.dart';
import 'package:aeroshrink/core/contracts/media_engine_gateway.dart';
import 'package:aeroshrink/features/engine_debug/engine_debug_controller.dart';
import 'package:aeroshrink/features/engine_debug/engine_debug_strings.dart';
import 'package:flutter_test/flutter_test.dart';

import 'features/engine_debug/engine_debug_controller_test.dart';

void main() {
  testWidgets('AeroShrinkApp boots into EngineDebugScreen cleanly', (tester) async {
    final gateway = FakeMediaEngineGateway();
    final controller = EngineDebugController(
      gateway: gateway,
      filePicker: FilePickerAdapter(),
    );

    await tester.pumpWidget(AeroShrinkApp(debugController: controller));
    expect(find.text(EngineDebugStrings.screenTitle), findsOneWidget);

    controller.dispose();
    gateway.dispose();
  });
}
