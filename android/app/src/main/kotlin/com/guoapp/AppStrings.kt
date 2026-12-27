package com.guoapp

import android.content.Context
import android.content.res.Configuration
import androidx.annotation.StringRes
import java.util.Locale

class AppStrings(context: Context) {
    private val app = context.applicationContext
    private val chinese by lazy { localized(Locale.SIMPLIFIED_CHINESE) }
    private val english by lazy { localized(Locale.US) }

    @Volatile
    var useEnglish = false

    private fun localized(locale: Locale) =
        app.createConfigurationContext(Configuration().apply { setLocale(locale) }).resources

    private val resources get() = if (useEnglish) english else chinese

    operator fun get(@StringRes id: Int): String = resources.getString(id)

    fun format(@StringRes id: Int, value: String?): String = resources.getString(id, value)
}
