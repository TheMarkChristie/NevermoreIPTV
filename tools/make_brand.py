"""The app's icon, TV banner and start-screen mark, from the CMHjem TV logo (Mark, 29 Nov 2026: "drop the nevermore
name and just call it IPTV, and use the logo from the CMHjem"): the logo's TV, holding a ball, a stick, a puck and a
basketball, on the page's Deep Sea Blue. The logo is MyTeamsTV's src/logo.png and its TV is cut out by that project's
own build.py (logo_parts), so the icon here and the channel's icon in the guide are the same picture.

    python tools/make_brand.py

Writes the launcher icons (legacy and adaptive, mdpi to xxxhdpi), the 320x180 TV banner (xhdpi and xxhdpi; the
Google TV app row wants the name in it: "IPTV" in Montserrat), assets/brand/mark.png (the start screen) and brand/
(the icon at 1024 and the banner at 640, for review). Needs Pillow; everything is drawn four times larger and scaled
down, for clean edges at the small sizes. The raven of 0.1 to 0.99.9998 is gone.
"""
from __future__ import annotations

import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parent.parent
RES = ROOT / "android" / "app" / "src" / "main" / "res"
BRAND = ROOT / "brand"
MYTEAMS = Path(r"Z:\Personal\MyTeamsTV")
FONT = Path(r"C:\Windows\Fonts\Montserrat-ExtraBold.ttf")

sys.path.insert(0, str(MYTEAMS))
import build as myteams  # noqa: E402  (MyTeamsTV's build.py: logo_parts and the page's colours)

DEEP = tuple(getattr(myteams, "DEEP", (0x0B, 0x1A, 0x2E)))[:3]
LIGHT = tuple(min(255, c + 22) for c in DEEP)
SS = 4  # supersampling


def tv_image() -> Image.Image:
    tv, _ = myteams.logo_parts()
    return tv


def fit(im: Image.Image, box: int) -> Image.Image:
    k = min(box / im.width, box / im.height)
    return im.resize((max(1, round(im.width * k)), max(1, round(im.height * k))), Image.LANCZOS)


def rounded_square(size: int, colour: tuple[int, int, int], radius_frac: float = 0.22) -> Image.Image:
    big = size * SS
    im = Image.new("RGBA", (big, big), (0, 0, 0, 0))
    ImageDraw.Draw(im).rounded_rectangle((0, 0, big - 1, big - 1), radius=round(big * radius_frac), fill=colour + (255,))
    return im


def icon(size: int, tv: Image.Image) -> Image.Image:
    """The legacy launcher icon and the start-screen mark: the TV on a Deep Sea Blue rounded square."""
    big = size * SS
    im = rounded_square(size, DEEP)
    pic = fit(tv, round(big * 0.84))
    im.alpha_composite(pic, ((big - pic.width) // 2, (big - pic.height) // 2))
    return im.resize((size, size), Image.LANCZOS)


def foreground(size: int, tv: Image.Image) -> Image.Image:
    """The adaptive icon's front layer: the TV alone, inside the 66 % circle every launcher mask keeps."""
    big = size * SS
    im = Image.new("RGBA", (big, big), (0, 0, 0, 0))
    pic = fit(tv, round(big * 0.60))
    im.alpha_composite(pic, ((big - pic.width) // 2, (big - pic.height) // 2))
    return im.resize((size, size), Image.LANCZOS)


def banner(width: int, height: int, tv: Image.Image) -> Image.Image:
    """The Google TV app row's banner (320x180 at xhdpi): the TV on the left, IPTV on the right."""
    bw, bh = width * SS, height * SS
    im = Image.new("RGBA", (bw, bh), DEEP + (255,))
    draw = ImageDraw.Draw(im)
    for x in range(bw):  # a little lighter towards the right
        t = x / (bw - 1)
        colour = tuple(round(a + (b - a) * t * 0.6) for a, b in zip(DEEP, LIGHT))
        draw.line([(x, 0), (x, bh)], fill=colour + (255,))
    pic = fit(tv, round(bh * 0.74))
    im.alpha_composite(pic, (round(bw * 0.07), (bh - pic.height) // 2))
    font = ImageFont.truetype(str(FONT), round(bh * 0.30))
    text = "IPTV"
    left, top, right, bottom = draw.textbbox((0, 0), text, font=font)
    tx = round(bw * 0.07) + pic.width + round(bw * 0.07)
    ty = (bh - (bottom - top)) // 2 - top
    draw.text((tx, ty), text, font=font, fill=(255, 255, 255, 255))
    return im.resize((width, height), Image.LANCZOS)


def main() -> None:
    tv = tv_image()
    for bucket, scale in {"mdpi": 1, "hdpi": 1.5, "xhdpi": 2, "xxhdpi": 3, "xxxhdpi": 4}.items():
        folder = RES / f"mipmap-{bucket}"
        folder.mkdir(exist_ok=True)
        icon(round(48 * scale), tv).save(folder / "ic_launcher.png")
        foreground(round(108 * scale), tv).save(folder / "ic_launcher_foreground.png")

    anydpi = RES / "mipmap-anydpi-v26"
    anydpi.mkdir(exist_ok=True)
    (anydpi / "ic_launcher.xml").write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
        '    <background android:drawable="@color/ic_launcher_background"/>\n'
        '    <foreground android:drawable="@mipmap/ic_launcher_foreground"/>\n'
        '    <monochrome android:drawable="@mipmap/ic_launcher_foreground"/>\n'
        '</adaptive-icon>\n', encoding="utf-8")
    values = RES / "values"
    (values / "colors.xml").write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n<resources>\n'
        f'    <color name="ic_launcher_background">#{DEEP[0]:02X}{DEEP[1]:02X}{DEEP[2]:02X}</color>\n'
        "    <!-- the app's own dark behind the window until Flutter draws -->\n"
        '    <color name="launch_background">#FF101114</color>\n</resources>\n', encoding="utf-8")

    for bucket, scale in {"xhdpi": 1, "xxhdpi": 1.5}.items():
        folder = RES / f"drawable-{bucket}"
        folder.mkdir(exist_ok=True)
        banner(round(320 * scale), round(180 * scale), tv).convert("RGB").save(folder / "banner.png")

    assets = ROOT / "assets" / "brand"
    assets.mkdir(parents=True, exist_ok=True)
    icon(256, tv).save(assets / "mark.png")
    BRAND.mkdir(exist_ok=True)
    icon(1024, tv).save(BRAND / "icon-1024.png")
    banner(640, 360, tv).convert("RGB").save(BRAND / "banner-640.png")
    for old in ("icon.svg", "icon-foreground.svg", "banner.svg"):
        (BRAND / old).unlink(missing_ok=True)
    print("brand written: the CMHjem TV on Deep Sea Blue", DEEP)


if __name__ == "__main__":
    main()
