import 'package:aeroshrink/theme/aeroshrink_palette.dart';
import 'package:aeroshrink/theme/aeroshrink_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('light theme resolves AeroShrinkPalette', (tester) async {
    late AeroShrinkPalette palette;
    late ThemeData theme;
    await tester.pumpWidget(
      MaterialApp(
        theme: AeroShrinkTheme.light(),
        home: Builder(
          builder: (context) {
            palette = AeroShrinkPalette.of(context);
            theme = Theme.of(context);
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    expect(theme.brightness, Brightness.light);
    expect(theme.extension<AeroShrinkPalette>(), isNotNull);
    expect(palette.scaffold, const Color(0xFFF4F7FA));
    expect(palette.emeraldAccent, const Color(0xFF059669));
    expect(palette.heroMetric, const Color(0xFF059669));
    expect(palette.ctaForeground, const Color(0xFF042419));
    expect(palette.ctaBackground, const Color(0xFF0FB977));
    expect(palette.viewerBackground, const Color(0xFF05080E));
  });

  testWidgets('dark theme resolves AeroShrinkPalette', (tester) async {
    late AeroShrinkPalette palette;
    late ThemeData theme;
    await tester.pumpWidget(
      MaterialApp(
        theme: AeroShrinkTheme.dark(),
        darkTheme: AeroShrinkTheme.dark(),
        themeMode: ThemeMode.dark,
        home: Builder(
          builder: (context) {
            palette = AeroShrinkPalette.of(context);
            theme = Theme.of(context);
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    expect(theme.brightness, Brightness.dark);
    expect(theme.extension<AeroShrinkPalette>(), same(AeroShrinkPalette.midnight));
    expect(palette.scaffold, const Color(0xFF0B111E));
    expect(palette.emeraldAccent, const Color(0xFF10D589));
    expect(palette.heroMetric, palette.emeraldAccent);
    expect(palette.ctaForeground, const Color(0xFF061A13));
    expect(palette.ctaBackground, const Color(0xFF10D589));
    expect(palette.viewerBackground, const Color(0xFF05080E));
  });

  test('palette lerp does not throw between daylight and midnight', () {
    final mid = AeroShrinkPalette.daylight.lerp(AeroShrinkPalette.midnight, 0.5);
    expect(mid, isA<AeroShrinkPalette>());
    expect(mid.scaffold, isNot(AeroShrinkPalette.daylight.scaffold));
    expect(mid.scaffold, isNot(AeroShrinkPalette.midnight.scaffold));
  });
}
