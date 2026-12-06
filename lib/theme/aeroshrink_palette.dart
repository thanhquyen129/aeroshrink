import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';

/// Midnight Emerald and Daylight Emerald colors for AeroShrink.
///
/// Hex values live only in this file. Screens read [AeroShrinkPalette.of].
@immutable
class AeroShrinkPalette extends ThemeExtension<AeroShrinkPalette> {
  const AeroShrinkPalette({
    required this.brightness,
    required this.scaffold,
    required this.scaffoldGlow,
    required this.card,
    required this.cardBorder,
    required this.cardShadow,
    required this.cardSelected,
    required this.cardSelectedBorder,
    required this.cardSelectedBorderWidth,
    required this.heroGradientStart,
    required this.heroGradientEnd,
    required this.heroBorder,
    required this.heroMetric,
    required this.emeraldAccent,
    required this.ctaBackground,
    required this.ctaPressed,
    required this.ctaForeground,
    required this.ctaDisabled,
    required this.ctaDisabledText,
    required this.offlineBackground,
    required this.offlineBorder,
    required this.offlineForeground,
    required this.chipActive,
    required this.chipActiveText,
    required this.chipInactive,
    required this.chipInactiveBorder,
    required this.chipInactiveText,
    required this.bloatText,
    required this.bloatBadgeBackground,
    required this.bloatBadgeBorder,
    required this.bloatBadgeText,
    required this.textPrimary,
    required this.textSecondary,
    required this.heroOverline,
    required this.sheetSurface,
    required this.sheetBorder,
    required this.dragHandle,
    required this.viewerBackground,
    required this.viewerForeground,
    required this.viewerScrim,
    required this.viewerMuted,
  });

  final Brightness brightness;
  final Color scaffold;

  /// Top glow painted once behind the home body. Same as [scaffold] in daylight.
  final Color scaffoldGlow;
  final Color card;
  final Color cardBorder;
  final Color cardShadow;
  final Color cardSelected;
  final Color cardSelectedBorder;
  final double cardSelectedBorderWidth;
  final Color heroGradientStart;
  final Color heroGradientEnd;
  final Color heroBorder;
  final Color heroMetric;
  final Color emeraldAccent;
  final Color ctaBackground;
  final Color ctaPressed;
  final Color ctaForeground;
  final Color ctaDisabled;
  final Color ctaDisabledText;
  final Color offlineBackground;
  final Color offlineBorder;
  final Color offlineForeground;
  final Color chipActive;
  final Color chipActiveText;
  final Color chipInactive;
  final Color chipInactiveBorder;
  final Color chipInactiveText;
  final Color bloatText;
  final Color bloatBadgeBackground;
  final Color bloatBadgeBorder;
  final Color bloatBadgeText;
  final Color textPrimary;
  final Color textSecondary;
  final Color heroOverline;
  final Color sheetSurface;
  final Color sheetBorder;
  final Color dragHandle;

  /// Letterbox behind photos and video. Dark in both themes.
  final Color viewerBackground;
  final Color viewerForeground;
  final Color viewerScrim;
  final Color viewerMuted;

  bool get isDark => brightness == Brightness.dark;

  bool get paintsScaffoldGlow => scaffoldGlow != scaffold;

