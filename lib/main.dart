import 'dart:async';

import 'package:flutter/widgets.dart';

import 'app/aeroshrink_app.dart';
import 'core/contracts/batch_queue_gateway.dart';
import 'core/contracts/media_engine_gateway.dart';
import 'features/batch_queue/batch_queue_repository.dart';
import 'features/engine_debug/engine_debug_controller.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final gateway = PigeonMediaEngineGateway();
  final controller = EngineDebugController(
    gateway: gateway,
    filePicker: FilePickerAdapter(),
  );
  final batchQueueGateway = PigeonBatchQueueGateway();
  final batchQueueRepository = BatchQueueRepository(
    gateway: batchQueueGateway,
  );
  unawaited(controller.initialize());
  unawaited(batchQueueRepository.initialize());
  runApp(
    AeroShrinkApp(
      debugController: controller,
      batchQueueRepository: batchQueueRepository,
    ),
  );
}
