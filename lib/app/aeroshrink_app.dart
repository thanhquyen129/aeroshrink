import 'package:flutter/material.dart';

import '../features/engine_debug/engine_debug_controller.dart';
import '../features/engine_debug/engine_debug_screen.dart';
import '../features/engine_debug/engine_debug_strings.dart';

class AeroShrinkApp extends StatelessWidget {
  const AeroShrinkApp({
    required this.debugController,
    super.key,
  });

  final EngineDebugController debugController;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: EngineDebugStrings.appTitle,
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.system,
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
      home: EngineDebugScreen(controller: debugController),
    );
  }
}
