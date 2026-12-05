import 'package:flutter/material.dart';

import '../features/batch_queue/batch_queue_repository.dart';
import '../features/bloat_radar/bloat_radar_controller.dart';
import '../features/bloat_radar/bloat_radar_home_page.dart';
import '../features/monetization/monetization_controller.dart';
import '../l10n/aeroshrink_strings.dart';

class AeroShrinkApp extends StatelessWidget {
  const AeroShrinkApp({
    required this.monetization,
    required this.bloatRadarController,
    required this.batchQueueRepository,
    super.key,
  });

  final MonetizationController monetization;
  final BloatRadarController bloatRadarController;
  final BatchQueueRepository batchQueueRepository;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'AeroShrink',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.system,
      localizationsDelegates: aeroshrinkLocalizationDelegates,
      supportedLocales: const [
        Locale('en'),
        Locale('vi'),
      ],
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF0B6E4F),
          brightness: Brightness.light,
        ),
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF34D399),
          brightness: Brightness.dark,
        ),
      ),
      home: BloatRadarHomePage(
        controller: bloatRadarController,
        monetization: monetization,
        batchQueueRepository: batchQueueRepository,
      ),
    );
  }
}
