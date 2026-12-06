import 'dart:math' as math;

import '../../l10n/aeroshrink_strings.dart';

/// 100% offline Cloud Bill Killer math (iCloud / Google One public tier estimates).
class CloudSavingsEstimate {
  const CloudSavingsEstimate({
    required this.bytesSaved,
    required this.annualUsdLow,
    required this.annualUsdHigh,
    required this.annualVndLow,
    required this.annualVndHigh,
  });

  final int bytesSaved;
  final double annualUsdLow;
  final double annualUsdHigh;
  final int annualVndLow;
  final int annualVndHigh;

  /// True when savings are large enough to show a meaningful bill estimate.
  bool get isMaterial =>
      bytesSaved >= CloudSavingsCalculator.materialSavingsMinBytes &&
      annualUsdHigh >= CloudSavingsCalculator.materialUsdFloor;
}

class CloudSavingsCalculator {
  /// Approximate published consumer tiers (offline constants — not live prices).
  static const double iCloud50GbUsdPerYear = 11.88; // ~0.99*12
  static const double iCloud200GbUsdPerYear = 35.88; // ~2.99*12
  static const double googleOne100GbUsdPerYear = 19.99;
  static const double googleOne200GbUsdPerYear = 29.99;
  static const double usdToVnd = 25000.0;

  /// Below this footprint, hide `$0–$0`-style USD noise on the completion card.
  static const int materialSavingsMinBytes = 50 * 1024 * 1024;

  /// Rounded USD high must clear this floor to show a dollar range.
  static const double materialUsdFloor = 0.01;

  CloudSavingsEstimate estimate(int bytesSaved) {
    final saved = math.max(bytesSaved, 0);
    if (saved <= 0) {
      return const CloudSavingsEstimate(
        bytesSaved: 0,
        annualUsdLow: 0,
        annualUsdHigh: 0,
        annualVndLow: 0,
        annualVndHigh: 0,
      );
    }

    final savedGb = saved / (1024.0 * 1024.0 * 1024.0);

    // Low = cheapest $/GB among common tiers; High = priciest small-tier $/GB.
    final lowPerGb = math.min(
      iCloud200GbUsdPerYear / 200.0,
      googleOne200GbUsdPerYear / 200.0,
    );
    final highPerGb = math.max(
      iCloud50GbUsdPerYear / 50.0,
      googleOne100GbUsdPerYear / 100.0,
    );

    final usdLow = savedGb * lowPerGb;
    final usdHigh = savedGb * highPerGb;
    return CloudSavingsEstimate(
      bytesSaved: saved,
      annualUsdLow: usdLow,
      annualUsdHigh: usdHigh,
      annualVndLow: (usdLow * usdToVnd).round(),
      annualVndHigh: (usdHigh * usdToVnd).round(),
    );
  }

  /// Honest completion copy — never prints `~$0–$0` for tiny savings.
  /// Vietnamese receives VND and USD. Every other locale receives USD only.
  static String formatDisplayLine({
    required CloudSavingsEstimate estimate,
    required AeroShrinkStrings strings,
    required String Function(int) formatVnd,
  }) {
    if (estimate.bytesSaved <= 0) return strings.cloudNone;
    if (!estimate.isMaterial) return strings.cloudUnder50;
    final vnd =
        '${formatVnd(estimate.annualVndLow)}–${formatVnd(estimate.annualVndHigh)} VND';
    final usd =
        '${_formatUsd(estimate.annualUsdLow)}–${_formatUsd(estimate.annualUsdHigh)}';
    return strings.applyAmountTemplate(
      'cloudMaterial',
      strings.cloudMoneyClause(vnd: vnd, usd: usd),
    );
  }

  static String _formatUsd(double value) {
    if (value < 0.01) return '<\$0.01';
    if (value < 1) return '\$${value.toStringAsFixed(2)}';
    return '\$${value.toStringAsFixed(0)}';
  }
}
