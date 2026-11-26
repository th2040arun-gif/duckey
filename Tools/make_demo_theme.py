#!/usr/bin/env python3
"""Generate a tiny, unmistakable test theme: a big red arrow with a white outline.

    python3 Tools/make_demo_theme.py Themes/RedArrow.cursortheme

Handy for checking that apply / reset really change the system cursor, because
it looks nothing like any real theme. Requires Pillow.
"""
import json
import sys
from pathlib import Path

from PIL import Image, ImageDraw

POINT_SIZE = 32
SCALES = [1, 2, 4]
# Arrow outline in points (0..32), tip at the top-left corner.
ARROW = [(1, 1), (1, 26), (8, 20), (13, 30), (17, 28), (12, 18.5), (21, 18.5)]


def draw(scale: int) -> Image.Image:
    px = POINT_SIZE * scale
    img = Image.new("RGBA", (px, px), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    pts = [(x * scale, y * scale) for x, y in ARROW]
    d.polygon(pts, fill=(230, 30, 40, 255), outline=(255, 255, 255, 255), width=max(1, round(1.5 * scale)))
    return img


def main():
    out = Path(sys.argv[1] if len(sys.argv) > 1 else "Themes/RedArrow.cursortheme")
    out.mkdir(parents=True, exist_ok=True)
    images = []
    for s in SCALES:
        name = f"arrow@{s}x.png"
        draw(s).save(out / name)
        images.append(name)
    manifest = {
        "name": "Red Arrow (test)",
        "author": "CursorForge",
        "version": 1,
        "cursors": [{
            "names": ["com.apple.coregraphics.Arrow", "com.apple.coregraphics.ArrowCtx"],
            "images": images,
            "frames": 1,
            "frameDuration": 1,
            "hotspot": [1, 1],
            "pointSize": [POINT_SIZE, POINT_SIZE],
        }],
    }
    (out / "theme.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print(f"Wrote {out}")


if __name__ == "__main__":
    main()
