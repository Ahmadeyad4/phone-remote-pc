package com.phoneremote.tv

import android.app.Activity
import android.content.Intent
import android.graphics.Color
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.view.Gravity
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import java.net.Inet4Address
import java.net.NetworkInterface

class MainActivity : Activity() {
    private lateinit var status: TextView
    private lateinit var ipView: TextView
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

        val btn = Button(this)
        btn.text = "فتح إعدادات إمكانية الوصول"
        btn.setOnClickListener {
            try {
                startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
            } catch (e: Exception) {
                startActivity(Intent(Settings.ACTION_SETTINGS))
            }
        }
        root.addView(btn)
        val ver = try {
            packageManager.getPackageInfo(packageName, 0).versionName ?: ""
        } catch (e: Exception) {
            ""
        }
        root.addView(label("الإصدار " + ver, 14f, Color.GRAY))
        setContentView(root)
        btn.requestFocus()
    }

    override fun onResume() {
        super.onResume()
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
        } else {
            status.text = "✖ الخدمة غير مفعّلة. فعّل «Phone Remote» من إعدادات إمكانية الوصول"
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
