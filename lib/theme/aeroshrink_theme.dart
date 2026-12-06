import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'aeroshrink_palette.dart';

/// Light and dark [ThemeData] with [AeroShrinkPalette] installed.
abstract final class AeroShrinkTheme {
  static ThemeData light() => _build(AeroShrinkPalette.daylight);

  static ThemeData dark() => _build(AeroShrinkPalette.midnight);

  static SystemUiOverlayStyle overlayFor(AeroShrinkPalette palette) {
    final lightSurface = palette.brightness == Brightness.light;
    return SystemUiOverlayStyle(
      statusBarColor: palette.scaffold,
      statusBarIconBrightness:
          lightSurface ? Brightness.dark : Brightness.light,
      statusBarBrightness: lightSurface ? Brightness.light : Brightness.dark,
      systemNavigationBarColor: palette.scaffold,
      systemNavigationBarIconBrightness:
          lightSurface ? Brightness.dark : Brightness.light,
      systemNavigationBarDividerColor: palette.cardBorder,
    );
  }

  static ThemeData _build(AeroShrinkPalette palette) {
    final scheme = ColorScheme(
      brightness: palette.brightness,
      primary: palette.ctaBackground,
      onPrimary: palette.ctaForeground,
      secondary: palette.chipActive,
      onSecondary: palette.chipActiveText,
      error: palette.bloatText,
      onError: palette.chipActiveText,
      surface: palette.sheetSurface,
      onSurface: palette.textPrimary,
      onSurfaceVariant: palette.textSecondary,
      outline: palette.cardBorder,
      outlineVariant: palette.sheetBorder,
      surfaceTint: palette.scaffold,
      primaryContainer: palette.card,
      onPrimaryContainer: palette.textPrimary,
    );
    final border = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(16),
      side: BorderSide(color: palette.sheetBorder),
    );
    return ThemeData(
      useMaterial3: true,
      brightness: palette.brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: palette.scaffold,
      canvasColor: palette.scaffold,
      splashFactory: InkRipple.splashFactory,
      extensions: <ThemeExtension<dynamic>>[palette],
      iconTheme: IconThemeData(color: palette.textPrimary),
      dividerTheme: DividerThemeData(color: palette.cardBorder, space: 1),
      appBarTheme: AppBarTheme(
        backgroundColor: palette.scaffold,
        foregroundColor: palette.textPrimary,
        surfaceTintColor: palette.scaffold,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        systemOverlayStyle: overlayFor(palette),
        titleTextStyle: TextStyle(
          color: palette.textPrimary,
          fontSize: 21,
          fontWeight: FontWeight.w800,
        ),
      ),
      textTheme: TextTheme(
        headlineMedium: aeroFigures(
          color: palette.heroMetric,
          fontSize: 32,
          fontWeight: FontWeight.w800,
        ),
        headlineSmall: TextStyle(
          color: palette.textPrimary,
          fontSize: 22,
          fontWeight: FontWeight.w800,
        ),
        titleLarge: TextStyle(
          color: palette.textPrimary,
          fontSize: 20,
          fontWeight: FontWeight.w700,
        ),
        titleMedium: TextStyle(
          color: palette.textPrimary,
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
        bodyLarge: TextStyle(color: palette.textPrimary, fontSize: 16),
        bodyMedium: TextStyle(color: palette.textSecondary, fontSize: 14),
        bodySmall: TextStyle(color: palette.textSecondary, fontSize: 12),
        labelLarge: TextStyle(
          color: palette.textPrimary,
          fontSize: 14,
          fontWeight: FontWeight.w700,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) {
              return palette.ctaDisabled;
            }
            if (states.contains(WidgetState.pressed)) {
              return palette.ctaPressed;
            }
            return palette.ctaBackground;
          }),
          foregroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) {
              return palette.ctaDisabledText;
            }
            return palette.ctaForeground;
          }),
          minimumSize: const WidgetStatePropertyAll<Size>(Size.fromHeight(54)),
          shape: const WidgetStatePropertyAll<OutlinedBorder>(
            RoundedRectangleBorder(
              borderRadius: BorderRadius.all(Radius.circular(16)),
            ),
          ),
          textStyle: const WidgetStatePropertyAll<TextStyle>(
            TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: ButtonStyle(
          foregroundColor: WidgetStatePropertyAll<Color>(palette.textPrimary),
          side: WidgetStatePropertyAll<BorderSide>(
            BorderSide(color: palette.cardBorder),
          ),
          minimumSize: const WidgetStatePropertyAll<Size>(Size.fromHeight(48)),
          shape: const WidgetStatePropertyAll<OutlinedBorder>(
            RoundedRectangleBorder(
              borderRadius: BorderRadius.all(Radius.circular(16)),
            ),
          ),
          textStyle: const WidgetStatePropertyAll<TextStyle>(
            TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(foregroundColor: palette.emeraldAccent),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: palette.emeraldAccent,
        linearTrackColor: palette.chipInactive,
        circularTrackColor: palette.chipInactive,
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: palette.sheetSurface,
        contentTextStyle: TextStyle(color: palette.textPrimary, fontSize: 14),
        actionTextColor: palette.emeraldAccent,
        behavior: SnackBarBehavior.floating,
        elevation: 0,
        shape: border,
      ),
      dialogTheme: DialogTheme(
        backgroundColor: palette.sheetSurface,
        surfaceTintColor: palette.sheetSurface,
        elevation: 0,
        shape: border,
        titleTextStyle: TextStyle(
          color: palette.textPrimary,
          fontSize: 20,
          fontWeight: FontWeight.w700,
        ),
        contentTextStyle: TextStyle(color: palette.textSecondary, fontSize: 14),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: palette.sheetSurface,
        surfaceTintColor: palette.sheetSurface,
        dragHandleColor: palette.dragHandle,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
          side: BorderSide(color: palette.sheetBorder),
        ),
      ),
      bannerTheme: MaterialBannerThemeData(
        backgroundColor: palette.card,
        contentTextStyle: TextStyle(color: palette.textPrimary, fontSize: 14),
        dividerColor: palette.cardBorder,
      ),
      listTileTheme: ListTileThemeData(
        iconColor: palette.textPrimary,
        textColor: palette.textPrimary,
      ),
      radioTheme: RadioThemeData(
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return palette.emeraldAccent;
          }
          return palette.textSecondary;
        }),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return palette.ctaForeground;
          }
          return palette.textSecondary;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return palette.emeraldAccent;
          }
          return palette.chipInactive;
        }),
      ),
      dividerColor: palette.cardBorder,
    );
  }
}
