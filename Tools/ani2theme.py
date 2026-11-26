#!/usr/bin/env python3
"""Convert a Windows cursor pack (.ani / .cur files) into a CursorForge theme.

Development tool for making test themes; the app itself doesn't import Windows
cursors yet.

    python3 Tools/ani2theme.py <pack-folder> <output.cursortheme> [--name NAME] [--author AUTHOR]

The pack's role for each file is read from install.inf ([Strings] section) or a
.crs file ([Arrow] Path=...). Requires Pillow (pip install pillow).
"""
import argparse
import io
import json
import re
import struct
import sys
from pathlib import Path

from PIL import Image

POINT_SIZE = 32      # cursor size in points
SCALES = [1, 2, 4]   # pixel densities written for each cursor
MAX_FRAMES = 24      # macOS limit

# Windows role -> macOS cursor identifiers that should use that artwork.
ROLE_TO_MAC = {
    "arrow":       ["com.apple.coregraphics.Arrow", "com.apple.coregraphics.ArrowCtx",
                    "com.apple.coregraphics.ArrowS", "com.apple.cursor.24"],
    "ibeam":       ["com.apple.coregraphics.IBeam", "com.apple.coregraphics.IBeamS",
                    "com.apple.coregraphics.IBeamXOR", "com.apple.cursor.26"],
    "wait":        ["com.apple.coregraphics.Wait"],
    "appstarting": ["com.apple.cursor.4"],
    "hand":        ["com.apple.cursor.13", "com.apple.cursor.2"],
    "help":        ["com.apple.cursor.40"],
    "crosshair":   ["com.apple.cursor.7", "com.apple.cursor.8", "com.apple.cursor.41", "com.apple.cursor.20"],
    "no":          ["com.apple.cursor.3"],
    "sizeall":     ["com.apple.coregraphics.Move", "com.apple.cursor.39"],
    "sizewe":      ["com.apple.cursor.17", "com.apple.cursor.18", "com.apple.cursor.19",
                    "com.apple.cursor.27", "com.apple.cursor.28", "com.apple.cursor.38"],
    "sizens":      ["com.apple.cursor.21", "com.apple.cursor.22", "com.apple.cursor.23",
                    "com.apple.cursor.31", "com.apple.cursor.32", "com.apple.cursor.36"],
    "sizenwse":    ["com.apple.cursor.33", "com.apple.cursor.34", "com.apple.cursor.35"],
    "sizenesw":    ["com.apple.cursor.29", "com.apple.cursor.30", "com.apple.cursor.37"],
}

# Names used by .crs sections and install.inf [Strings] keys -> our role names.
ALIASES = {
    "arrow": "arrow", "pointer": "arrow", "normal": "arrow",
    "ibeam": "ibeam", "text": "ibeam",
    "wait": "wait", "busy": "wait",
    "appstarting": "appstarting", "work": "appstarting", "working": "appstarting",
    "hand": "hand", "link": "hand",
    "help": "help",
    "crosshair": "crosshair", "cross": "crosshair", "precision": "crosshair",
    "no": "no", "unavailable": "no",
    "sizeall": "sizeall", "move": "sizeall",
    "sizewe": "sizewe", "horz": "sizewe", "horizontal": "sizewe",
    "sizens": "sizens", "vert": "sizens", "vertical": "sizens",
    "sizenwse": "sizenwse", "dgn1": "sizenwse",
    "sizenesw": "sizenesw", "dgn2": "sizenesw",
}


def read_mapping(pack: Path) -> dict:
    """Return {role: filename} from install.inf or a .crs file."""
    mapping = {}
    inf = next(iter(pack.glob("*.inf")), None)
    crs = next(iter(pack.glob("*.crs")), None)
    if inf:
        text = inf.read_text(encoding="utf-8-sig", errors="replace")
        strings = re.search(r"^\[Strings\](.*?)(?=^\[|\Z)", text, re.S | re.M | re.I)
        for line in (strings.group(1) if strings else "").splitlines():
            m = re.match(r'\s*(\w+)\s*=\s*"?([^"]+?)"?\s*$', line)
            if m and m.group(1).lower() in ALIASES:
                mapping[ALIASES[m.group(1).lower()]] = m.group(2)
    elif crs:
        section = None
        for line in crs.read_text(encoding="utf-8-sig", errors="replace").splitlines():
            if m := re.match(r"\s*\[(\w+)\]", line):
                section = ALIASES.get(m.group(1).lower())
            elif section and (m := re.match(r"\s*Path\s*=\s*(.+?)\s*$", line, re.I)):
                mapping[section] = m.group(1)
    else:
        sys.exit("No install.inf or .crs file found in the pack.")
    return mapping


def parse_cur(data: bytes):
    """Return (RGBA image, hotspot_x, hotspot_y) for the largest image in a .cur/.ico blob."""
    _, kind, count = struct.unpack_from("<HHH", data, 0)
    best = None
    for i in range(count):
        w, h, _, _, hx, hy, size, offset = struct.unpack_from("<BBBBHHII", data, 6 + 16 * i)
        w, h = w or 256, h or 256
        if best is None or w * h > best[0] * best[1]:
            best = (w, h, hx, hy, size, offset)
    w, h, hx, hy, size, offset = best
    blob = data[offset:offset + size]
    if blob[:8] == b"\x89PNG\r\n\x1a\n":
        img = Image.open(io.BytesIO(blob)).convert("RGBA")
    else:
        img = decode_dib(blob, w, h)
    if kind != 2:  # .ico has no hotspot
        hx = hy = 0
    return img, hx, hy


