#!/usr/bin/env python3
"""Draw the Duckey app icon (the pixel duck in front of a big cursor arrow)
and write an .iconset folder for `iconutil`.

    python3 Tools/make_icon.py build/AppIcon.iconset [--preview out.png]

Uses Assets/duck.png. Requires Pillow.
"""
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

BASE = 1024
ROOT = Path(__file__).resolve().parent.parent
DUCK = ROOT / "Assets" / "duck.png"


def lerp(a, b, t):
    return tuple(round(a[i] + (b[i] - a[i]) * t) for i in range(3))


def rounded_mask(box, radius):
    mask = Image.new("L", (BASE, BASE), 0)
    ImageDraw.Draw(mask).rounded_rectangle(box, radius=radius, fill=255)
    return mask


def draw() -> Image.Image:
    img = Image.new("RGBA", (BASE, BASE), (0, 0, 0, 0))
    tile_box = (100, 100, 924, 924)  # macOS icon grid: 824px tile, 100px margin

    # Soft drop shadow under the tile.
    shadow = Image.new("RGBA", (BASE, BASE), (0, 0, 0, 0))
    ImageDraw.Draw(shadow).rounded_rectangle((100, 118, 924, 942), radius=185, fill=(0, 0, 0, 95))
    img.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(18)))

    # Pond-blue tile, lighter at the top, with a subtle water ripple near the bottom.
    grad = Image.new("RGBA", (BASE, BASE))
    gd = ImageDraw.Draw(grad)
    top, bottom = (140, 218, 255), (38, 128, 222)
    for y in range(BASE):
        gd.line([(0, y), (BASE, y)], fill=lerp(top, bottom, y / BASE) + (255,))
    # Ripples are drawn on their own layer and blended, so they stay soft white.
    ripples = Image.new("RGBA", (BASE, BASE), (0, 0, 0, 0))
    rd = ImageDraw.Draw(ripples)
    for i, (y, a) in enumerate([(800, 70), (846, 50), (888, 32)]):
        rd.ellipse((300 - i * 50, y - 20, 880 + i * 20, y + 20), outline=(255, 255, 255, a), width=7)
    grad.alpha_composite(ripples)
    tile = Image.new("RGBA", (BASE, BASE), (0, 0, 0, 0))
    tile.paste(grad, (0, 0), rounded_mask(tile_box, 185))
    img.alpha_composite(tile)

    # Big cursor arrow behind the duck (white body, dark outline, soft shadow).
    s, ox, oy = 19, 205, 165
    arrow = [(0, 0), (0, 26), (7, 20), (12, 30), (16.5, 28), (11.5, 18.5), (20.5, 18.5)]
    pts = [(ox + x * s, oy + y * s) for x, y in arrow]
    arrow_shadow = Image.new("RGBA", (BASE, BASE), (0, 0, 0, 0))
    ImageDraw.Draw(arrow_shadow).polygon([(x + 10, y + 16) for x, y in pts], fill=(10, 40, 90, 110))
    img.alpha_composite(arrow_shadow.filter(ImageFilter.GaussianBlur(14)))
    d = ImageDraw.Draw(img)
    d.polygon(pts, fill=(255, 255, 255, 255), outline=(28, 34, 52, 255), width=24)

    # The duck in front: cropped to its pixels and enlarged pixel-for-pixel.
    duck = Image.open(DUCK).convert("RGBA")
    duck = duck.crop(duck.getbbox())
    scale = 15
    duck = duck.resize((duck.width * scale, duck.height * scale), Image.NEAREST)
    dx, dy = 924 - 95 - duck.width, 924 - 90 - duck.height
    # Shadow / ripple under the duck.
    under = Image.new("RGBA", (BASE, BASE), (0, 0, 0, 0))
    ImageDraw.Draw(under).ellipse((dx + 40, dy + duck.height - 40, dx + duck.width - 10, dy + duck.height + 30),
                                  fill=(10, 50, 110, 120))
    img.alpha_composite(under.filter(ImageFilter.GaussianBlur(16)))
    # White outline around the duck so it separates from the arrow.
    alpha = duck.getchannel("A")
    outline = Image.new("RGBA", duck.size, (255, 255, 255, 0))
    outline.putalpha(alpha.filter(ImageFilter.MaxFilter(25)))
    halo = Image.new("RGBA", (BASE, BASE), (0, 0, 0, 0))
    halo.paste(Image.new("RGBA", duck.size, (255, 255, 255, 255)), (dx, dy), outline.getchannel("A"))
    img.alpha_composite(halo)
    img.alpha_composite(duck, (dx, dy))

    # Keep everything inside the rounded tile.
    final = Image.new("RGBA", (BASE, BASE), (0, 0, 0, 0))
    final.alpha_composite(img.crop((0, 0, BASE, BASE)))
    clip = rounded_mask(tile_box, 185)
    inside = Image.new("RGBA", (BASE, BASE), (0, 0, 0, 0))
    inside.paste(final, (0, 0), clip)
    # Re-add the outer drop shadow (clipped away above).
    result = Image.new("RGBA", (BASE, BASE), (0, 0, 0, 0))
    result.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(18)))
    result.alpha_composite(inside)
    return result


def main():
    args = sys.argv[1:]
    preview = None
    if "--preview" in args:
        i = args.index("--preview")
        preview = args[i + 1]
        del args[i:i + 2]
    out = Path(args[0] if args else "build/AppIcon.iconset")
    icon = draw()
    if preview:
        icon.save(preview)
    out.mkdir(parents=True, exist_ok=True)
    for size in [16, 32, 128, 256, 512]:
        icon.resize((size, size), Image.LANCZOS).save(out / f"icon_{size}x{size}.png")
        icon.resize((size * 2, size * 2), Image.LANCZOS).save(out / f"icon_{size}x{size}@2x.png")
    print(f"Wrote {out}")


if __name__ == "__main__":
    main()
