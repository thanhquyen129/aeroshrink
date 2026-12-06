package com.tbapp.aeroshrink.locale

import android.content.Context
import android.content.res.Configuration
import android.os.LocaleList
import java.util.Locale

/**
 * Applies the in-app language override without AppCompat.
 * EXIF and media timestamps must keep using [Locale.US] at the call site.
 */
object AppLocaleContextWrapper {
    const val PREFS_NAME = "aeroshrink_locale"
    const val KEY_OVERRIDE = "app_locale_override"
    const val KEY_RADAR_VIEW = "radar_view_mode"
    const val SYSTEM = "system"

    fun wrap(base: Context): Context {
        val override = base.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getString(KEY_OVERRIDE, SYSTEM)
            ?.trim()
            .orEmpty()
        if (override.isEmpty() || override == SYSTEM) return base
        val locale = localeForTag(override) ?: return base
        val config = Configuration(base.resources.configuration)
        config.setLocale(locale)
        config.setLocales(LocaleList(locale))
        config.setLayoutDirection(locale)
        return base.createConfigurationContext(config)
    }

    fun localeForTag(tag: String): Locale? {
        return when (tag) {
            "zh-Hans" -> Locale.forLanguageTag("zh-CN")
            "zh-Hant" -> Locale.forLanguageTag("zh-TW")
            "pt" -> Locale.forLanguageTag("pt-BR")
            "id", "in" -> Locale.forLanguageTag("id")
            "vi", "en", "es", "fr", "de", "it", "ru", "ja", "ko", "ar", "hi", "th", "tr", "pl" ->
                Locale.forLanguageTag(tag)
            else -> null
        }
    }
}
