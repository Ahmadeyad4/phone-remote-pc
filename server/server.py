"""
Phone Remote - الابتوب يعرض نافذة فيها QR وكود، والهاتف يتصل تلقائياً.
المتطلبات:  pip install aiohttp pynput qrcode pillow
"""
import asyncio, json, os, queue, secrets, socket, sys, threading, tkinter as tk
from aiohttp import web, WSMsgType
from pynput.mouse import Controller as Mouse, Button
from pynput.keyboard import Controller as Keyboard, Key

PORT, DISCOVERY_PORT = 8765, 8766
HERE = getattr(sys, "_MEIPASS", os.path.dirname(os.path.abspath(__file__)))
CFG = os.path.join(os.path.expanduser("~"), ".phone_remote.json")


def load_cfg():
    try:
        with open(CFG, encoding="utf-8") as f:
            return json.load(f)
    except Exception:
        return {}


def save_cfg(c):
    with open(CFG, "w", encoding="utf-8") as f:
        json.dump(c, f)


def load_pin():
    """كود اقتران ثابت (يُنشأ مرة واحدة) حتى لا تدخله كل مرة."""
    c = load_cfg()
    if not c.get("pin"):
        c["pin"] = "".join(secrets.choice("0123456789") for _ in range(6))
        save_cfg(c)
    return c["pin"]


PIN = load_pin()
clients = 0
mouse, keyboard = Mouse(), Keyboard()
BUTTONS = {"left": Button.left, "right": Button.right, "middle": Button.middle}
KEYS = {
    "enter": Key.enter, "backspace": Key.backspace, "tab": Key.tab, "esc": Key.esc,
    "space": Key.space, "up": Key.up, "down": Key.down, "left": Key.left,
    "right": Key.right, "home": Key.home, "end": Key.end, "delete": Key.delete,
    "win": Key.cmd, "volup": getattr(Key, "media_volume_up", None),
    "voldown": getattr(Key, "media_volume_down", None),
    "mute": getattr(Key, "media_volume_mute", None),
}
MODS = {"ctrl": Key.ctrl, "alt": Key.alt, "shift": Key.shift, "win": Key.cmd}


def handle(m):
    t = m.get("t")
    if t == "move":
        mouse.move(int(m["dx"]), int(m["dy"]))
    elif t == "click":
        mouse.click(BUTTONS.get(m.get("b", "left"), Button.left), int(m.get("n", 1)))
    elif t == "down":
        mouse.press(BUTTONS.get(m.get("b", "left"), Button.left))
    elif t == "up":
        mouse.release(BUTTONS.get(m.get("b", "left"), Button.left))
    elif t == "scroll":
        mouse.scroll(int(m.get("dx", 0)), int(m.get("dy", 0)))
    elif t == "text":
        keyboard.type(str(m["s"])[:200])
    elif t == "key":
        k = KEYS.get(m["k"])
        if k:
            keyboard.tap(k)
    elif t == "combo":
        mods = [MODS[x] for x in m.get("mods", []) if x in MODS]
        k = KEYS.get(m["k"]) or m["k"]
        for x in mods:
            keyboard.press(x)
        keyboard.tap(k)
        for x in reversed(mods):
            keyboard.release(x)


def pin_ok(request):
    return secrets.compare_digest(request.query.get("k", ""), PIN)


async def ws_handler(request):
    global clients
    if not pin_ok(request):
        return web.Response(status=403, text="كود غير صحيح")
    ws = web.WebSocketResponse(heartbeat=20)
    await ws.prepare(request)
    clients += 1
    try:
        async for msg in ws:
            if msg.type == WSMsgType.TEXT:
                try:
                    handle(json.loads(msg.data))
                except Exception as e:
                    print("خطأ:", e)
    finally:
        clients -= 1
    return ws


async def index(request):
    if not pin_ok(request):
        return web.Response(status=403, text="امسح رمز QR من نافذة البرنامج على الابتوب.")
    return web.FileResponse(os.path.join(HERE, "index.html"))


class Discovery(asyncio.DatagramProtocol):
    """التطبيق يرسل نداءً على الشبكة، والابتوب يرد باسمه ليظهر في التطبيق."""
    def connection_made(self, transport):
        self.t = transport

    def datagram_received(self, data, addr):
        if data.strip() == b"PHONE_REMOTE_DISCOVER":
            self.t.sendto(json.dumps({"name": socket.gethostname(), "port": PORT}).encode(), addr)


async def start_discovery(app):
    loop = asyncio.get_running_loop()
    await loop.create_datagram_endpoint(Discovery, local_addr=("0.0.0.0", DISCOVERY_PORT), allow_broadcast=True)


def run_server():
    loop = asyncio.new_event_loop()
    asyncio.set_event_loop(loop)
    app = web.Application()
    app.add_routes([web.get("/", index), web.get("/ws", ws_handler)])
    app.on_startup.append(start_discovery)
    runner = web.AppRunner(app)
    loop.run_until_complete(runner.setup())
    loop.run_until_complete(web.TCPSite(runner, "0.0.0.0", PORT).start())
    loop.run_forever()


