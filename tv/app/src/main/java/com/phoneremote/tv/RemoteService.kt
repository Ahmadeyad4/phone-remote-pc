package com.phoneremote.tv

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.Context
import android.content.Intent
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.graphics.Rect
import android.media.AudioManager
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.DisplayMetrics
import android.view.Gravity
import android.view.KeyEvent
import android.view.View
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import org.java_websocket.WebSocket
import org.java_websocket.handshake.ClientHandshake
import org.java_websocket.server.WebSocketServer
import org.json.JSONObject
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetSocketAddress
import java.security.MessageDigest
import kotlin.concurrent.thread

/** دائرة صغيرة تمثل مؤشر الماوس على شاشة التلفزيون */
class CursorView(ctx: Context, private val r: Float) : View(ctx) {
    private val fill = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.WHITE
        style = Paint.Style.FILL
    }
    private val stroke = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.BLACK
        style = Paint.Style.STROKE
        strokeWidth = r / 5f
    }

    override fun onDraw(canvas: Canvas) {
        canvas.drawCircle(r, r, r * 0.85f, fill)
        canvas.drawCircle(r, r, r * 0.85f, stroke)
    }
}

/** خادم WebSocket على التلفزيون (نفس بروتوكول برنامج الابتوب) */
class RemoteWsServer(
    addr: InetSocketAddress,
    private val pin: String,
    private val svc: RemoteService
) : WebSocketServer(addr) {
    private val ok = java.util.Collections.synchronizedSet(HashSet<WebSocket>())

    override fun onOpen(conn: WebSocket, handshake: ClientHandshake) {
        val k = Uri.parse("http://x" + handshake.resourceDescriptor).getQueryParameter("k") ?: ""
        if (MessageDigest.isEqual(k.toByteArray(), pin.toByteArray())) {
            ok.add(conn)
        } else {
            conn.close(1008, "bad pin")
        }
    }

    override fun onClose(conn: WebSocket, code: Int, reason: String?, remote: Boolean) {
        ok.remove(conn)
    }

    override fun onMessage(conn: WebSocket, message: String) {
        if (ok.contains(conn)) svc.handle(message)
    }

    override fun onError(conn: WebSocket?, ex: Exception?) {}

    override fun onStart() {}
}

class RemoteService : AccessibilityService() {
    companion object {
        @Volatile
        var instance: RemoteService? = null
        const val PORT = 8765
        const val DISCOVERY_PORT = 8766
    }

    private val ui = Handler(Looper.getMainLooper())
    private var server: RemoteWsServer? = null
    private var udp: DatagramSocket? = null
    private var mcLock: WifiManager.MulticastLock? = null

    private var wm: WindowManager? = null
    private var cursor: CursorView? = null
    private var cursorLp: WindowManager.LayoutParams? = null
    private var cursorR = 18f
    private var cx = 960f
    private var cy = 540f
    private var sw = 1920
    private var sh = 1080

    private var dragStart: Pair<Float, Float>? = null
    private var scrollAcc = 0
    private var scrolling = false
    private val hideCursor = Runnable { cursor?.visibility = View.GONE }
    private val audio by lazy { getSystemService(Context.AUDIO_SERVICE) as AudioManager }

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
        setupCursor()
        startServers()
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {}

    override fun onInterrupt() {}

    override fun onDestroy() {
        try { server?.stop(500) } catch (e: Exception) {}
        try { udp?.close() } catch (e: Exception) {}
        try { mcLock?.release() } catch (e: Exception) {}
        try { cursor?.let { wm?.removeView(it) } } catch (e: Exception) {}
        instance = null
        super.onDestroy()
    }

    // ---------------- التشغيل ----------------

    private fun setupCursor() {
        val w = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        wm = w
        val dm = DisplayMetrics()
        @Suppress("DEPRECATION")
        w.defaultDisplay.getRealMetrics(dm)
        sw = dm.widthPixels
        sh = dm.heightPixels
        cx = sw / 2f
        cy = sh / 2f
        cursorR = 10f * dm.density
        val v = CursorView(this, cursorR)
        v.visibility = View.GONE
        val size = (cursorR * 2).toInt()
        val lp = WindowManager.LayoutParams(
            size, size,
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            PixelFormat.TRANSLUCENT
        )
        lp.gravity = Gravity.TOP or Gravity.START
        try {
            w.addView(v, lp)
            cursor = v
            cursorLp = lp
        } catch (e: Exception) {
        }
    }

    private fun deviceName(): String =
        Settings.Global.getString(contentResolver, "device_name") ?: Build.MODEL

