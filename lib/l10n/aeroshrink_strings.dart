import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import 'aeroshrink_l10n_data.g.dart';
import 'aeroshrink_locales.dart';

export 'aeroshrink_l10n_data.g.dart';

/// English Material strings for every app locale.
/// Keeps the APK free of `flutter_localizations`.
class FallbackMaterialLocalizationsDelegate
    extends LocalizationsDelegate<MaterialLocalizations> {
  const FallbackMaterialLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<MaterialLocalizations> load(Locale locale) =>
      DefaultMaterialLocalizations.delegate.load(const Locale('en'));

  @override
  bool shouldReload(
    covariant LocalizationsDelegate<MaterialLocalizations> old,
  ) =>
      false;
}

/// English Cupertino strings for every app locale.
class FallbackCupertinoLocalizationsDelegate
    extends LocalizationsDelegate<CupertinoLocalizations> {
  const FallbackCupertinoLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<CupertinoLocalizations> load(Locale locale) =>
      DefaultCupertinoLocalizations.delegate.load(const Locale('en'));

  @override
  bool shouldReload(
    covariant LocalizationsDelegate<CupertinoLocalizations> old,
  ) =>
      false;
}

/// App localization delegates used by [MaterialApp] and widget tests.
List<LocalizationsDelegate<dynamic>> get aeroshrinkLocalizationDelegates =>
    const [
      AeroShrinkStringsDelegate(),
      FallbackMaterialLocalizationsDelegate(),
      FallbackCupertinoLocalizationsDelegate(),
    ];

class AeroShrinkStringsDelegate
    extends LocalizationsDelegate<AeroShrinkStrings> {
  const AeroShrinkStringsDelegate();

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<AeroShrinkStrings> load(Locale locale) async {
    return AeroShrinkStrings(AeroShrinkLocales.resolve(locale));
  }

  @override
  bool shouldReload(covariant LocalizationsDelegate<AeroShrinkStrings> old) =>
      false;
}
