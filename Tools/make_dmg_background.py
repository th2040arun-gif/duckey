#!/usr/bin/env python3
"""Draw the background picture for the Duckey disk image window.

    python3 Tools/make_dmg_background.py out.png [out@2x.png]

The window is 600x380 points. The app icon sits at (150, 190) and the
Applications folder at (450, 190); an arrow between them says "drag here".
Requires Pillow.
"""
import sys

from PIL import Image, ImageDraw, ImageFont

W, H = 600, 380


def font(size):
    for path in ["/System/Library/Fonts/SFNS.ttf", "/System/Library/Fonts/Helvetica.ttc"]:
        try:
            return ImageFont.truetype(path, size)
        except OSError:
            pass
    return ImageFont.load_default()


def draw(scale: int) -> Image.Image:
    img = Image.new("RGB", (W * scale, H * scale))
    d = ImageDraw.Draw(img)
    top, bottom = (255, 244, 238), (250, 226, 232)
    for y in range(H * scale):
        t = y / (H * scale)
        d.line([(0, y), (W * scale, y)], fill=tuple(round(top[i] + (bottom[i] - top[i]) * t) for i in range(3)))

    def s(v):
        return round(v * scale)

    # Arrow from the app icon towards Applications.
    color = (214, 52, 92)
    d.line([(s(235), s(190)), (s(352), s(190))], fill=color, width=s(6))
    d.polygon([(s(370), s(190)), (s(348), s(176)), (s(348), s(204))], fill=color)

    title = "Duckey"
    hint = "Drag Duckey into Applications to install"
    tf, hf = font(s(26)), font(s(13))
    d.text((s(W / 2), s(52)), title, font=tf, fill=(60, 30, 45), anchor="mm")
    d.text((s(W / 2), s(320)), hint, font=hf, fill=(120, 80, 95), anchor="mm")
    return img


def main():
    out1 = sys.argv[1] if len(sys.argv) > 1 else "background.png"
    draw(1).save(out1)
    if len(sys.argv) > 2:
        draw(2).save(sys.argv[2])


if __name__ == "__main__":
    main()
