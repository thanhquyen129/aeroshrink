import 'dart:async';

import 'package:flutter/widgets.dart';

import 'app/aeroshrink_app.dart';
import 'core/contracts/media_engine_gateway.dart';
import 'features/engine_debug/engine_debug_controller.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final gateway = PigeonMediaEngineGateway();
  final controller = EngineDebugController(
    gateway: gateway,
    filePicker: FilePickerAdapter(),
  );
  unawaited(controller.initialize());
  runApp(AeroShrinkApp(debugController: controller));
}
