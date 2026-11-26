#!/usr/bin/env python3
"""Draw Duckey's built-in cursor theme from Assets/duck.png.

    python3 Tools/make_duckey_theme.py <out.cursortheme>

Each cursor is drawn at 128 px (4x) and scaled down to 64 px (2x) and 32 px (1x).
Cursors are 32 x 32 points. Requires Pillow.
"""
import json
import math
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parent.parent
BIG = 128          # drawing size (4x)
S = BIG / 32       # pixels per point at 4x
INK = (24, 26, 38, 255)
WHITE = (255, 255, 255, 255)
VERSION = 1        # bump when the artwork changes, so installed copies get refreshed

_duck = Image.open(ROOT / "Assets" / "duck.png").convert("RGBA")
_duck = _duck.crop(_duck.getbbox())


def duck(scale: float, flip=False) -> Image.Image:
    """The duck sprite enlarged pixel-for-pixel, with a white outline for contrast."""
    d = _duck.transpose(Image.FLIP_LEFT_RIGHT) if flip else _duck
    w, h = round(d.width * scale), round(d.height * scale)
    d = d.resize((w, h), Image.NEAREST)
    pad = max(2, round(scale * 1.2))
    out = Image.new("RGBA", (w + 2 * pad, h + 2 * pad), (0, 0, 0, 0))
    halo = Image.new("RGBA", out.size, (0, 0, 0, 0))
    halo.paste(d, (pad, pad))
    ring = halo.getchannel("A").filter(ImageFilter.MaxFilter(2 * pad + 1))
    white = Image.new("RGBA", out.size, WHITE)
    out.paste(white, (0, 0), ring)
    out.alpha_composite(halo)
    return out


def canvas() -> Image.Image:
    return Image.new("RGBA", (BIG, BIG), (0, 0, 0, 0))


def pt(x, y):
    return (x * S, y * S)


def arrow(img: Image.Image, scale=1.0):
    """Classic arrow, tip at (1, 1) points."""
    shape = [(1, 1), (1, 21), (5.6, 16.6), (8.8, 23.6), (11.8, 22.3), (8.7, 15.4), (15, 15.4)]
    s = [(1 + (x - 1) * scale, 1 + (y - 1) * scale) for x, y in shape]
    d = ImageDraw.Draw(img)
    d.polygon([pt(x, y) for x, y in s], fill=WHITE, outline=INK, width=round(1.1 * S))


def paste(img, sprite, x, y):
    img.alpha_composite(sprite, (round(x), round(y)))


def strip(frames):
    """Stack frames vertically and scale to 1x / 2x / 4x."""
    out = {}
    for factor in (1, 2, 4):
        px = 32 * factor
        sheet = Image.new("RGBA", (px, px * len(frames)), (0, 0, 0, 0))
        for i, f in enumerate(frames):
            small = f if px == BIG else f.resize((px, px), Image.LANCZOS)
            sheet.alpha_composite(small, (0, i * px))
        out[factor] = sheet
    return out


# --- the cursors -----------------------------------------------------------

def draw_arrow():
    img = canvas()
    arrow(img)
    paste(img, duck(1.9), BIG - 64, BIG - 60)
    return [img]


def draw_help():
    img = draw_arrow()[0]
    d = ImageDraw.Draw(img)
    d.text((pt(18.5, 0.5)), "?", fill=(236, 72, 153, 255), font_size=round(14 * S), stroke_width=round(0.8 * S), stroke_fill=WHITE)
    return [img]


def bob(i, n, amp):
    return math.sin(2 * math.pi * i / n) * amp


def ripples(d, cx, cy, w, phase):
    for k in range(2):
        grow = (phase + k * 0.5) % 1.0
        rx, ry = w * (0.55 + 0.45 * grow), w * 0.13 * (0.6 + 0.4 * grow)
        a = round(200 * (1 - grow))
        d.ellipse((cx - rx, cy - ry, cx + rx, cy + ry), outline=(90, 170, 240, a), width=round(0.7 * S))


