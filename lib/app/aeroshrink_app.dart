import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../features/batch_queue/batch_queue_repository.dart';
import '../features/bloat_radar/bloat_radar_controller.dart';
import '../features/bloat_radar/bloat_radar_home_page.dart';
import '../features/monetization/monetization_controller.dart';
import '../l10n/aeroshrink_locales.dart';
import '../l10n/aeroshrink_strings.dart';
import '../l10n/locale_controller.dart';
import '../theme/aeroshrink_palette.dart';
import '../theme/aeroshrink_theme.dart';
import '../theme/aeroshrink_theme_controller.dart';

class AeroShrinkApp extends StatefulWidget {
  const AeroShrinkApp({
    required this.monetization,
    required this.bloatRadarController,
    required this.batchQueueRepository,
    this.localeController,
    this.themeController,
    super.key,
  });

  final MonetizationController monetization;
  final BloatRadarController bloatRadarController;
  final BatchQueueRepository batchQueueRepository;
  final LocaleController? localeController;
  final AeroShrinkThemeController? themeController;

  @override
  State<AeroShrinkApp> createState() => _AeroShrinkAppState();
}

class _AeroShrinkAppState extends State<AeroShrinkApp> {
  late final LocaleController _locale;
  late final bool _ownsLocale;
  late final AeroShrinkThemeController _theme;
  late final bool _ownsTheme;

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
    final providedTheme = widget.themeController;
    if (providedTheme == null) {
      _theme = AeroShrinkThemeController();
      _ownsTheme = true;
    } else {
      _theme = providedTheme;
      _ownsTheme = false;
    }
    _theme.attach();
    unawaited(_theme.load());
  }

  @override
  void dispose() {
    if (_ownsLocale) _locale.dispose();
    if (_ownsTheme) _theme.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[_locale, _theme]),
      builder: (context, _) {
        final override = _locale.savedOverride;
        final tag = _locale.effectiveTag;
        return MaterialApp(
          title: 'AeroShrink',
          debugShowCheckedModeBanner: false,
          themeMode: _theme.themeMode,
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
          theme: AeroShrinkTheme.light(),
          darkTheme: AeroShrinkTheme.dark(),
          builder: (context, child) {
            final strings =
                Localizations.of<AeroShrinkStrings>(context, AeroShrinkStrings);
            final rtl = strings?.isRtl ?? tag == 'ar';
            final palette = AeroShrinkPalette.of(context);
            return LocaleScope(
              controller: _locale,
              child: AeroShrinkThemeScope(
                controller: _theme,
                child: AnnotatedRegion<SystemUiOverlayStyle>(
                  value: AeroShrinkTheme.overlayFor(palette),
                  child: Directionality(
                    textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
                    child: child ?? const SizedBox.shrink(),
                  ),
                ),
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
