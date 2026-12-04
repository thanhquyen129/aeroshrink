import 'dart:math' as math;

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
}

class CloudSavingsCalculator {
  /// Approximate published consumer tiers (offline constants — not live prices).
  static const double iCloud50GbUsdPerYear = 11.88; // ~0.99*12
  static const double iCloud200GbUsdPerYear = 35.88; // ~2.99*12
  static const double googleOne100GbUsdPerYear = 19.99;
  static const double googleOne200GbUsdPerYear = 29.99;
  static const double usdToVnd = 25000.0;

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
}