def draw_wait(n=8):
    frames = []
    for i in range(n):
        img = canvas()
        ripples(ImageDraw.Draw(img), BIG / 2, BIG * 0.80, BIG * 0.40, i / n)
        sprite = duck(3.0).rotate(bob(i, n, 7), resample=Image.NEAREST, expand=True)
        paste(img, sprite, (BIG - sprite.width) / 2, BIG * 0.80 - sprite.height + 6 * S / 4 + bob(i, n, 3 * S / 4) * 2)
        frames.append(img)
    return frames


def draw_appstarting(n=8):
    frames = []
    for i in range(n):
        img = canvas()
        arrow(img)
        ripples(ImageDraw.Draw(img), BIG - 34, BIG - 8, 30, i / n)
        sprite = duck(1.9).rotate(bob(i, n, 6), resample=Image.NEAREST, expand=True)
        paste(img, sprite, BIG - 64, BIG - 62 + bob(i, n, 4))
        frames.append(img)
    return frames


def draw_ibeam():
    img = canvas()
    d = ImageDraw.Draw(img)
    x, top, bot, serif = 16, 5, 27, 3.2
    for color, width in ((WHITE, 3.2), (INK, 1.4)):
        w = round(width * S)
        d.line([pt(x, top), pt(x, bot)], fill=color, width=w)
        d.line([pt(x - serif, top), pt(x + serif, top)], fill=color, width=w)
        d.line([pt(x - serif, bot), pt(x + serif, bot)], fill=color, width=w)
    paste(img, duck(1.1), pt(19, 21)[0], pt(19, 21)[1])
    return [img]


def draw_no():
    img = canvas()
    sprite = duck(3.0)
    paste(img, sprite, (BIG - sprite.width) / 2, (BIG - sprite.height) / 2 + 4)
    d = ImageDraw.Draw(img)
    r = 13 * S
    c = BIG / 2
    for color, width in ((WHITE, 4.2), ((230, 40, 60, 255), 2.6)):
        w = round(width * S)
        d.ellipse((c - r, c - r, c + r, c + r), outline=color, width=w)
        k = r * 0.68
        d.line([(c - k, c - k), (c + k, c + k)], fill=color, width=w)
    return [img]


CURSORS = [
    # role, drawing, frame duration, hotspot (points), macOS slots
    ("arrow", draw_arrow, 1, (1, 1), ["com.apple.coregraphics.Arrow", "com.apple.coregraphics.ArrowCtx",
                                      "com.apple.coregraphics.ArrowS", "com.apple.cursor.24"]),
    ("help", draw_help, 1, (1, 1), ["com.apple.cursor.40"]),
    ("wait", draw_wait, 0.12, (16, 16), ["com.apple.coregraphics.Wait"]),
    ("appstarting", draw_appstarting, 0.12, (1, 1), ["com.apple.cursor.4"]),
    ("ibeam", draw_ibeam, 1, (16, 16), ["com.apple.coregraphics.IBeam", "com.apple.coregraphics.IBeamS",
                                        "com.apple.coregraphics.IBeamXOR", "com.apple.cursor.26"]),
    ("no", draw_no, 1, (16, 16), ["com.apple.cursor.3"]),
]


def main():
    out = Path(sys.argv[1] if len(sys.argv) > 1 else "build/Duckey.cursortheme")
    out.mkdir(parents=True, exist_ok=True)
    specs = []
    for role, draw, duration, hotspot, names in CURSORS:
        frames = draw()
        images = []
        for factor, sheet in strip(frames).items():
            name = f"{role}@{factor}x.png"
            sheet.save(out / name)
            images.append(name)
        specs.append({"names": names, "images": images, "frames": len(frames),
                      "frameDuration": duration if len(frames) > 1 else 1,
                      "hotspot": list(hotspot), "pointSize": [32, 32]})
    manifest = {"name": "Duckey", "author": "Duckey (built in)", "version": VERSION, "cursors": specs}
    (out / "theme.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print(f"Wrote {out}")


if __name__ == "__main__":
    main()
