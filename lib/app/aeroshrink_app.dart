import 'package:flutter/material.dart';

import '../features/batch_queue/batch_queue_repository.dart';
import '../features/bloat_radar/bloat_radar_controller.dart';
import '../features/bloat_radar/bloat_radar_home_page.dart';
import '../features/monetization/monetization_controller.dart';
import '../l10n/aeroshrink_locales.dart';
import '../l10n/aeroshrink_strings.dart';
import '../l10n/locale_controller.dart';

class AeroShrinkApp extends StatefulWidget {
  const AeroShrinkApp({
    required this.monetization,
    required this.bloatRadarController,
    required this.batchQueueRepository,
    this.localeController,
    super.key,
  });

  final MonetizationController monetization;
  final BloatRadarController bloatRadarController;
  final BatchQueueRepository batchQueueRepository;
  final LocaleController? localeController;

  @override
  State<AeroShrinkApp> createState() => _AeroShrinkAppState();
}

class _AeroShrinkAppState extends State<AeroShrinkApp> {
  late final LocaleController _locale;
  late final bool _ownsLocale;

  @override
  void initState() {
    super.initState();
    final provided = widget.localeController;
    if (provided == null) {
      _locale = LocaleController(store: MemoryLocaleStore());
      _ownsLocale = true;
    } else {
      _locale = provided;
      _ownsLocale = false;
    }
  }

  @override
  void dispose() {
    if (_ownsLocale) _locale.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _locale,
      builder: (context, _) {
        final override = _locale.savedOverride;
        final tag = _locale.effectiveTag;
        return MaterialApp(
          title: 'AeroShrink',
          debugShowCheckedModeBanner: false,
          themeMode: ThemeMode.system,
          locale: override == kAppLocaleSystem
              ? null
              : AeroShrinkLocales.toFlutter(tag),
          localeResolutionCallback: (device, supported) {
            final resolved = override == kAppLocaleSystem
                ? AeroShrinkLocales.resolve(device ?? const Locale('en'))
                : tag;
            return AeroShrinkLocales.toFlutter(resolved);
          },
          localizationsDelegates: aeroshrinkLocalizationDelegates,
          supportedLocales: AeroShrinkLocales.supported,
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
          builder: (context, child) {
            final strings =
                Localizations.of<AeroShrinkStrings>(context, AeroShrinkStrings);
            final rtl = strings?.isRtl ?? tag == 'ar';
            return LocaleScope(
              controller: _locale,
              child: Directionality(
                textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
                child: child ?? const SizedBox.shrink(),
              ),
            );
          },
          home: BloatRadarHomePage(
            controller: widget.bloatRadarController,
            monetization: widget.monetization,
            batchQueueRepository: widget.batchQueueRepository,
          ),
        );
      },
    );
  }
}
