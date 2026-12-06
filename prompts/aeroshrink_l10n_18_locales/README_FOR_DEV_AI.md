# AeroShrink 18-Locale Localization Pack (v1.0.1 / Prompt 07)

Contents:
- `locale_metadata.json`: Metadata for all 18 locales (autonyms, RTL flag, Android qualifier, iOS `.lproj`, Dart tag).
- `l10n_json/<dartTag>.json`: 18 complete JSON dictionaries (177 canonical keys each = 3,186 verified translations).
- `android_res/<values-dir>/strings_share.xml`: Ready-to-copy Android XML resources (Share Sheet + Notifications).
  - Note: Android uses `values-in` for Indonesian (legacy ISO code) alongside optional `values-id` alias if targeting AGP 8+ BCP-47.
- `ios_lproj/<lproj>/InfoPlist.strings`: Localized iOS Photo Library permission prompts.
- `ios_lproj/<lproj>/Localizable.strings`: Localized iOS Share Extension, Handoff Overlay, Bedside Mode & Overnight Notification strings.
- `aeroshrink_translations_18_locales.csv`: Master spreadsheet (UTF-8 BOM) for human PO spot-checking.

Zero placeholders were altered; all 18 locales passed automated key-count & placeholder-parity checks.