  static const AeroShrinkPalette midnight = AeroShrinkPalette(
    brightness: Brightness.dark,
    scaffold: Color(0xFF0B111E),
    scaffoldGlow: Color(0xFF0D2534),
    card: Color(0xFF151D2E),
    cardBorder: Color(0xFF25324A),
    cardShadow: Color(0x00000000),
    cardSelected: Color(0xFF182438),
    cardSelectedBorder: Color(0xA622A2F2),
    cardSelectedBorderWidth: 1.2,
    heroGradientStart: Color(0xFF102E3B),
    heroGradientEnd: Color(0xFF0D202C),
    heroBorder: Color(0xFF1F6E7D),
    heroMetric: Color(0xFF10D589),
    emeraldAccent: Color(0xFF10D589),
    ctaBackground: Color(0xFF10D589),
    ctaPressed: Color(0xFF0EB976),
    ctaForeground: Color(0xFF061A13),
    ctaDisabled: Color(0xFF1B2838),
    ctaDisabledText: Color(0xFF64748B),
    offlineBackground: Color(0xFF0C2E24),
    offlineBorder: Color(0xB310D589),
    offlineForeground: Color(0xFF25E69C),
    chipActive: Color(0xFF22A2F2),
    chipActiveText: Color(0xFFFFFFFF),
    chipInactive: Color(0xFF1D273B),
    chipInactiveBorder: Color(0xFF2A3750),
    chipInactiveText: Color(0xFF94A3B8),
    bloatText: Color(0xFFF26464),
    bloatBadgeBackground: Color(0xFF351923),
    bloatBadgeBorder: Color(0x8CF26464),
    bloatBadgeText: Color(0xFFFF8585),
    textPrimary: Color(0xFFF8FAFC),
    textSecondary: Color(0xFF94A3B8),
    heroOverline: Color(0xFF86A8BE),
    sheetSurface: Color(0xFF121A2A),
    sheetBorder: Color(0xFF25324A),
    dragHandle: Color(0xFF334155),
    viewerBackground: Color(0xFF05080E),
    viewerForeground: Color(0xFFF8FAFC),
    viewerScrim: Color(0xB305080E),
    viewerMuted: Color(0xB3F8FAFC),
  );

  static const AeroShrinkPalette daylight = AeroShrinkPalette(
    brightness: Brightness.light,
    scaffold: Color(0xFFF4F7FA),
    scaffoldGlow: Color(0xFFF4F7FA),
    card: Color(0xFFFFFFFF),
    cardBorder: Color(0xFFE2E8F0),
    cardShadow: Color(0x0A000000),
    cardSelected: Color(0xFFF0F8FF),
    cardSelectedBorder: Color(0xFF0284C7),
    cardSelectedBorderWidth: 1.5,
    heroGradientStart: Color(0xFFE6F7F2),
    heroGradientEnd: Color(0xFFEDF8FC),
    heroBorder: Color(0xFF86DFC6),
    heroMetric: Color(0xFF059669),
    emeraldAccent: Color(0xFF059669),
    ctaBackground: Color(0xFF0FB977),
    ctaPressed: Color(0xFF0A9E64),
    ctaForeground: Color(0xFF042419),
    ctaDisabled: Color(0xFFE2E8F0),
    ctaDisabledText: Color(0xFF94A3B8),
    offlineBackground: Color(0xFFECFDF5),
    offlineBorder: Color(0xFF10B981),
    offlineForeground: Color(0xFF047857),
    chipActive: Color(0xFF0284C7),
    chipActiveText: Color(0xFFFFFFFF),
    chipInactive: Color(0xFFE9EFF5),
    chipInactiveBorder: Color(0xFFD5E0EB),
    chipInactiveText: Color(0xFF475569),
    bloatText: Color(0xFFDC2626),
    bloatBadgeBackground: Color(0xFFFEF2F2),
    bloatBadgeBorder: Color(0xFFFCA5A5),
    bloatBadgeText: Color(0xFFDC2626),
    textPrimary: Color(0xFF0F172A),
    textSecondary: Color(0xFF64748B),
    heroOverline: Color(0xFF0F5C6E),
    sheetSurface: Color(0xFFFFFFFF),
    sheetBorder: Color(0xFFE2E8F0),
    dragHandle: Color(0xFFCBD5E1),
    viewerBackground: Color(0xFF05080E),
    viewerForeground: Color(0xFFF8FAFC),
    viewerScrim: Color(0xB305080E),
    viewerMuted: Color(0xB3F8FAFC),
  );

