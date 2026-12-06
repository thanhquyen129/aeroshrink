import 'package:aeroshrink/features/cloud_bill/cloud_savings_calculator.dart';
import 'package:aeroshrink/l10n/aeroshrink_strings.dart';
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

  test('small savings never format as ~\$0–\$0', () {
    final e = calc.estimate(3 * 1024 * 1024); // 3 MB
    expect(e.isMaterial, isFalse);
    final en = CloudSavingsCalculator.formatDisplayLine(
      estimate: e,
      strings: const AeroShrinkStrings('en'),
      formatVnd: (v) => '$v',
    );
    final vi = CloudSavingsCalculator.formatDisplayLine(
      estimate: e,
      strings: const AeroShrinkStrings('vi'),
      formatVnd: (v) => '$v',
    );
    expect(en.contains('\$0–\$0'), isFalse);
    expect(en.contains('0–\$0'), isFalse);
    expect(en.toLowerCase(), contains('under'));
    expect(en.contains('0.01'), isTrue);
    expect(vi.contains('\$0–\$0'), isFalse);
    expect(vi.contains('0.01'), isTrue);
  });

  test('material savings include USD range without zero-zero noise', () {
    final e = calc.estimate(200 * 1024 * 1024); // 200 MB
    expect(e.isMaterial, isTrue);
    final line = CloudSavingsCalculator.formatDisplayLine(
      estimate: e,
      strings: const AeroShrinkStrings('en'),
      formatVnd: (v) => '${v}V',
    );
    expect(line.contains('\$0–\$0'), isFalse);
    expect(line.toLowerCase(), contains('saves'));
    expect(line.contains('VND'), isFalse);

    final vi = CloudSavingsCalculator.formatDisplayLine(
      estimate: e,
      strings: const AeroShrinkStrings('vi'),
      formatVnd: (v) => '${v}V',
    );
    expect(vi.contains('VND'), isTrue);
    expect(vi.contains('\$'), isTrue);
  });
}
