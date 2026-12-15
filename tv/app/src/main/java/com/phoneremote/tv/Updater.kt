package com.phoneremote.tv

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL

/** تحديث ذاتي: يفحص version.json من GitHub Releases وينزّل PhoneRemoteTV.apk ويثبّته. */
object Updater {
    private val base = "https://github.com/${BuildConfig.REPO}/releases/download/latest/"

    /** أحدث إصدار منشور، أو null إذا تعذّر الفحص. */
    fun latest(): String? {
        val c = URL(base + "version.json").openConnection() as HttpURLConnection
        try {
            c.connectTimeout = 8000
            c.readTimeout = 10000
            c.instanceFollowRedirects = true
            if (c.responseCode != 200) return null
            val body = c.inputStream.bufferedReader().use { it.readText() }
            return JSONObject(body).getString("version")
        } finally {
            c.disconnect()
        }
    }

    /** هل الإصدار a أحدث من b؟ (مثال: 1.2.3.5 مقابل 1.2.3.4) */
    fun isNewer(a: String, b: String): Boolean {
        fun parts(v: String) = v.split(".").map { it.trim().toIntOrNull() ?: 0 }
        val x = parts(a)
        val y = parts(b)
        for (i in 0 until maxOf(x.size, y.size)) {
            val xi = x.getOrElse(i) { 0 }
            val yi = y.getOrElse(i) { 0 }
            if (xi != yi) return xi > yi
        }
        return false
    }

    /** ينزّل الـ APK إلى الكاش ويستدعي onProgress بنسبة 0..100. */
    fun download(activity: Activity, onProgress: (Int) -> Unit): File {
        val out = File(activity.cacheDir, "PhoneRemoteTV-update.apk")
        if (out.exists()) out.delete()
        var c: HttpURLConnection? = null
        try {
            // أحياناً يكون الملف قيد الرفع على GitHub فيرجع 404 لحظياً، فنعيد المحاولة
            for (attempt in 0..2) {
                val cc = URL(base + "PhoneRemoteTV.apk").openConnection() as HttpURLConnection
                cc.connectTimeout = 10000
                cc.readTimeout = 20000
                cc.instanceFollowRedirects = true
                val code = cc.responseCode
                if (code == 200) {
                    c = cc
                    break
                }
                cc.disconnect()
                if (code != 404 || attempt == 2) {
                    throw RuntimeException(
                        if (code == 404) "HTTP 404 (الملف لسا ينرفع، جرّب بعد دقيقة)" else "HTTP $code"
                    )
                }
                Thread.sleep(4000)
            }
            val conn = c ?: throw RuntimeException("HTTP 404")
            val total = conn.contentLengthLong
            var got = 0L
            var last = -1
            conn.inputStream.use { input ->
                out.outputStream().use { output ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        val n = input.read(buf)
                        if (n < 0) break
                        output.write(buf, 0, n)
                        got += n
                        if (total > 0) {
                            val pct = (got * 100 / total).toInt()
                            if (pct != last) {
                                last = pct
                                onProgress(pct)
                            }
                        }
                    }
                }
            }
            if (total > 0 && got != total) throw RuntimeException("التنزيل ناقص")
            return out
        } finally {
            c?.disconnect()
        }
    }

    /** يفتح شاشة التثبيت. يرجع "started" أو "need_permission". */
    fun install(activity: Activity, apk: File): String {
        if (Build.VERSION.SDK_INT >= 26 && !activity.packageManager.canRequestPackageInstalls()) {
            val i = Intent(
                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                Uri.parse("package:" + activity.packageName)
            )
            activity.startActivity(i)
            return "need_permission"
        }
        val uri = FileProvider.getUriForFile(activity, activity.packageName + ".fileprovider", apk)
        val i = Intent(Intent.ACTION_VIEW)
        i.setDataAndType(uri, "application/vnd.android.package-archive")
        i.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        activity.startActivity(i)
        return "started"
    }
}
