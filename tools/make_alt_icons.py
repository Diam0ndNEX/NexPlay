#!/usr/bin/env python3
"""Draws NexPlay's alternate app icons (11.0.0) and their previews. Run by hand after changing a palette; the PNGs are
committed (needs numpy and Pillow). The default icon stays tools/make_icon.py's.

    python3 tools/make_alt_icons.py NexPlay/Assets.xcassets
"""
import json, os, sys
import numpy as np
from PIL import Image

S = 1024
y, x = np.mgrid[0:S, 0:S].astype(np.float32)
CX, CY, R = 478.0, 512.0, 300.0
TRI = [(CX + R, CY), (CX - R * .5, CY - R * .866), (CX - R * .5, CY + R * .866)]


def triangle(px, py):
    d = np.full_like(px, 1e18)
    inside = np.ones_like(px, bool)
    for i in range(3):
        (ax, ay), (bx, by) = TRI[i], TRI[(i + 1) % 3]
        ex, ey, wx, wy = bx - ax, by - ay, px - ax, py - ay
        t = np.clip((wx * ex + wy * ey) / (ex * ex + ey * ey), 0, 1)
        d = np.minimum(d, (wx - ex * t) ** 2 + (wy - ey * t) ** 2)
        inside &= (ex * wy - ey * wx) <= 0
    return np.where(inside, -np.sqrt(d), np.sqrt(d))


def mix(a, b, t):
    return a + (np.asarray(b, np.float32) - a) * t[..., None]


def cover(d):
    return np.clip(.5 - d / 1.2, 0, 1)


BUTTONS = [((CX - 10, CY - 54), 0), ((CX + 44, CY), 1), ((CX - 10, CY + 54), 2), ((CX - 64, CY), 3)]
CLASSIC = [(255, 120, 150), (120, 220, 255), (140, 240, 170), (255, 214, 110)]
ICONS = {
    "Aurora": dict(top=(4, 44, 58), bottom=(3, 10, 26), glows=[((250, 260), 300, (30, 230, 170), .55), ((800, 760), 260, (110, 90, 255), .5)],
                   tri=((240, 255, 250), (140, 240, 215)), well=(6, 48, 62), buttons=CLASSIC),
    "Ember": dict(top=(64, 18, 6), bottom=(16, 4, 4), glows=[((300, 780), 320, (255, 110, 20), .6), ((820, 220), 240, (255, 50, 70), .4)],
                  tri=((255, 250, 235), (255, 196, 120)), well=(78, 24, 10), buttons=CLASSIC),
    "Midnight": dict(top=(0, 0, 0), bottom=(0, 0, 0), glows=[], tri=((150, 110, 255), (84, 46, 214)), well=(0, 0, 0), buttons=[(235, 230, 255)] * 4),
    "Paper": dict(top=(250, 246, 238), bottom=(232, 224, 210), glows=[], tri=((48, 44, 58), (24, 20, 32)), well=(250, 246, 238), buttons=[(228, 84, 110), (54, 140, 220), (60, 170, 110), (230, 160, 40)]),
    "Sunset": dict(top=(255, 140, 92), bottom=(96, 24, 110), glows=[((760, 240), 300, (255, 220, 130), .55)], tri=((255, 255, 255), (255, 222, 214)), well=(140, 44, 104), buttons=CLASSIC),
    "Retro": dict(top=(186, 200, 160), bottom=(150, 168, 124), glows=[], tri=((44, 58, 44), (30, 42, 32)), well=(168, 184, 142), buttons=[(44, 58, 44)] * 4, pixel=32),
}


def draw(p):
    px, py = x, y
    if "pixel" in p:  # big square pixels
        n = p["pixel"]
        px, py = (np.floor(x / n) + .5) * n, (np.floor(y / n) + .5) * n
    col = mix(np.broadcast_to(np.asarray(p["top"], np.float32), (S, S, 3)).copy(), p["bottom"], y / (S - 1) if "pixel" not in p else py / S)
    for (gx, gy), r, c, a in p["glows"]:
        col = mix(col, c, a * np.exp(-((x - gx) ** 2 + (y - gy) ** 2) / (2 * r * r)))
    d = triangle(px, py) - 70
    if p["glows"]:
        col = mix(col, p["glows"][0][2], np.where(d < 120, np.exp(-np.maximum(d, 0) / 38) * .4, 0))
    c = cover(d)
    a, b = (np.asarray(v, np.float32) for v in p["tri"])
    t = np.clip((py - (CY - R)) / (2 * R), 0, 1)
    fill = a + (b - a) * t[..., None]
    if "pixel" in p:
        n = p["pixel"]
        gx, gy = np.floor(x / n), np.floor(y / n)
        ox, oy = np.floor((CX - 40) / n), 15
        for dx, dy in [(0, -3), (3, 0), (0, 3), (-3, 0)]:  # four 2 x 2 blocks
            hit = (gx - ox - dx >= 0) & (gx - ox - dx < 2) & (gy - oy - dy >= 0) & (gy - oy - dy < 2)
            fill = np.where(hit[..., None], np.asarray(p["well"], np.float32), fill)
    for (bx, by), i in ([] if "pixel" in p else BUTTONS):
        bd = np.hypot(px - bx, py - by)
        fill = mix(fill, p["well"], cover(bd - 37))
        fill = mix(fill, p["buttons"][i], cover(bd - 30))
    col = col + (fill - col) * c[..., None]
    return Image.fromarray(np.clip(col, 0, 255).astype(np.uint8), "RGB")


out = sys.argv[1]
info = {"author": "xcode", "version": 1}
for name, palette in ICONS.items():
    image = draw(palette)
    for folder, file, size, entry in [
        (f"AppIcon-{name}.appiconset", "icon-1024.png", 1024, {"filename": "icon-1024.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}),
        (f"IconPreview-{name}.imageset", "preview.png", 240, {"filename": "preview.png", "idiom": "universal"}),
    ]:
        path = os.path.join(out, folder)
        os.makedirs(path, exist_ok=True)
        (image if size == S else image.resize((size, size), Image.LANCZOS)).save(os.path.join(path, file))
        with open(os.path.join(path, "Contents.json"), "w") as f:
            json.dump({"images": [entry], "info": info}, f, indent=2)
