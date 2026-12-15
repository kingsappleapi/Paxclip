package me.onj.clipman

import java.util.Locale

/**
 * Interface translation for the Android client.
 *
 * Every client shares ``locales/<language>.json`` packs keyed by the English sentence.
 * Android resolves those sentences through [ANDROID_CATALOGS], a catalog generated from
 * the shared packs by ``tools/build-android-localizations.py``.  Sentences that are
 * assembled at runtime go through [t] / [format], mirroring the wrappers on the other
 * platforms: an English key with no translation falls back to the key itself, and
 * ``{0}``-style placeholders are filled in order.
 *
 * The interface language follows the system language: Simplified Chinese locales resolve
 * to ``zh-CN``, Traditional Chinese and every other locale stay on English.
 */
object Localization {
    /** Thread-safe translation provider; unit tests install a deterministic table. */
    @Volatile
    private var lookup: (String) -> String = ::defaultLookup

    /** Swaps the translation provider; used by the unit tests. */
    fun installLookup(replacement: (String) -> String) {
        lookup = replacement
    }

    /** Restores the production provider after [installLookup]. */
    fun restoreLookup() {
        lookup = ::defaultLookup
    }

    /** Translates one English sentence. Missing entries return the key itself. */
    fun t(key: String): String {
        if (key.isEmpty()) return key
        val translated = lookup(key)
        return translated.ifEmpty { key }
    }

    /** Translates a sentence and substitutes its ``{0}``-style placeholders in order. */
    fun format(key: String, vararg args: Any?): String {
        var result = t(key)
        for ((index, arg) in args.withIndex()) {
            result = result.replace("{${index}}", arg?.toString() ?: "")
        }
        return result
    }

    /** Maps a system locale to the bundled pack code: Simplified Chinese or English. */
    internal fun resolveLanguage(locale: Locale = Locale.getDefault()): String {
        if (!locale.language.equals("zh", ignoreCase = true)) return "en"
        val script = locale.script
        val country = locale.country.uppercase(Locale.ROOT)
        if (script.equals("Hant", ignoreCase = true)) return "en"
        if (script.isEmpty() && (country == "TW" || country == "HK" || country == "MO")) return "en"
        return "zh-CN"
    }

    private fun defaultLookup(key: String): String {
        val language = resolveLanguage()
        if (language == "en") return key
        return ANDROID_CATALOGS[language]?.get(key) ?: key
    }
}