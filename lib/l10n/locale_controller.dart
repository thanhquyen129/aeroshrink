import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'aeroshrink_l10n_data.g.dart';
import 'aeroshrink_locales.dart';

const String kAppLocaleOverrideKey = 'app_locale_override';
const String kAppLocaleSystem = 'system';
const MethodChannel kLocaleChannel = MethodChannel('com.tbapp.aeroshrink/locale');

abstract class LocaleStore {
  Future<String?> read();
  Future<void> write(String value);
}

class MethodChannelLocaleStore implements LocaleStore {
  const MethodChannelLocaleStore();

  @override
  Future<String?> read() {
    return kLocaleChannel.invokeMethod<String>('getSavedLocale');
  }

  @override
  Future<void> write(String value) async {
    await kLocaleChannel.invokeMethod<void>('setSavedLocale', value);
  }
}

class MemoryLocaleStore implements LocaleStore {
  MemoryLocaleStore([this.value = kAppLocaleSystem]);

  String value;

  @override
  Future<String?> read() async => value;

  @override
  Future<void> write(String next) async {
    value = next;
  }
}

/// In-app language override. `"system"` follows the device locale.
class LocaleController extends ChangeNotifier with WidgetsBindingObserver {
  LocaleController({required LocaleStore store}) : _store = store;

  final LocaleStore _store;
  String _saved = kAppLocaleSystem;
  bool _observing = false;

  String get savedOverride => _saved;

  String get effectiveTag {
    if (_saved != kAppLocaleSystem) return _saved;
    final locales = WidgetsBinding.instance.platformDispatcher.locales;
    final device = locales.isEmpty ? const Locale('en') : locales.first;
    return AeroShrinkLocales.resolve(device);
  }

  void attach() {
    if (_observing) return;
    WidgetsBinding.instance.addObserver(this);
    _observing = true;
  }

  /// Loads the native override before [runApp]. A missing channel must not block startup.
  Future<void> loadSaved() async {
    try {
      final saved = await _store.read().timeout(const Duration(milliseconds: 400));
      _apply(saved);
      notifyListeners();
    } catch (_) {
      _saved = kAppLocaleSystem;
    }
  }

  Future<void> setOverride(String value) async {
    _apply(value);
    notifyListeners();
    try {
      await _store.write(_saved);
    } catch (_) {}
  }

  void _apply(String? raw) {
    final value = (raw ?? kAppLocaleSystem).trim();
    if (value.isEmpty || value == kAppLocaleSystem) {
      _saved = kAppLocaleSystem;
      return;
    }
    if (AeroShrinkL10nData.orderedTags.contains(value)) {
      _saved = value;
      return;
    }
    _saved = kAppLocaleSystem;
  }

  @override
  void didChangeLocales(List<Locale>? locales) {
    if (_saved == kAppLocaleSystem) notifyListeners();
  }

  @override
  void dispose() {
    if (_observing) {
      WidgetsBinding.instance.removeObserver(this);
      _observing = false;
    }
    super.dispose();
  }
}

class LocaleScope extends InheritedNotifier<LocaleController> {
  const LocaleScope({
    required LocaleController controller,
    required super.child,
    super.key,
  }) : super(notifier: controller);

  static LocaleController of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<LocaleScope>();
    assert(scope != null, 'LocaleScope is missing above this context');
    return scope!.notifier!;
  }
}
