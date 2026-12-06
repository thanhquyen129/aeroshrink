package com.tbapp.aeroshrink.locale

import android.content.Context
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class AppLocaleContextWrapperTest {

    @Test
    fun systemOverrideLeavesTheBaseContext() {
        val context = RuntimeEnvironment.getApplication() as Context
        context.getSharedPreferences(AppLocaleContextWrapper.PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(AppLocaleContextWrapper.KEY_OVERRIDE, AppLocaleContextWrapper.SYSTEM)
            .commit()
        val wrapped = AppLocaleContextWrapper.wrap(context)
        assertEquals(context, wrapped)
    }

    @Test
    fun vietnameseOverrideResolvesShareCopy() {
        val context = RuntimeEnvironment.getApplication() as Context
        context.getSharedPreferences(AppLocaleContextWrapper.PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(AppLocaleContextWrapper.KEY_OVERRIDE, "vi")
            .commit()
        val wrapped = AppLocaleContextWrapper.wrap(context)
        assertEquals("vi", wrapped.resources.configuration.locales[0].language)
        assertEquals("Chia sẻ", wrapped.getString(com.tbapp.aeroshrink.R.string.share_action_share))
    }

    @Test
    fun chineseAndPortugueseMapOntoResourceQualifiers() {
        assertEquals("zh", AppLocaleContextWrapper.localeForTag("zh-Hans")!!.language)
        assertEquals("CN", AppLocaleContextWrapper.localeForTag("zh-Hans")!!.country)
        assertEquals("TW", AppLocaleContextWrapper.localeForTag("zh-Hant")!!.country)
        assertEquals("BR", AppLocaleContextWrapper.localeForTag("pt")!!.country)
        assertEquals("id", AppLocaleContextWrapper.localeForTag("id")!!.language)
    }

    @Test
    fun everyLocaleDirectoryHasTheEnglishStringNames() {
        val res = locateResDir()
        val english = parseNames(File(res, "values/strings_share.xml"))
        assertTrue(english.contains("share_action_share"))
        assertTrue(english.contains("notify_morning_body"))
        val dirs = listOf(
            "values",
            "values-vi",
            "values-es",
            "values-pt-rBR",
            "values-fr",
            "values-de",
            "values-it",
            "values-ru",
            "values-zh-rCN",
            "values-zh-rTW",
            "values-ja",
            "values-ko",
            "values-ar",
            "values-hi",
            "values-in",
            "values-id",
            "values-th",
            "values-tr",
            "values-pl",
        )
        assertEquals(19, dirs.size)
        for (dir in dirs) {
            val file = File(res, "$dir/strings_share.xml")
            assertTrue("missing ${file.path}", file.isFile)
            val names = parseNames(file)
            assertEquals(dir, english, names)
        }
    }

    private fun locateResDir(): File {
        val candidates = listOf(
            File("src/main/res"),
            File("app/src/main/res"),
        )
        return candidates.firstOrNull { File(it, "values/strings_share.xml").isFile }
            ?: error("strings_share.xml not found from ${File(".").absolutePath}")
    }

    private fun parseNames(file: File): Set<String> {
        val document = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(file)
        val nodes = document.getElementsByTagName("string")
        val names = mutableSetOf<String>()
        for (index in 0 until nodes.length) {
            val name = nodes.item(index).attributes.getNamedItem("name").nodeValue
            names.add(name)
        }
        assertTrue(file.path, names.isNotEmpty())
        return names
    }
}