def decode_dib(blob: bytes, w: int, h: int) -> Image.Image:
    """Decode a Windows cursor bitmap (32-bit BGRA, or lower depth with an AND mask)."""
    hdr = struct.unpack_from("<IiiHHI", blob, 0)
    header_size, bpp = hdr[0], hdr[4]
    if bpp == 32:
        pixels = blob[header_size:header_size + w * h * 4]
        img = Image.frombuffer("RGBA", (w, h), pixels, "raw", "BGRA", 0, -1).copy()
        if img.getchannel("A").getextrema() == (0, 0):  # no alpha: fall back to AND mask
            img.putalpha(and_mask(blob, header_size + w * h * 4, w, h))
        return img
    # Lower bit depths: wrap as a .bmp file (height halved) and let Pillow decode it.
    fixed = bytearray(blob)
    struct.pack_into("<i", fixed, 8, h)
    palette = (1 << bpp) * 4 if bpp <= 8 else 0
    pixel_offset = 14 + header_size + palette
    bmp = b"BM" + struct.pack("<IHHI", 14 + len(fixed), 0, 0, pixel_offset) + bytes(fixed)
    img = Image.open(io.BytesIO(bmp)).convert("RGBA")
    row = ((w * bpp + 31) // 32) * 4
    img.putalpha(and_mask(blob, header_size + palette + row * h, w, h))
    return img


def and_mask(blob: bytes, offset: int, w: int, h: int) -> Image.Image:
    row = ((w + 31) // 32) * 4
    mask = Image.new("L", (w, h), 255)
    px = mask.load()
    for y in range(h):
        line = blob[offset + y * row: offset + (y + 1) * row]
        for x in range(w):
            if line and (line[x // 8] >> (7 - x % 8)) & 1:
                px[x, h - 1 - y] = 0
    return mask


def parse_ani(data: bytes):
    """Return (frames, hotspot_x, hotspot_y, source_size, seconds_per_frame)."""
    if data[:4] != b"RIFF":  # plain .cur
        img, hx, hy = parse_cur(data)
        return [img], hx, hy, img.size, 1.0
    icons, rates, seq, jiffies = [], None, None, 6
    pos = 12
    while pos + 8 <= len(data):
        cid, size = data[pos:pos + 4], struct.unpack_from("<I", data, pos + 4)[0]
        body = data[pos + 8:pos + 8 + size]
        if cid == b"anih":
            jiffies = struct.unpack_from("<9I", body)[7] or 6
        elif cid == b"rate":
            rates = list(struct.unpack_from(f"<{size // 4}I", body))
        elif cid == b"seq ":
            seq = list(struct.unpack_from(f"<{size // 4}I", body))
        elif cid == b"LIST" and body[:4] == b"fram":
            p = 4
            while p + 8 <= len(body):
                sid, ssize = body[p:p + 4], struct.unpack_from("<I", body, p + 4)[0]
                if sid == b"icon":
                    icons.append(parse_cur(body[p + 8:p + 8 + ssize]))
                p += 8 + ssize + (ssize & 1)
        pos += 8 + size + (size & 1)
    order = seq or list(range(len(icons)))
    frames = [icons[i][0] for i in order]
    # macOS needs one duration for every frame; use the average.
    avg = (sum(rates) / len(rates)) if rates else jiffies
    _, hx, hy = icons[order[0]]
    size = icons[order[0]][0].size
    if len(frames) > MAX_FRAMES:  # keep the animation's length by dropping evenly
        step = len(frames) / MAX_FRAMES
        frames = [frames[int(i * step)] for i in range(MAX_FRAMES)]
        avg *= step
    return frames, hx, hy, size, avg / 60.0


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("pack", type=Path)
    ap.add_argument("output", type=Path)
    ap.add_argument("--name")
    ap.add_argument("--author")
    a = ap.parse_args()

    mapping = read_mapping(a.pack)
    a.output.mkdir(parents=True, exist_ok=True)
    cursors = []
    for role, filename in sorted(mapping.items()):
        src = a.pack / filename
        if not src.exists():
            print(f"  skip {role}: {filename} not found")
            continue
        frames, hx, hy, (sw, sh), duration = parse_ani(src.read_bytes())
        images = []
        for s in SCALES:
            px = POINT_SIZE * s
            strip = Image.new("RGBA", (px, px * len(frames)))
            for i, f in enumerate(frames):
                # Enlarging by a whole factor (e.g. 32px art to 64/128px): keep pixels
                # crisp. Shrinking or odd factors: smooth resampling.
                crisp = px >= f.width and px % f.width == 0
                strip.paste(f.resize((px, px), Image.NEAREST if crisp else Image.LANCZOS), (0, i * px))
            out = f"{role}@{s}x.png"
            strip.save(a.output / out)
            images.append(out)
        cursors.append({
            "names": ROLE_TO_MAC[role],
            "images": images,
            "frames": len(frames),
            "frameDuration": round(duration, 4),
            "hotspot": [round(hx * POINT_SIZE / sw, 2), round(hy * POINT_SIZE / sh, 2)],
            "pointSize": [POINT_SIZE, POINT_SIZE],
        })
        print(f"  {role:12} {filename:24} {len(frames):2} frame(s)  hotspot {cursors[-1]['hotspot']}")

    manifest = {"name": a.name or a.pack.name, "author": a.author, "version": 1, "cursors": cursors}
    (a.output / "theme.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print(f"Wrote {a.output} ({len(cursors)} cursors)")


if __name__ == "__main__":
    main()