  /// Active palette, or the brightness fallback when a test pumps a bare [MaterialApp].
  static AeroShrinkPalette of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<AeroShrinkPalette>() ??
        (theme.brightness == Brightness.dark ? midnight : daylight);
  }

  @override
  AeroShrinkPalette copyWith({
    Brightness? brightness,
    Color? scaffold,
    Color? scaffoldGlow,
    Color? card,
    Color? cardBorder,
    Color? cardShadow,
    Color? cardSelected,
    Color? cardSelectedBorder,
    double? cardSelectedBorderWidth,
    Color? heroGradientStart,
    Color? heroGradientEnd,
    Color? heroBorder,
    Color? heroMetric,
    Color? emeraldAccent,
    Color? ctaBackground,
    Color? ctaPressed,
    Color? ctaForeground,
    Color? ctaDisabled,
    Color? ctaDisabledText,
    Color? offlineBackground,
    Color? offlineBorder,
    Color? offlineForeground,
    Color? chipActive,
    Color? chipActiveText,
    Color? chipInactive,
    Color? chipInactiveBorder,
    Color? chipInactiveText,
    Color? bloatText,
    Color? bloatBadgeBackground,
    Color? bloatBadgeBorder,
    Color? bloatBadgeText,
    Color? textPrimary,
    Color? textSecondary,
    Color? heroOverline,
    Color? sheetSurface,
    Color? sheetBorder,
    Color? dragHandle,
    Color? viewerBackground,
    Color? viewerForeground,
    Color? viewerScrim,
    Color? viewerMuted,
  }) {
    return AeroShrinkPalette(
      brightness: brightness ?? this.brightness,
      scaffold: scaffold ?? this.scaffold,
      scaffoldGlow: scaffoldGlow ?? this.scaffoldGlow,
      card: card ?? this.card,
      cardBorder: cardBorder ?? this.cardBorder,
      cardShadow: cardShadow ?? this.cardShadow,
      cardSelected: cardSelected ?? this.cardSelected,
      cardSelectedBorder: cardSelectedBorder ?? this.cardSelectedBorder,
      cardSelectedBorderWidth:
          cardSelectedBorderWidth ?? this.cardSelectedBorderWidth,
      heroGradientStart: heroGradientStart ?? this.heroGradientStart,
      heroGradientEnd: heroGradientEnd ?? this.heroGradientEnd,
      heroBorder: heroBorder ?? this.heroBorder,
      heroMetric: heroMetric ?? this.heroMetric,
      emeraldAccent: emeraldAccent ?? this.emeraldAccent,
      ctaBackground: ctaBackground ?? this.ctaBackground,
      ctaPressed: ctaPressed ?? this.ctaPressed,
      ctaForeground: ctaForeground ?? this.ctaForeground,
      ctaDisabled: ctaDisabled ?? this.ctaDisabled,
      ctaDisabledText: ctaDisabledText ?? this.ctaDisabledText,
      offlineBackground: offlineBackground ?? this.offlineBackground,
      offlineBorder: offlineBorder ?? this.offlineBorder,
      offlineForeground: offlineForeground ?? this.offlineForeground,
      chipActive: chipActive ?? this.chipActive,
      chipActiveText: chipActiveText ?? this.chipActiveText,
      chipInactive: chipInactive ?? this.chipInactive,
      chipInactiveBorder: chipInactiveBorder ?? this.chipInactiveBorder,
      chipInactiveText: chipInactiveText ?? this.chipInactiveText,
      bloatText: bloatText ?? this.bloatText,
      bloatBadgeBackground: bloatBadgeBackground ?? this.bloatBadgeBackground,
      bloatBadgeBorder: bloatBadgeBorder ?? this.bloatBadgeBorder,
      bloatBadgeText: bloatBadgeText ?? this.bloatBadgeText,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      heroOverline: heroOverline ?? this.heroOverline,
      sheetSurface: sheetSurface ?? this.sheetSurface,
      sheetBorder: sheetBorder ?? this.sheetBorder,
      dragHandle: dragHandle ?? this.dragHandle,
      viewerBackground: viewerBackground ?? this.viewerBackground,
      viewerForeground: viewerForeground ?? this.viewerForeground,
      viewerScrim: viewerScrim ?? this.viewerScrim,
      viewerMuted: viewerMuted ?? this.viewerMuted,
    );
  }

  @override
  AeroShrinkPalette lerp(ThemeExtension<AeroShrinkPalette>? other, double t) {
    if (other is! AeroShrinkPalette) {
      return this;
    }
    return AeroShrinkPalette(
      brightness: t < 0.5 ? brightness : other.brightness,
      scaffold: Color.lerp(scaffold, other.scaffold, t)!,
      scaffoldGlow: Color.lerp(scaffoldGlow, other.scaffoldGlow, t)!,
      card: Color.lerp(card, other.card, t)!,
      cardBorder: Color.lerp(cardBorder, other.cardBorder, t)!,
      cardShadow: Color.lerp(cardShadow, other.cardShadow, t)!,
      cardSelected: Color.lerp(cardSelected, other.cardSelected, t)!,
      cardSelectedBorder:
          Color.lerp(cardSelectedBorder, other.cardSelectedBorder, t)!,
      cardSelectedBorderWidth: lerpDouble(
        cardSelectedBorderWidth,
        other.cardSelectedBorderWidth,
        t,
      )!,
      heroGradientStart:
          Color.lerp(heroGradientStart, other.heroGradientStart, t)!,
      heroGradientEnd: Color.lerp(heroGradientEnd, other.heroGradientEnd, t)!,
      heroBorder: Color.lerp(heroBorder, other.heroBorder, t)!,
      heroMetric: Color.lerp(heroMetric, other.heroMetric, t)!,
      emeraldAccent: Color.lerp(emeraldAccent, other.emeraldAccent, t)!,
      ctaBackground: Color.lerp(ctaBackground, other.ctaBackground, t)!,
      ctaPressed: Color.lerp(ctaPressed, other.ctaPressed, t)!,
      ctaForeground: Color.lerp(ctaForeground, other.ctaForeground, t)!,
      ctaDisabled: Color.lerp(ctaDisabled, other.ctaDisabled, t)!,
      ctaDisabledText: Color.lerp(ctaDisabledText, other.ctaDisabledText, t)!,
      offlineBackground:
          Color.lerp(offlineBackground, other.offlineBackground, t)!,
      offlineBorder: Color.lerp(offlineBorder, other.offlineBorder, t)!,
      offlineForeground:
          Color.lerp(offlineForeground, other.offlineForeground, t)!,
      chipActive: Color.lerp(chipActive, other.chipActive, t)!,
      chipActiveText: Color.lerp(chipActiveText, other.chipActiveText, t)!,
      chipInactive: Color.lerp(chipInactive, other.chipInactive, t)!,
      chipInactiveBorder:
          Color.lerp(chipInactiveBorder, other.chipInactiveBorder, t)!,
      chipInactiveText:
          Color.lerp(chipInactiveText, other.chipInactiveText, t)!,
      bloatText: Color.lerp(bloatText, other.bloatText, t)!,
      bloatBadgeBackground:
          Color.lerp(bloatBadgeBackground, other.bloatBadgeBackground, t)!,
      bloatBadgeBorder:
          Color.lerp(bloatBadgeBorder, other.bloatBadgeBorder, t)!,
      bloatBadgeText: Color.lerp(bloatBadgeText, other.bloatBadgeText, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      heroOverline: Color.lerp(heroOverline, other.heroOverline, t)!,
      sheetSurface: Color.lerp(sheetSurface, other.sheetSurface, t)!,
      sheetBorder: Color.lerp(sheetBorder, other.sheetBorder, t)!,
      dragHandle: Color.lerp(dragHandle, other.dragHandle, t)!,
      viewerBackground:
          Color.lerp(viewerBackground, other.viewerBackground, t)!,
      viewerForeground:
          Color.lerp(viewerForeground, other.viewerForeground, t)!,
      viewerScrim: Color.lerp(viewerScrim, other.viewerScrim, t)!,
      viewerMuted: Color.lerp(viewerMuted, other.viewerMuted, t)!,
    );
  }
}

/// Tabular figures so GB, MB, percents, and scores do not jitter.
TextStyle aeroFigures({
  required Color color,
  required double fontSize,
  FontWeight fontWeight = FontWeight.w700,
  double? height,
}) {
  return TextStyle(
    color: color,
    fontSize: fontSize,
    fontWeight: fontWeight,
    height: height,
    fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
  );
}
