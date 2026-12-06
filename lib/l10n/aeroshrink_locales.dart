import 'package:flutter/widgets.dart';

import 'aeroshrink_l10n_data.g.dart';

/// Maps a device locale onto one of the 18 shipped language tags.
class AeroShrinkLocales {
  const AeroShrinkLocales._();

  static const List<Locale> supported = <Locale>[
    Locale('vi'),
    Locale('en'),
    Locale('es'),
    Locale('pt'),
    Locale('fr'),
    Locale('de'),
    Locale('it'),
    Locale('ru'),
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
    Locale('ja'),
    Locale('ko'),
    Locale('ar'),
    Locale('hi'),
    Locale('id'),
    Locale('th'),
    Locale('tr'),
    Locale('pl'),
  ];

  static Locale toFlutter(String tag) {
    switch (tag) {
      case 'zh-Hans':
        return const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans');
      case 'zh-Hant':
        return const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant');
      default:
        return Locale(tag);
    }
  }

  /// `zh` + script Hant, or region TW/HK/MO, resolves to Traditional Chinese.
  /// Any other `zh` resolves to Simplified Chinese. `pt*` resolves to `pt`.
  /// Unsupported languages resolve to English.
  static String resolve(Locale locale) {
    final language = locale.languageCode.toLowerCase();
    if (language == 'zh') {
      final script = locale.scriptCode?.toLowerCase();
      final region = locale.countryCode?.toUpperCase();
      if (script == 'hant' ||
          region == 'TW' ||
          region == 'HK' ||
          region == 'MO') {
        return 'zh-Hant';
      }
      return 'zh-Hans';
    }
    if (language == 'pt') return 'pt';
    if (language == 'in') return 'id';
    if (AeroShrinkL10nData.orderedTags.contains(language)) return language;
    return 'en';
  }
}
