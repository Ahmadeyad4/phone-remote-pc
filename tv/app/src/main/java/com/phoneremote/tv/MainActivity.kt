package com.phoneremote.tv

import android.Manifest
import android.app.Activity
import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.net.Uri
import android.provider.Settings
import android.view.Gravity
import android.view.View
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import java.net.Inet4Address
import java.net.NetworkInterface

class MainActivity : Activity() {
    private lateinit var status: TextView
    private lateinit var ipView: TextView
    private lateinit var updBtn: Button
    private lateinit var updMsg: TextView
    private lateinit var helpView: TextView
    private var newVersion: String? = null
    private var busy = false
    private val handler = Handler(Looper.getMainLooper())
    private val tick = object : Runnable {
        override fun run() {
            refresh()
            handler.postDelayed(this, 1500)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val dp = resources.displayMetrics.density

        fun label(text: String, size: Float, color: Int = Color.WHITE, bold: Boolean = false): TextView {
            val t = TextView(this)
            t.text = text
            t.textSize = size
            t.setTextColor(color)
            t.gravity = Gravity.CENTER
            if (bold) t.setTypeface(t.typeface, android.graphics.Typeface.BOLD)
            t.setPadding(0, (8 * dp).toInt(), 0, (8 * dp).toInt())
            return t
        }

        val root = LinearLayout(this)
        root.orientation = LinearLayout.VERTICAL
        root.gravity = Gravity.CENTER
        root.setBackgroundColor(Color.parseColor("#14171C"))
        root.setPadding((48 * dp).toInt(), (24 * dp).toInt(), (48 * dp).toInt(), (24 * dp).toInt())

        root.addView(label("ريموت التلفزيون", 32f, Color.WHITE, true))
        root.addView(label("كود الاقتران (اكتبه في التطبيق على الهاتف أول مرة)", 18f, Color.LTGRAY))
        root.addView(label(Prefs.pin(this), 60f, Color.parseColor("#4CC38A"), true))
        ipView = label("", 18f, Color.LTGRAY)
        root.addView(ipView)
        status = label("", 22f)
        root.addView(status)

        val autoBtn = Button(this)
        autoBtn.text = "تفعيل الخدمة تلقائياً"
        autoBtn.setOnClickListener { autoEnable(true) }
        root.addView(autoBtn)

        val btn = Button(this)
        btn.text = "فتح إعدادات إمكانية الوصول"
        btn.setOnClickListener {
            if (!openAccessibilitySettings()) showHelp("هذا التلفزيون لا يعرض شاشة إمكانية الوصول.")
        }
        root.addView(btn)

        helpView = label("", 15f, Color.parseColor("#F2C14E"))
        helpView.visibility = View.GONE
        helpView.textDirection = View.TEXT_DIRECTION_LTR
        helpView.gravity = Gravity.START
        root.addView(helpView)

        updBtn = Button(this)
        updBtn.text = "فحص التحديثات"
        updBtn.setOnClickListener { onUpdateClick() }
        root.addView(updBtn)
        updMsg = label("", 16f, Color.LTGRAY)
        root.addView(updMsg)

        root.addView(label("الإصدار " + curVersion(), 14f, Color.GRAY))

        val scroll = ScrollView(this)
        scroll.isFillViewport = true
        scroll.setBackgroundColor(Color.parseColor("#14171C"))
        scroll.addView(root)
        setContentView(scroll)
        btn.requestFocus()
        checkUpdate(false)
    }

    // ---------------- تفعيل خدمة إمكانية الوصول ----------------

    private val svc by lazy { ComponentName(this, RemoteService::class.java) }

    private fun canWriteSecure(): Boolean =
        checkSelfPermission(Manifest.permission.WRITE_SECURE_SETTINGS) == PackageManager.PERMISSION_GRANTED

    private fun enabledList(): List<String> =
        (Settings.Secure.getString(contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES) ?: "")
            .split(':').filter { it.isNotBlank() }

    private fun isEnabledInSettings(): Boolean {
        val full = svc.flattenToString()
        val short = svc.flattenToShortString()
        return enabledList().any { it.equals(full, true) || it.equals(short, true) }
    }

    /** يفعّل الخدمة مباشرة بدون المرور بشاشة إمكانية الوصول (يحتاج إذن WRITE_SECURE_SETTINGS) */
    private fun autoEnable(manual: Boolean): Boolean {
        if (isEnabledInSettings()) return true
        if (!canWriteSecure()) {
            if (manual) showHelp("لازم تمنح التطبيق الإذن مرة واحدة من الكمبيوتر:")
            return false
        }
        return try {
            val list = enabledList().toMutableList()
            list.add(svc.flattenToString())
            Settings.Secure.putString(
                contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES, list.joinToString(":")
            )
            Settings.Secure.putInt(contentResolver, Settings.Secure.ACCESSIBILITY_ENABLED, 1)
            helpView.visibility = View.GONE
            true
        } catch (e: Exception) {
            if (manual) showHelp("تعذّر التفعيل: " + (e.message ?: ""))
            false
        }
    }

    /** يجرّب أكثر من طريقة لفتح إعدادات إمكانية الوصول لأن بعض التلفزيونات لا تدعم الطريقة العادية */
    private fun openAccessibilitySettings(): Boolean {
        val tries = listOf(
            Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS),
            Intent().setClassName("com.android.tv.settings", "com.android.tv.settings.accessibility.AccessibilityActivity"),
            Intent().setClassName("com.android.tv.settings", "com.android.tv.settings.system.AccessibilityActivity"),
            Intent().setClassName("com.android.settings", "com.android.settings.accessibility.AccessibilitySettings"),
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")),
            Intent(Settings.ACTION_SETTINGS)
        )
        for (i in tries) {
            try {
                i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                startActivity(i)
                return true
            } catch (e: Exception) {
            }
        }
        return false
    }

