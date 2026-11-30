package com.phoneremote.tv

import android.content.Context
import java.security.SecureRandom

object Prefs {
    /** كود اقتران ثابت من 6 أرقام يظهر على شاشة التلفزيون */
    fun pin(ctx: Context): String {
        val sp = ctx.applicationContext.getSharedPreferences("pr", Context.MODE_PRIVATE)
        val existing = sp.getString("pin", null)
        if (existing != null) return existing
        val r = SecureRandom()
        val p = (1..6).map { r.nextInt(10) }.joinToString("")
        sp.edit().putString("pin", p).apply()
        return p
    }
}
