package me.onj.clipman

import java.util.Locale
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Test

class LocalizationTest {
    @After
    fun tearDown() {
        Localization.restoreLookup()
        Locale.setDefault(Locale.US)
    }

    @Test
    fun simplifiedChineseLocalesResolveToZhCn() {
        assertEquals("zh-CN", Localization.resolveLanguage(Locale.forLanguageTag("zh-CN")))
        assertEquals("zh-CN", Localization.resolveLanguage(Locale.forLanguageTag("zh-Hans-CN")))
        assertEquals("zh-CN", Localization.resolveLanguage(Locale.forLanguageTag("zh-SG")))
    }

    @Test
    fun traditionalChineseAndOtherLocalesStayOnEnglish() {
        assertEquals("en", Localization.resolveLanguage(Locale.forLanguageTag("zh-TW")))
        assertEquals("en", Localization.resolveLanguage(Locale.forLanguageTag("zh-HK")))
        assertEquals("en", Localization.resolveLanguage(Locale.forLanguageTag("zh-MO")))
        assertEquals("en", Localization.resolveLanguage(Locale.forLanguageTag("zh-Hant-TW")))
        assertEquals("en", Localization.resolveLanguage(Locale.US))
        assertEquals("en", Localization.resolveLanguage(Locale.forLanguageTag("ja-JP")))
    }

    @Test
    fun missingTranslationsFallBackToTheEnglishKey() {
        Localization.installLookup { key -> if (key == "Known") "已知" else "" }
        assertEquals("已知", Localization.t("Known"))
        assertEquals("Unknown", Localization.t("Unknown"))
    }

    @Test
    fun formatSubstitutesPositionalPlaceholders() {
        Localization.installLookup { key ->
            when (key) {
                "{0} of {1}" -> "第 {0} 个，共 {1} 个"
                "{0}: {1}" -> "{0}：{1}"
                else -> key
            }
        }
        assertEquals("第 2 个，共 8 个", Localization.format("{0} of {1}", 2, 8))
        assertEquals("保存失败：磁盘已满", Localization.format("{0}: {1}", "保存失败", "磁盘已满"))
    }

    @Test
    fun generatedCatalogServesChineseForSimplifiedChineseSystemLocale() {
        Localization.restoreLookup()
        Locale.setDefault(Locale.SIMPLIFIED_CHINESE)
        assertEquals("取消", Localization.t("Cancel"))
        assertNotEquals("Cancel", Localization.t("Cancel"))
        assertEquals("第 2 个，共 8 个", Localization.format("{0} of {1}", 2, 8))
    }

    @Test
    fun generatedCatalogFallsBackToEnglishForOtherSystemLocales() {
        Localization.restoreLookup()
        Locale.setDefault(Locale.US)
        assertEquals("Cancel", Localization.t("Cancel"))
    }
}