    private fun showHelp(title: String) {
        val adb = "adb connect " + localIp() + ":5555\n" +
            "adb shell pm grant " + packageName + " android.permission.WRITE_SECURE_SETTINGS"
        helpView.text = title + "\n\n" + adb +
            "\n\n(Developer options > USB/Network debugging), then reopen this app."
        helpView.visibility = View.VISIBLE
    }

    private fun curVersion(): String = try {
        packageManager.getPackageInfo(packageName, 0).versionName ?: ""
    } catch (e: Exception) {
        ""
    }

    private fun onUpdateClick() {
        if (busy) return
        if (newVersion != null) doUpdate() else checkUpdate(true)
    }

    private fun checkUpdate(manual: Boolean) {
        if (busy) return
        busy = true
        if (manual) updMsg.text = "جاري الفحص…"
        Thread {
            val v = try {
                Updater.latest()
            } catch (e: Exception) {
                null
            }
            runOnUiThread {
                busy = false
                if (v != null && Updater.isNewer(v, curVersion())) {
                    newVersion = v
                    updBtn.text = "تحديث الآن إلى $v"
                    updMsg.text = "يوجد تحديث جديد"
                    updMsg.setTextColor(Color.parseColor("#4CC38A"))
                    updBtn.requestFocus()
                } else if (manual) {
                    updMsg.setTextColor(Color.LTGRAY)
                    updMsg.text = if (v == null) "تعذّر الفحص، تأكد من الإنترنت" else "أنت على آخر إصدار"
                } else {
                    updMsg.text = ""
                }
            }
        }.start()
    }

    private fun doUpdate() {
        busy = true
        updMsg.setTextColor(Color.LTGRAY)
        updMsg.text = "جاري التنزيل 0%"
        Thread {
            try {
                val apk = Updater.download(this) { p ->
                    runOnUiThread { updMsg.text = "جاري التنزيل $p%" }
                }
                runOnUiThread {
                    busy = false
                    val r = try {
                        Updater.install(this, apk)
                    } catch (e: Exception) {
                        "error: " + e.message
                    }
                    updMsg.text = when {
                        r == "need_permission" ->
                            "اسمح لهذا التطبيق بتثبيت التحديثات، ثم ارجع واضغط «تحديث» مرة ثانية"
                        r.startsWith("error") -> "تعذّر التثبيت: $r"
                        else -> "اضغط «تثبيت» في الشاشة التي ظهرت"
                    }
                }
            } catch (e: Exception) {
                runOnUiThread {
                    busy = false
                    updMsg.setTextColor(Color.parseColor("#E5645B"))
                    updMsg.text = "تعذّر التحديث: " + (e.message ?: "")
                }
            }
        }.start()
    }

    override fun onResume() {
        super.onResume()
        autoEnable(false)
        handler.post(tick)
    }

    override fun onPause() {
        handler.removeCallbacks(tick)
        super.onPause()
    }

    private fun refresh() {
        val on = RemoteService.instance != null
        if (on) {
            status.text = "✔ الخدمة تعمل — افتح التطبيق على الهاتف"
            status.setTextColor(Color.parseColor("#4CC38A"))
        } else if (isEnabledInSettings()) {
            status.text = "… الخدمة مفعّلة وجاري تشغيلها (إذا طالت المدة أعد تشغيل التلفزيون)"
            status.setTextColor(Color.parseColor("#F2C14E"))
        } else {
            status.text = "✖ الخدمة غير مفعّلة. اضغط «تفعيل الخدمة تلقائياً» أو فعّل «Phone Remote» من إمكانية الوصول"
            status.setTextColor(Color.parseColor("#E5645B"))
        }
        ipView.text = "عنوان التلفزيون: " + localIp()
    }

    private fun localIp(): String {
        try {
            val nis = NetworkInterface.getNetworkInterfaces() ?: return "—"
            for (ni in nis) {
                for (a in ni.inetAddresses) {
                    if (!a.isLoopbackAddress && a is Inet4Address) return a.hostAddress ?: "—"
                }
            }
        } catch (e: Exception) {
        }
        return "—"
    }
}
