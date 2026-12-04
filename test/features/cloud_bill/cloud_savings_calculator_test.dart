import 'package:aeroshrink/features/cloud_bill/cloud_savings_calculator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final calc = CloudSavingsCalculator();

  test('zero bytes yields zero savings', () {
    final e = calc.estimate(0);
    expect(e.annualUsdLow, 0);
    expect(e.annualUsdHigh, 0);
    expect(e.annualVndLow, 0);
  });

  test('14.8 GB yields positive USD and VND ranges', () {
    final bytes = (14.8 * 1024 * 1024 * 1024).round();
    final e = calc.estimate(bytes);
    expect(e.annualUsdLow, greaterThan(0));
    expect(e.annualUsdHigh, greaterThan(e.annualUsdLow));
    expect(e.annualVndHigh, greaterThan(e.annualVndLow));
  });
}
