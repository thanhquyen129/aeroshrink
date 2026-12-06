import 'dart:async';

import 'package:flutter/widgets.dart';

import 'app/aeroshrink_app.dart';
import 'core/contracts/batch_queue_gateway.dart';
import 'core/contracts/media_engine_gateway.dart';
import 'core/contracts/media_scanner_gateway.dart';
import 'features/batch_queue/batch_queue_repository.dart';
import 'features/bloat_radar/bloat_radar_controller.dart';
import 'features/monetization/billing_gateway.dart';
import 'features/monetization/monetization_controller.dart';
import 'l10n/locale_controller.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final localeController = LocaleController(store: const MethodChannelLocaleStore());
  localeController.attach();
  await localeController.loadSaved();

  final billing = PigeonBillingGateway();
  final monetization = MonetizationController(gateway: billing);
  final engine = PigeonMediaEngineGateway();
  final batchQueueGateway = PigeonBatchQueueGateway();
  final batchQueueRepository = BatchQueueRepository(
    gateway: batchQueueGateway,
  );
  final scannerGateway = PigeonMediaScannerGateway();
  final bloatRadarController = BloatRadarController(
    scanner: scannerGateway,
    batchQueue: batchQueueGateway,
    isLifetimeUnlocked: () => monetization.isLifetimeUnlocked,
    storagePreflight: engine.checkStoragePreflight,
  );
  unawaited(monetization.initialize());
  unawaited(batchQueueRepository.initialize());
  unawaited(bloatRadarController.initialize());
  runApp(
    AeroShrinkApp(
      localeController: localeController,
      monetization: monetization,
      bloatRadarController: bloatRadarController,
      batchQueueRepository: batchQueueRepository,
    ),
  );
}