    private fun startServers() {
        try {
            val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
            mcLock = wifi.createMulticastLock("phone_remote").apply {
                setReferenceCounted(false)
                acquire()
            }
        } catch (e: Exception) {
        }

        val pin = Prefs.pin(this)
        try {
            val s = RemoteWsServer(InetSocketAddress(PORT), pin, this)
            s.isReuseAddr = true
            s.connectionLostTimeout = 20
            s.start()
            server = s
        } catch (e: Exception) {
        }

        // رد على نداء البحث التلقائي من التطبيق
        thread(isDaemon = true) {
            try {
                val s = DatagramSocket(null as java.net.SocketAddress?)
                s.reuseAddress = true
                s.broadcast = true
                s.bind(InetSocketAddress(DISCOVERY_PORT))
                udp = s
                val buf = ByteArray(256)
                while (!s.isClosed) {
                    val p = DatagramPacket(buf, buf.size)
                    s.receive(p)
                    if (String(p.data, 0, p.length).trim() == "PHONE_REMOTE_DISCOVER") {
                        val reply = JSONObject()
                            .put("name", deviceName())
                            .put("port", PORT)
                            .put("type", "tv")
                            .toString()
                            .toByteArray()
                        s.send(DatagramPacket(reply, reply.size, p.address, p.port))
                    }
                }
            } catch (e: Exception) {
            }
        }
    }

    // ---------------- استقبال الأوامر ----------------

    fun handle(raw: String) {
        val m = try { JSONObject(raw) } catch (e: Exception) { return }
        ui.post {
            try {
                dispatch(m)
            } catch (e: Exception) {
            }
        }
    }

    private fun dispatch(m: JSONObject) {
        when (m.optString("t")) {
            "move" -> moveCursor(m.optDouble("dx").toFloat(), m.optDouble("dy").toFloat())
            "click" -> click(m.optString("b", "left"), m.optInt("n", 1))
            "down" -> {
                if (m.optString("b", "left") == "left") dragStart = Pair(cx, cy)
            }
            "up" -> {
                when (m.optString("b", "left")) {
                    "right" -> performGlobalAction(GLOBAL_ACTION_BACK)
                    "middle" -> performGlobalAction(GLOBAL_ACTION_HOME)
                    else -> release()
                }
            }
            "scroll" -> scroll(m.optInt("dy", 0))
            "text", "tv_text" -> typeText(m.optString("s"))
            "key" -> pcKey(m.optString("k"))
            "combo" -> {
                val arr = m.optJSONArray("mods")
                val mods = ArrayList<String>()
                if (arr != null) {
                    for (i in 0 until arr.length()) mods.add(arr.optString(i))
                }
                combo(mods, m.optString("k"))
            }
            "tv_key" -> tvKey(m.optString("k"))
            "tv_app" -> launch(m.optString("link"))
        }
    }

    // ---------------- المؤشر والنقر ----------------

    private fun showCursor() {
        val v = cursor ?: return
        val lp = cursorLp ?: return
        lp.x = (cx - cursorR).toInt()
        lp.y = (cy - cursorR).toInt()
        v.visibility = View.VISIBLE
        try { wm?.updateViewLayout(v, lp) } catch (e: Exception) {}
        ui.removeCallbacks(hideCursor)
        ui.postDelayed(hideCursor, 6000)
    }

    private fun cursorVisible(): Boolean = cursor?.visibility == View.VISIBLE

    private fun moveCursor(dx: Float, dy: Float) {
        if (dx.isNaN() || dy.isNaN()) return
        cx = (cx + dx * 2f).coerceIn(0f, sw - 1f)
        cy = (cy + dy * 2f).coerceIn(0f, sh - 1f)
        showCursor()
    }

    private fun gesture(x1: Float, y1: Float, x2: Float, y2: Float, dur: Long, done: (() -> Unit)? = null) {
        val p = Path()
        p.moveTo(x1, y1)
        if (x1 != x2 || y1 != y2) p.lineTo(x2, y2)
        val g = GestureDescription.Builder()
            .addStroke(GestureDescription.StrokeDescription(p, 0, dur))
            .build()
        val cb = object : GestureResultCallback() {
            override fun onCompleted(gestureDescription: GestureDescription?) {
                done?.invoke()
            }

            override fun onCancelled(gestureDescription: GestureDescription?) {
                done?.invoke()
            }
        }
        dispatchGesture(g, cb, null)
    }

    private fun hasClick(n: AccessibilityNodeInfo): Boolean {
        if (!n.isEnabled || !n.isVisibleToUser) return false
        if (n.isClickable) return true
        return n.actionList.any { it.id == AccessibilityNodeInfo.ACTION_CLICK }
    }

