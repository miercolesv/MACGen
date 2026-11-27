#!/usr/bin/env python3
"""Regenerate the committed MACGen artwork: app icon and DMG background.

Only needed when the artwork changes; the release build just consumes the
committed files in Scripts/assets/. Requires Pillow:

    /opt/homebrew/bin/python3 Scripts/make-artwork.py
"""

from pathlib import Path
import subprocess
import tempfile
from PIL import Image, ImageDraw, ImageFilter, ImageFont

ASSETS = Path(__file__).resolve().parent / "assets"
ASSETS.mkdir(exist_ok=True)

HELV = "/System/Library/Fonts/HelveticaNeue.ttc"
REGULAR = 0
BOLD = 1
MEDIUM = 10


def font(size, index=REGULAR):
    return ImageFont.truetype(HELV, size, index=index)


def vertical_gradient(w, h, top, bottom):
    img = Image.new("RGBA", (w, h))
    d = ImageDraw.Draw(img)
    for y in range(h):
        t = y / max(h - 1, 1)
        d.line([(0, y), (w, y)], fill=tuple(round(a + (b - a) * t) for a, b in zip(top, bottom)) + (255,))
    return img


def glow(img, cx, cy, radius, color, alpha):
    layer = Image.new("RGBA", img.size, (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    d.ellipse((cx - radius, cy - radius, cx + radius, cy + radius), fill=color + (alpha,))
    layer = layer.filter(ImageFilter.GaussianBlur(radius * 0.55))
    return Image.alpha_composite(img, layer)


def squircle(size, radius):
    mask = Image.new("L", (size, size), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, size - 1, size - 1), radius=radius, fill=255)
    return mask


def centered(draw, y, text, f, fill, width, tracking=0):
    if tracking:
        widths = [draw.textlength(c, font=f) for c in text]
        total = sum(widths) + tracking * (len(text) - 1)
        x = (width - total) / 2
        for c, cw in zip(text, widths):
            draw.text((x, y), c, font=f, fill=fill)
            x += cw + tracking
    else:
        draw.text(((width - draw.textlength(text, font=f)) / 2, y), text, font=f, fill=fill)


# ---------------------------------------------------------------- app icon
S = 1024
ACCENT_TOP = (91, 124, 250)
ACCENT_BOTTOM = (34, 48, 143)
INK = (28, 42, 107)

PILL_W, PILL_H, PILL_R = 184, 132, 26
COLS = [170, 420, 670]
ROWS = [318, 574]
LABELS = [["A1", "B2", "C3"], ["D4", "E5", "F6"]]


def icon_master(detailed=True):
    img = vertical_gradient(S, S, ACCENT_TOP, ACCENT_BOTTOM)
    img = glow(img, int(S * 0.28), int(S * 0.16), int(S * 0.55), (168, 192, 255), 90)
    img = glow(img, int(S * 0.85), int(S * 0.92), int(S * 0.45), (10, 16, 64), 70)

    draw = ImageDraw.Draw(img)
    # Soft shadow under the two rows of octets.
    shadow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    sd = ImageDraw.Draw(shadow)
    for y in ROWS:
        for x in COLS:
            sd.rounded_rectangle((x, y + 10, x + PILL_W, y + PILL_H + 10), radius=PILL_R, fill=(8, 14, 56, 110))
    img = Image.alpha_composite(img, shadow.filter(ImageFilter.GaussianBlur(18)))
    draw = ImageDraw.Draw(img)

    label_font = font(76, BOLD)
    for row, y in enumerate(ROWS):
        cy = y + PILL_H / 2
        for col, x in enumerate(COLS):
            draw.rounded_rectangle((x, y, x + PILL_W, y + PILL_H), radius=PILL_R, fill=(255, 255, 255, 246))
            if detailed:
                text = LABELS[row][col]
                tw = draw.textlength(text, font=label_font)
                draw.text((x + (PILL_W - tw) / 2, y + 22), text, font=label_font, fill=INK)
        for gx in (COLS[0] + PILL_W + 33, COLS[1] + PILL_W + 33):
            r = 9
            draw.ellipse((gx - r, cy - 26 - r, gx + r, cy - 26 + r), fill=(255, 255, 255, 205))
            draw.ellipse((gx - r, cy + 26 - r, gx + r, cy + 26 + r), fill=(255, 255, 255, 205))

    # Gloss along the top edge, clipped to the squircle.
    gloss = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    gd = ImageDraw.Draw(gloss)
    gd.ellipse((-S * 0.3, -S * 0.85, S * 1.3, S * 0.55), fill=(255, 255, 255, 42))
    img = Image.alpha_composite(img, gloss.filter(ImageFilter.GaussianBlur(60)))

    out = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    out.paste(img, (0, 0), squircle(S, 228))
    return out


def build_icns():
    detailed = icon_master(True)
    simple = icon_master(False)
    with tempfile.TemporaryDirectory() as tmp:
        iconset = Path(tmp) / "MACGen.iconset"
        iconset.mkdir()
        sizes = [
            ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
            ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
            ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
            ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
            ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
        ]
        for name, px in sizes:
            src = simple if px <= 64 else detailed
            src.resize((px, px), Image.LANCZOS).save(iconset / name)
        subprocess.run(
            ["iconutil", "-c", "icns", str(iconset), "-o", str(ASSETS / "MACGen.icns")],
            check=True,
        )
    return ASSETS / "MACGen.icns"


# ------------------------------------------------------------ DMG background
W, H = 1320, 800  # 2x of a 660x400 Finder window
SS = 3            # supersampling so strokes and text downsample smoothly
ACCENT = (59, 91, 219)


def bezier(p0, p1, p2, p3, n=240):
    pts = []
    for i in range(n + 1):
        t = i / n
        u = 1 - t
        pts.append((
            u**3 * p0[0] + 3 * u*u*t * p1[0] + 3 * u*t*t * p2[0] + t**3 * p3[0],
            u**3 * p0[1] + 3 * u*u*t * p1[1] + 3 * u*t*t * p2[1] + t**3 * p3[1],
        ))
    return pts


def build_background():
    k = SS
    w, h = W * k, H * k

    # Soft gradient and glows are resolution-independent: compute them once at
    # the final size, then upscale the canvas for crisp text and strokes.
    base = vertical_gradient(W, H, (249, 251, 254), (229, 236, 247))
    base = glow(base, W // 2, -60, 620, (196, 214, 255), 120)
    base = glow(base, W - 80, H + 120, 560, (206, 200, 250), 90)
    img = base.resize((w, h), Image.LANCZOS)
    d = ImageDraw.Draw(img)

    centered(d, 74 * k, "MAC ADDRESS GENERATOR", font(22 * k, BOLD), (108, 126, 158), w, tracking=7 * k)
    centered(d, 116 * k, "MACGen", font(92 * k, BOLD), (22, 35, 61), w)
    centered(d, 238 * k, "Fast generation and IEEE vendor lookup", font(28 * k), (90, 104, 131), w)
    centered(d, 312 * k, "Drag to Applications to install", font(30 * k, MEDIUM), ACCENT, w)

    # Curved arrow across the gap between the two icons. The line stops inside
    # the arrowhead, whose straight base is opposite the tip.
    p0, p1, p2, p3 = (470, 486), (585, 574), (745, 574), (860, 486)
    dx, dy = p3[0] - p2[0], p3[1] - p2[1]
    length = (dx * dx + dy * dy) ** 0.5
    ux, uy = dx / length, dy / length
    px, py = -uy, ux
    L, spread = 46, 22
    base = (p3[0] - ux * L, p3[1] - uy * L)
    tip = (p3[0] + ux * 14, p3[1] + uy * 14)
    stop = (p3[0] - ux * 11, p3[1] - uy * 11)
    curve = [p for p in bezier(p0, p1, p2, p3) if p[0] <= stop[0]] + [stop]
    d.line([(x * k, (y + 7) * k) for x, y in curve], fill=(186, 200, 229), width=13 * k, joint="curve")
    d.line([(x * k, y * k) for x, y in curve], fill=ACCENT, width=13 * k, joint="curve")
    head = [tip,
            (base[0] + px * spread, base[1] + py * spread),
            (base[0] - px * spread, base[1] - py * spread)]
    d.polygon([(x * k, y * k) for x, y in head], fill=ACCENT)

    d.line((140 * k, 656 * k, (W - 140) * k, 656 * k), fill=(206, 216, 232), width=2 * k)
    centered(d, 676 * k, "Version 1.0   ·   macOS 14 or later   ·   Apple Silicon", font(22 * k), (122, 136, 159), w)
    return img.resize((W, H), Image.LANCZOS)


if __name__ == "__main__":
    build_icns()
    bg = build_background()
    # 144 dpi makes the 1320x800 image display as 660x400 points on Retina.
    bg.save(ASSETS / "dmg-background.png", dpi=(144, 144))
    print("Wrote", ASSETS / "dmg-background.png", "and", ASSETS / "MACGen.icns")
