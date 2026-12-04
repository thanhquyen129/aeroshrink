import 'package:flutter/material.dart';

import '../features/batch_queue/batch_queue_repository.dart';
import '../features/bloat_radar/bloat_radar_controller.dart';
import '../features/bloat_radar/bloat_radar_home_page.dart';
import '../features/engine_debug/engine_debug_controller.dart';
import '../l10n/aeroshrink_strings.dart';

class AeroShrinkApp extends StatelessWidget {
  const AeroShrinkApp({
    required this.debugController,
    required this.bloatRadarController,
    this.batchQueueRepository,
    super.key,
  });

  final EngineDebugController debugController;
  final BloatRadarController bloatRadarController;
  final BatchQueueRepository? batchQueueRepository;

  @override
  Widget build(BuildContext context) {
    final repo = batchQueueRepository;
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
      home: repo == null
          ? const Scaffold(body: Center(child: Text('Batch queue unavailable')))
          : BloatRadarHomePage(
              controller: bloatRadarController,
              debugController: debugController,
              batchQueueRepository: repo,
            ),
    );
  }
}