    /** أصغر عنصر قابل للنقر يحتوي النقطة (x,y) */
    private fun findClickable(root: AccessibilityNodeInfo, x: Int, y: Int): AccessibilityNodeInfo? {
        var best: AccessibilityNodeInfo? = null
        var bestArea = Long.MAX_VALUE
        var count = 0
        val rect = Rect()
        fun walk(n: AccessibilityNodeInfo, depth: Int) {
            if (depth > 80 || count > 4000) return
            count++
            n.getBoundsInScreen(rect)
            if (rect.contains(x, y) && hasClick(n)) {
                val area = rect.width().toLong() * rect.height().toLong()
                if (area <= bestArea) {
                    best = n
                    bestArea = area
                }
            }
            for (i in 0 until n.childCount) {
                val c = n.getChild(i) ?: continue
                walk(c, depth + 1)
            }
        }
        try { walk(root, 0) } catch (e: Exception) {}
        return best
    }

    /** يجرّب النقر على العنصر ثم آباءه */
    private fun performClick(n: AccessibilityNodeInfo?): Boolean {
        var cur = n
        var i = 0
        while (cur != null && i < 8) {
            if (cur.performAction(AccessibilityNodeInfo.ACTION_CLICK)) return true
            cur = cur.parent
            i++
        }
        return false
    }

    private fun allRoots(): List<AccessibilityNodeInfo> {
        val list = ArrayList<AccessibilityNodeInfo>()
        try {
            val ws = windows
            if (ws != null) {
                for (w in ws.sortedByDescending { it.layer }) {
                    val r = w.root
                    if (r != null) list.add(r)
                }
            }
        } catch (e: Exception) {}
        if (list.isEmpty()) {
            val r = rootInActiveWindow
            if (r != null) list.add(r)
        }
        return list
    }

    private fun tap() {
        val x = cx.toInt()
        val y = cy.toInt()
        for (root in allRoots()) {
            val n = findClickable(root, x, y)
            if (n != null && performClick(n)) return
        }
        gesture(cx, cy, cx, cy, 50)
    }

    private fun click(b: String, n: Int) {
        when (b) {
            "right" -> performGlobalAction(GLOBAL_ACTION_BACK)
            "middle" -> performGlobalAction(GLOBAL_ACTION_HOME)
            else -> {
                showCursor()
                tap()
                if (n >= 2) ui.postDelayed({ tap() }, 120)
            }
        }
    }

    private fun release() {
        val s = dragStart ?: return
        dragStart = null
        val dist = Math.hypot((cx - s.first).toDouble(), (cy - s.second).toDouble())
        if (dist < 25) tap() else gesture(s.first, s.second, cx, cy, 350)
    }

    private fun scroll(dy: Int) {
        scrollAcc += dy
        if (!scrolling) flushScroll()
    }

    private fun flushScroll() {
        if (scrollAcc == 0) {
            scrolling = false
            return
        }
        val amount = scrollAcc.coerceIn(-10, 10)
        scrollAcc -= amount
        scrolling = true
        val y2 = (cy + amount * 60f).coerceIn(10f, sh - 10f)
        gesture(cx, cy, cx, y2, 180) { flushScroll() }
    }

    // ---------------- التنقل بالأسهم ----------------

    private fun focusedNode(): AccessibilityNodeInfo? {
        val root = rootInActiveWindow ?: return null
        return root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
            ?: root.findFocus(AccessibilityNodeInfo.FOCUS_ACCESSIBILITY)
    }

    private fun dpad(k: String) {
        ui.removeCallbacks(hideCursor)
        cursor?.visibility = View.GONE
        if (Build.VERSION.SDK_INT >= 33) {
            val a = when (k) {
                "UP" -> GLOBAL_ACTION_DPAD_UP
                "DOWN" -> GLOBAL_ACTION_DPAD_DOWN
                "LEFT" -> GLOBAL_ACTION_DPAD_LEFT
                else -> GLOBAL_ACTION_DPAD_RIGHT
            }
            if (performGlobalAction(a)) return
        }
        val dir = when (k) {
            "UP" -> View.FOCUS_UP
            "DOWN" -> View.FOCUS_DOWN
            "LEFT" -> View.FOCUS_LEFT
            else -> View.FOCUS_RIGHT
        }
        val cur = focusedNode()
        if (cur != null) {
            val next = cur.focusSearch(dir)
            if (next != null) next.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
        } else {
            firstFocusable()?.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
        }
    }

    private fun firstFocusable(): AccessibilityNodeInfo? {
        val root = rootInActiveWindow ?: return null
        var found: AccessibilityNodeInfo? = null
        var count = 0
        fun walk(n: AccessibilityNodeInfo, depth: Int) {
            if (found != null || depth > 80 || count > 4000) return
            count++
            if (n.isFocusable && n.isEnabled && n.isVisibleToUser) {
                found = n
                return
            }
            for (i in 0 until n.childCount) {
                val c = n.getChild(i) ?: continue
                walk(c, depth + 1)
            }
        }
        try { walk(root, 0) } catch (e: Exception) {}
        return found
    }

