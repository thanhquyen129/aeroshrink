import 'package:aeroshrink/l10n/aeroshrink_locales.dart';
import 'package:aeroshrink/l10n/aeroshrink_strings.dart';
import 'package:aeroshrink/theme/aeroshrink_theme.dart';
import 'package:aeroshrink/theme/aeroshrink_theme_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('clock boundaries: 01:00 is night and wakes at 06:00 the same day', () {
    final atOne = DateTime(2026, 12, 6, 1, 0);
    expect(AeroShrinkThemeController.isDaylight(atOne), isFalse);
    expect(
      AeroShrinkThemeController.nextBoundary(atOne),
      DateTime(2026, 12, 6, 6),
    );
    expect(
      AeroShrinkThemeController.nextBoundary(DateTime(2026, 12, 6, 5, 59)),
      DateTime(2026, 12, 6, 6),
    );
    expect(
      AeroShrinkThemeController.nextBoundary(DateTime(2026, 12, 6, 6)),
      DateTime(2026, 12, 6, 18),
    );
    expect(
      AeroShrinkThemeController.nextBoundary(DateTime(2026, 12, 6, 17, 59)),
      DateTime(2026, 12, 6, 18),
    );
    expect(
      AeroShrinkThemeController.nextBoundary(DateTime(2026, 12, 6, 18)),
      DateTime(2026, 12, 7, 6),
    );
    expect(
      AeroShrinkThemeController.nextBoundary(DateTime(2026, 12, 6, 23, 30)),
      DateTime(2026, 12, 7, 6),
    );
  });

  test('10:00 is light with a moon icon and 21:00 is dark with a sun icon', () async {
    final morning = _controller(DateTime(2026, 12, 6, 10));
    await morning.load();
    expect(morning.isDark, isFalse);
    expect(morning.themeMode, ThemeMode.light);
    expect(morning.toggleIcon, Icons.dark_mode_rounded);
    expect(morning.tooltipKey, 'themeToNight');

    final night = _controller(DateTime(2026, 12, 6, 21));
    await night.load();
    expect(night.isDark, isTrue);
    expect(night.themeMode, ThemeMode.dark);
    expect(night.toggleIcon, Icons.light_mode_rounded);
    expect(night.tooltipKey, 'themeToDay');
    morning.dispose();
    night.dispose();
  });

  test('one tap at 21:00 keeps light at 22:00 and the next tap clears it', () async {
    final store = MemoryThemePreferenceStore();
    var now = DateTime(2026, 12, 6, 21);
    final first = AeroShrinkThemeController(
      now: () => now,
      store: store,
      observeLifecycle: false,
    );
    await first.load();
    expect(first.toggle(), 'themeSwitchedDay');
    expect(first.isDark, isFalse);
    expect(store.value, isNotNull);
    first.dispose();

    now = DateTime(2026, 12, 6, 22);
    final second = AeroShrinkThemeController(
      now: () => now,
      store: store,
      observeLifecycle: false,
    );
    await second.load();
    expect(second.isDark, isFalse);
    expect(second.toggleIcon, Icons.dark_mode_rounded);
    expect(second.toggle(), 'themeSwitchedNight');
    expect(second.isDark, isTrue);
    expect(store.value, isNull);
    second.dispose();
  });

  test('manual light from 21:00 expires after 06:00 and 19:00 the next day is dark', () async {
    final store = MemoryThemePreferenceStore();
    final night = AeroShrinkThemeController(
      now: () => DateTime(2026, 12, 6, 21),
      store: store,
      observeLifecycle: false,
    );
    await night.load();
    night.toggle();
    night.dispose();

    final nextEvening = AeroShrinkThemeController(
      now: () => DateTime(2026, 12, 7, 19),
      store: store,
      observeLifecycle: false,
    );
    await nextEvening.load();
    expect(nextEvening.isDark, isTrue);
    expect(store.value, isNull);
    nextEvening.dispose();
  });

  test('rewinding the clock by more than 13 hours drops the override', () async {
    final store = MemoryThemePreferenceStore();
    final night = AeroShrinkThemeController(
      now: () => DateTime(2026, 12, 6, 21),
      store: store,
      observeLifecycle: false,
    );
    await night.load();
    night.toggle();
    final expires = DateTime.fromMillisecondsSinceEpoch(store.value!.expiresAtMs);
    expect(expires, DateTime(2026, 12, 7, 6));
    night.dispose();

    final rewound = AeroShrinkThemeController(
      now: () => DateTime(2026, 12, 5, 10),
      store: store,
      observeLifecycle: false,
    );
    await rewound.load();
    expect(rewound.isDark, isFalse);
    expect(store.value, isNull);
    expect(
      AeroShrinkThemeController.overrideStillValid(
        DateTime(2026, 12, 5, 10),
        DateTime(2026, 12, 7, 6),
      ),
      isFalse,
    );
    rewound.dispose();
  });

  testWidgets('Arabic 360dp app bar at 1.3 text scale does not overflow', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final theme = _controller(DateTime(2026, 12, 6, 21));
    await theme.load();

    await tester.pumpWidget(
      AeroShrinkThemeScope(
        controller: theme,
        child: MaterialApp(
          theme: AeroShrinkTheme.light(),
          darkTheme: AeroShrinkTheme.dark(),
          themeMode: theme.themeMode,
          locale: const Locale('ar'),
          localizationsDelegates: aeroshrinkLocalizationDelegates,
          supportedLocales: AeroShrinkLocales.supported,
          builder: (context, child) {
            return MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: const TextScaler.linear(1.3),
              ),
              child: child ?? const SizedBox.shrink(),
            );
          },
          home: Builder(
            builder: (context) {
              final palette = Theme.of(context);
              return Scaffold(
                appBar: AppBar(
                  title: const Text('AeroShrink'),
                  actions: [
                    IconButton(
                      key: const Key('theme-toggle'),
                      tooltip: AeroShrinkStrings.of(context).text(theme.tooltipKey),
                      onPressed: () {
                        theme.toggle();
                        (context as Element).markNeedsBuild();
                      },
                      icon: Icon(theme.toggleIcon),
                    ),
                    IconButton(
                      tooltip: AeroShrinkStrings.of(context).languageTooltip,
                      onPressed: () {},
                      icon: const Icon(Icons.language),
                    ),
                    IconButton(
                      onPressed: () {},
                      icon: const Icon(Icons.lock_open),
                    ),
                    IconButton(
                      onPressed: () {},
                      icon: const Icon(Icons.history),
                    ),
                  ],
                ),
                body: ColoredBox(color: palette.scaffoldBackgroundColor),
              );
            },
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byIcon(Icons.light_mode_rounded), findsOneWidget);
    expect(Theme.of(tester.element(find.byType(Scaffold))).brightness, Brightness.dark);

    expect(theme.toggle(), 'themeSwitchedDay');
    expect(theme.themeMode, ThemeMode.light);
    expect(theme.isDark, isFalse);
    theme.dispose();
  });
}

AeroShrinkThemeController _controller(DateTime fixed) {
  return AeroShrinkThemeController(
    now: () => fixed,
    store: MemoryThemePreferenceStore(),
    observeLifecycle: false,
  );
}
