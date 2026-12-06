import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/locale_controller.dart';

enum AeroShrinkClockTheme { light, dark }

class ThemeOverrideRecord {
  const ThemeOverrideRecord({required this.mode, required this.expiresAtMs});

  final AeroShrinkClockTheme mode;
  final int expiresAtMs;
}

abstract class ThemePreferenceStore {
  Future<ThemeOverrideRecord?> read();
  Future<void> write(ThemeOverrideRecord? record);
}

class MemoryThemePreferenceStore implements ThemePreferenceStore {
  ThemeOverrideRecord? value;

  @override
  Future<ThemeOverrideRecord?> read() async => value;

  @override
  Future<void> write(ThemeOverrideRecord? record) async {
    value = record;
  }
}

class MethodChannelThemePreferenceStore implements ThemePreferenceStore {
  const MethodChannelThemePreferenceStore();

  @override
  Future<ThemeOverrideRecord?> read() async {
    final raw = await kLocaleChannel.invokeMethod<Object?>('getThemeOverride');
    if (raw is! Map) return null;
    final mode = raw['mode'];
    final expires = raw['expiresAtMs'];
    if (mode != 'light' && mode != 'dark') return null;
    final expiresAtMs = expires is int
        ? expires
        : expires is num
            ? expires.toInt()
            : 0;
    return ThemeOverrideRecord(
      mode: mode == 'dark' ? AeroShrinkClockTheme.dark : AeroShrinkClockTheme.light,
      expiresAtMs: expiresAtMs,
    );
  }

  @override
  Future<void> write(ThemeOverrideRecord? record) async {
    if (record == null) {
      await kLocaleChannel.invokeMethod<void>('setThemeOverride', null);
      return;
    }
    await kLocaleChannel.invokeMethod<void>('setThemeOverride', <String, Object>{
      'mode': record.mode == AeroShrinkClockTheme.dark ? 'dark' : 'light',
      'expiresAtMs': record.expiresAtMs,
    });
  }
}

/// Daylight 06:00–17:59, Midnight 18:00–05:59, local clock.
/// A manual flip lasts until the next 06:00 or 18:00, then the clock wins again.
class AeroShrinkThemeController extends ChangeNotifier with WidgetsBindingObserver {
  AeroShrinkThemeController({
    DateTime Function()? now,
    ThemePreferenceStore? store,
    this.observeLifecycle = true,
  })  : now = now ?? DateTime.now,
        _store = store ?? const MethodChannelThemePreferenceStore();

  final DateTime Function() now;
  final ThemePreferenceStore _store;
  final bool observeLifecycle;

  static const Duration maxOverrideGap = Duration(hours: 13);

  ThemeOverrideRecord? _override;
  Timer? _timer;
  bool _attached = false;
  bool _disposed = false;

  ThemeMode get themeMode => isDark ? ThemeMode.dark : ThemeMode.light;

  bool get isDark {
    final current = now();
    final override = _liveOverride(current);
    if (override != null) return override.mode == AeroShrinkClockTheme.dark;
    return !isDaylight(current);
  }

  IconData get toggleIcon =>
      isDark ? Icons.light_mode_rounded : Icons.dark_mode_rounded;

  String get tooltipKey => isDark ? 'themeToDay' : 'themeToNight';

  bool get hasManualOverride => _liveOverride(now()) != null;

  static bool isDaylight(DateTime time) {
    final start = DateTime(time.year, time.month, time.day, 6);
    final end = DateTime(time.year, time.month, time.day, 18);
    return !time.isBefore(start) && time.isBefore(end);
  }

  /// 00:00–05:59 → 06:00 same day. 06:00–17:59 → 18:00 same day. 18:00–23:59 → 06:00 next day.
  static DateTime nextBoundary(DateTime time) {
    final six = DateTime(time.year, time.month, time.day, 6);
    final eighteen = DateTime(time.year, time.month, time.day, 18);
    if (time.isBefore(six)) return six;
    if (time.isBefore(eighteen)) return eighteen;
    return DateTime(time.year, time.month, time.day + 1, 6);
  }

  static bool overrideStillValid(DateTime current, DateTime expiresAt) {
    final gap = expiresAt.difference(current);
    if (gap > maxOverrideGap) return false;
    return expiresAt.isAfter(current);
  }

  void attach() {
    if (_attached || !observeLifecycle) return;
    WidgetsBinding.instance.addObserver(this);
    _attached = true;
  }

  Future<void> load() async {
    try {
      _override = await _store.read();
    } on PlatformException {
      _override = null;
    } catch (_) {
      _override = null;
    }
    _dropStale(now());
    _armTimer();
    if (!_disposed) notifyListeners();
  }

  /// Returns the snackbar key for the mode now showing.
  String toggle() {
    final current = now();
    final clockDark = !isDaylight(current);
    final targetDark = !isDark;
    if (targetDark == clockDark) {
      _override = null;
      unawaited(_store.write(null));
    } else {
      final boundary = nextBoundary(current);
      _override = ThemeOverrideRecord(
        mode: targetDark ? AeroShrinkClockTheme.dark : AeroShrinkClockTheme.light,
        expiresAtMs: boundary.millisecondsSinceEpoch,
      );
      unawaited(_store.write(_override));
    }
    _armTimer();
    notifyListeners();
    return targetDark ? 'themeSwitchedNight' : 'themeSwitchedDay';
  }

  void reevaluate() {
    _dropStale(now());
    _armTimer();
    if (!_disposed) notifyListeners();
  }

  ThemeOverrideRecord? _liveOverride(DateTime current) {
    final record = _override;
    if (record == null) return null;
    final expires = DateTime.fromMillisecondsSinceEpoch(record.expiresAtMs);
    if (!overrideStillValid(current, expires)) return null;
    return record;
  }

  void _dropStale(DateTime current) {
    final record = _override;
    if (record == null) return;
    final expires = DateTime.fromMillisecondsSinceEpoch(record.expiresAtMs);
    if (overrideStillValid(current, expires)) return;
    _override = null;
    unawaited(_store.write(null));
  }

  void _armTimer() {
    _timer?.cancel();
    if (_disposed) return;
    final current = now();
    var wake = nextBoundary(current);
    final record = _override;
    if (record != null) {
      final expires = DateTime.fromMillisecondsSinceEpoch(record.expiresAtMs);
      if (overrideStillValid(current, expires) && expires.isBefore(wake)) {
        wake = expires;
      }
    }
    var delay = wake.difference(current);
    if (delay <= Duration.zero) delay = const Duration(seconds: 1);
    _timer = Timer(delay, reevaluate);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) reevaluate();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    if (_attached) {
      WidgetsBinding.instance.removeObserver(this);
      _attached = false;
    }
    super.dispose();
  }
}

class AeroShrinkThemeScope extends InheritedNotifier<AeroShrinkThemeController> {
  const AeroShrinkThemeScope({
    required AeroShrinkThemeController controller,
    required super.child,
    super.key,
  }) : super(notifier: controller);

  static AeroShrinkThemeController? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<AeroShrinkThemeScope>()
        ?.notifier;
  }
}
