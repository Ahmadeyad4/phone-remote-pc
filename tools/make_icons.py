"""
يولّد كل أيقونات المشروع (هاتف + تلفزيون + ويندوز) من تصميم واحد.
التشغيل:  pip install pillow  ثم  python tools/make_icons.py
غيّر الألوان أو الشكل من الأعلى ثم أعد التشغيل.
"""
import os
from PIL import Image, ImageDraw, ImageFont

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
GREEN = (61, 174, 123, 255)    # لون الخلفية الأساسي
DARK = (20, 23, 28, 255)
WHITE = (255, 255, 255, 255)
SS = 4                         # تنعيم الحواف (رسم بحجم أكبر ثم تصغير)

DENS = ["mdpi", "hdpi", "xhdpi", "xxhdpi", "xxxhdpi"]
LEGACY = dict(zip(DENS, [48, 72, 96, 144, 192]))     # ic_launcher.png
FOREGROUND = dict(zip(DENS, [108, 162, 216, 324, 432]))  # طبقة الأيقونة المتكيّفة


def glyph(d, cx, cy, ph):
    """هاتف أبيض بشاشة خضراء وعليه مؤشر ماوس. ph = ارتفاع الهاتف."""
    pw = ph * 0.58
    r = pw * 0.2
    x0, y0, x1, y1 = cx - pw / 2, cy - ph / 2, cx + pw / 2, cy + ph / 2
    d.rounded_rectangle((x0, y0, x1, y1), radius=r, fill=WHITE)
    b = pw * 0.075
    d.rounded_rectangle((x0 + b, y0 + b * 2.2, x1 - b, y1 - b * 2.2), radius=r * 0.55, fill=GREEN)
    # مؤشر الماوس
    u = ph * 0.34
    ax, ay = cx - u * 0.26, cy - u * 0.42
    pts = [(0, 0), (0, 0.85), (0.22, 0.66), (0.37, 1.0), (0.5, 0.94), (0.35, 0.62), (0.62, 0.62)]
    poly = [(ax + px * u, ay + py * u) for px, py in pts]
    d.polygon(poly, fill=WHITE)
    d.line(poly + [poly[0]], fill=DARK, width=max(2, int(u * 0.06)), joint="curve")


def legacy_icon(size):
    s = size * SS
    img = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    d.rounded_rectangle((0, 0, s - 1, s - 1), radius=int(s * 0.22), fill=GREEN)
    glyph(d, s / 2, s / 2, s * 0.62)
    return img.resize((size, size), Image.LANCZOS)


def foreground_icon(size):
    s = size * SS
    img = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    glyph(ImageDraw.Draw(img), s / 2, s / 2, s * 0.46)  # داخل المنطقة الآمنة
    return img.resize((size, size), Image.LANCZOS)


def font(size):
    for p in ["/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
              "C:/Windows/Fonts/arialbd.ttf", "/Library/Fonts/Arial Bold.ttf"]:
        if os.path.exists(p):
            return ImageFont.truetype(p, size)
    return ImageFont.load_default()


def banner():
    """صورة 640×360 تظهر في قائمة تطبيقات التلفزيون."""
    img = Image.new("RGBA", (640, 360), DARK)
    ic = legacy_icon(230)
    img.paste(ic, (50, 65), ic)
    d = ImageDraw.Draw(img)
    f = font(64)
    d.text((310, 100), "Phone", font=f, fill=WHITE)
    d.text((310, 175), "Remote", font=f, fill=GREEN)
    return img


def write_android(res_dir):
    for dn in DENS:
        folder = os.path.join(res_dir, "mipmap-" + dn)
        os.makedirs(folder, exist_ok=True)
        legacy_icon(LEGACY[dn]).save(os.path.join(folder, "ic_launcher.png"))
        foreground_icon(FOREGROUND[dn]).save(os.path.join(folder, "ic_launcher_foreground.png"))
    v26 = os.path.join(res_dir, "mipmap-anydpi-v26")
    os.makedirs(v26, exist_ok=True)
    with open(os.path.join(v26, "ic_launcher.xml"), "w", encoding="utf-8") as f:
        f.write('<?xml version="1.0" encoding="utf-8"?>\n'
                '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
                '    <background android:drawable="@color/pr_icon_bg" />\n'
                '    <foreground android:drawable="@mipmap/ic_launcher_foreground" />\n'
                '</adaptive-icon>\n')
    vals = os.path.join(res_dir, "values")
    os.makedirs(vals, exist_ok=True)
    with open(os.path.join(vals, "pr_icon_colors.xml"), "w", encoding="utf-8") as f:
        f.write('<?xml version="1.0" encoding="utf-8"?>\n<resources>\n'
                '    <color name="pr_icon_bg">#3DAE7B</color>\n</resources>\n')


if __name__ == "__main__":
    write_android(os.path.join(ROOT, "app", "icons"))                       # تطبيق الهاتف (يُنسخ أثناء البناء)
    write_android(os.path.join(ROOT, "tv", "app", "src", "main", "res"))    # تطبيق التلفزيون
    bd = os.path.join(ROOT, "tv", "app", "src", "main", "res", "drawable-xhdpi")
    os.makedirs(bd, exist_ok=True)
    banner().convert("RGB").save(os.path.join(bd, "banner.png"))
    master = legacy_icon(1024)
    master.resize((256, 256), Image.LANCZOS).save(os.path.join(ROOT, "server", "icon.png"))
    master.save(os.path.join(ROOT, "server", "icon.ico"),
                sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)])
    master.save(os.path.join(ROOT, "icon-1024.png"))
    print("تم توليد الأيقونات")