def local_ip():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("10.255.255.255", 1))
        return s.getsockname()[0]
    except Exception:
        return "127.0.0.1"
    finally:
        s.close()


RUN_KEY = r"Software\Microsoft\Windows\CurrentVersion\Run"


def autostart_cmd():
    if getattr(sys, "frozen", False):
        return f'"{sys.executable}" --minimized'
    return f'"{sys.executable}" "{os.path.abspath(__file__)}" --minimized'


def autostart_supported():
    return sys.platform == "win32"


def autostart_enabled():
    try:
        import winreg
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, RUN_KEY) as k:
            winreg.QueryValueEx(k, "PhoneRemote")
        return True
    except Exception:
        return False


def autostart_set(on):
    import winreg
    with winreg.OpenKey(winreg.HKEY_CURRENT_USER, RUN_KEY, 0, winreg.KEY_SET_VALUE) as k:
        if on:
            winreg.SetValueEx(k, "PhoneRemote", 0, winreg.REG_SZ, autostart_cmd())
        else:
            try:
                winreg.DeleteValue(k, "PhoneRemote")
            except FileNotFoundError:
                pass


ui_q = queue.Queue()  # أوامر قادمة من أيقونة الشريط إلى النافذة


def tray_image():
    from PIL import Image, ImageDraw
    img = Image.new("RGBA", (64, 64), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    d.rounded_rectangle((6, 6, 58, 58), radius=14, fill=(76, 195, 138, 255))
    d.ellipse((24, 24, 40, 40), fill=(255, 255, 255, 255))
    return img


def start_tray():
    """أيقونة صغيرة قرب الساعة. إذا فشلت نرجع للتصغير العادي."""
    try:
        import pystray
        menu = pystray.Menu(
            pystray.MenuItem("فتح النافذة (QR والكود)", lambda: ui_q.put("show"), default=True),
            pystray.MenuItem("إيقاف", lambda: ui_q.put("quit")),
        )
        icon = pystray.Icon("PhoneRemote", tray_image(), "Phone Remote", menu)
        icon.run_detached()
        return icon
    except Exception:
        return None


def main():
    threading.Thread(target=run_server, daemon=True).start()
    url = f"http://{local_ip()}:{PORT}/?k={PIN}"

    root = tk.Tk()
    root.title("Phone Remote")
    root.resizable(False, False)
    f = ("Segoe UI", 13)
    tk.Label(root, text="امسح الرمز بكاميرا الهاتف", font=f).pack(padx=24, pady=(16, 6))
    try:
        import qrcode
        from PIL import ImageTk
        img = ImageTk.PhotoImage(qrcode.make(url).resize((240, 240)))
        lbl = tk.Label(root, image=img)
        lbl.image = img
        lbl.pack()
    except Exception:
        tk.Label(root, text=url, wraplength=300).pack()
    tk.Label(root, text="أو افتح التطبيق وأدخل الكود:", font=f).pack(pady=(12, 0))
    tk.Label(root, text=PIN, font=("Consolas", 26, "bold")).pack()
    status = tk.Label(root, text="بانتظار الهاتف…", font=f, fg="#888")
    status.pack(pady=(10, 8))

    if autostart_supported():
        # أول تشغيل: فعّل التشغيل مع ويندوز تلقائياً (يمكنك إلغاؤه من الخيار أدناه)
        cfg = load_cfg()
        if not cfg.get("autostart_init"):
            try:
                autostart_set(True)
            except Exception:
                pass
            cfg["autostart_init"] = True
            save_cfg(cfg)
        var = tk.BooleanVar(value=autostart_enabled())

        def toggle():
            try:
                autostart_set(var.get())
            except Exception:
                var.set(autostart_enabled())

        tk.Checkbutton(root, text="تشغيل تلقائي مع ويندوز", variable=var, command=toggle, font=("Segoe UI", 11)).pack()

    tray = start_tray()

    def quit_app():
        if tray:
            try:
                tray.stop()
            except Exception:
                pass
        os._exit(0)

    tk.Button(root, text="إيقاف البرنامج", command=quit_app).pack(pady=(8, 16))

    # زر الإغلاق (X) يخفي النافذة فقط ويبقى البرنامج شغالاً في الخلفية
    hide = root.withdraw if tray else root.iconify
    root.protocol("WM_DELETE_WINDOW", hide)
    if "--minimized" in sys.argv:
        hide()  # عند التشغيل مع ويندوز: يبدأ مخفياً تماماً

    def tick():
        status.config(text="✔ الهاتف متصل" if clients else "بانتظار الهاتف…", fg="#1a9d55" if clients else "#888")
        try:
            while True:
                cmd = ui_q.get_nowait()
                if cmd == "show":
                    root.deiconify()
                    root.lift()
                    root.focus_force()
                elif cmd == "quit":
                    quit_app()
        except queue.Empty:
            pass
        root.after(300, tick)

    tick()
    root.mainloop()


if __name__ == "__main__":
    main()