    private fun select(ime: Boolean) {
        if (cursorVisible()) {
            tap()
            return
        }
        val input = focusedNode()
        if (ime && Build.VERSION.SDK_INT >= 30 && input != null && input.isEditable) {
            if (input.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_IME_ENTER.id)) return
        }
        if (Build.VERSION.SDK_INT >= 33 && performGlobalAction(GLOBAL_ACTION_DPAD_CENTER)) return
        if (performClick(input)) return
    }

    // ---------------- الكتابة ----------------

    private fun inputNode(): AccessibilityNodeInfo? =
        rootInActiveWindow?.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)

    private fun currentText(n: AccessibilityNodeInfo): String {
        if (Build.VERSION.SDK_INT >= 26 && n.isShowingHintText) return ""
        return n.text?.toString() ?: ""
    }

    private fun setText(n: AccessibilityNodeInfo, t: String) {
        val b = Bundle()
        b.putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, t)
        n.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, b)
    }

    private fun typeText(s: String) {
        val n = inputNode() ?: return
        setText(n, currentText(n) + s)
    }

    private fun backspace() {
        val n = inputNode() ?: return
        val cur = currentText(n)
        if (cur.isNotEmpty()) setText(n, cur.dropLast(1))
    }

    // ---------------- المفاتيح ----------------

    private fun pcKey(k: String) {
        when (k) {
            "up", "down", "left", "right" -> dpad(k.uppercase())
            "enter" -> select(true)
            "backspace" -> backspace()
            "esc" -> performGlobalAction(GLOBAL_ACTION_BACK)
            "win" -> performGlobalAction(GLOBAL_ACTION_HOME)
            "tab" -> dpad("RIGHT")
            "volup" -> tvKey("VOLUP")
            "voldown" -> tvKey("VOLDOWN")
            "mute" -> tvKey("MUTE")
        }
    }

    private fun media(code: Int) {
        audio.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, code))
        audio.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_UP, code))
    }

    private fun tvKey(k: String) {
        when (k) {
            "UP", "DOWN", "LEFT", "RIGHT" -> dpad(k)
            "OK" -> select(false)
            "ENTER" -> select(true)
            "BACK" -> performGlobalAction(GLOBAL_ACTION_BACK)
            "HOME" -> performGlobalAction(GLOBAL_ACTION_HOME)
            "MENU" -> performGlobalAction(GLOBAL_ACTION_RECENTS)
            "POWER" -> performGlobalAction(GLOBAL_ACTION_POWER_DIALOG)
            "VOLUP" -> audio.adjustStreamVolume(AudioManager.STREAM_MUSIC, AudioManager.ADJUST_RAISE, AudioManager.FLAG_SHOW_UI)
            "VOLDOWN" -> audio.adjustStreamVolume(AudioManager.STREAM_MUSIC, AudioManager.ADJUST_LOWER, AudioManager.FLAG_SHOW_UI)
            "MUTE" -> audio.adjustStreamVolume(AudioManager.STREAM_MUSIC, AudioManager.ADJUST_TOGGLE_MUTE, AudioManager.FLAG_SHOW_UI)
            "PLAY" -> media(KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE)
            "NEXT" -> media(KeyEvent.KEYCODE_MEDIA_NEXT)
            "PREV" -> media(KeyEvent.KEYCODE_MEDIA_PREVIOUS)
            "DEL" -> backspace()
        }
    }

    private fun combo(mods: List<String>, k: String) {
        if (mods.contains("alt") && k == "tab") {
            performGlobalAction(GLOBAL_ACTION_RECENTS)
        } else if (mods.contains("ctrl") && k == "c") {
            inputNode()?.performAction(AccessibilityNodeInfo.ACTION_COPY)
        } else if (mods.contains("ctrl") && k == "v") {
            inputNode()?.performAction(AccessibilityNodeInfo.ACTION_PASTE)
        }
    }

    // ---------------- فتح التطبيقات ----------------

    private fun launch(link: String) {
        val pkgs = when {
            link.contains("youtube") -> listOf("com.google.android.youtube.tv", "com.google.android.youtube")
            link.contains("netflix") -> listOf("com.netflix.ninja", "com.netflix.mediaclient")
            else -> emptyList()
        }
        for (p in pkgs) {
            val i = packageManager.getLaunchIntentForPackage(p)
            if (i != null) {
                i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                try { startActivity(i) } catch (e: Exception) {}
                return
            }
        }
        try {
            val v = Intent(Intent.ACTION_VIEW, Uri.parse(link))
            v.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(v)
        } catch (e: Exception) {
        }
    }
}
