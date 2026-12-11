"""Owner 2026-12-11: "make the NS part of the logo more white and less silver".

Reads the untouched owner artwork (assets/brand/ns_logo_master_silver.jpg) and
writes assets/brand/ns_logo_master.jpg with the NS letters lifted toward
white: the brushed-silver gradient is compressed into the top of the range
(it still has a soft sheen, so the letters keep their depth), and the slight
cool tint is taken out. The red swoosh, the background and the anti-aliased
edges are left as they were. The app icon is the whole (square) artwork.
2026-12-11 artwork: NS over a red swoosh, 1024 px square, no NEVER STOP line.

  python tools/brand/whiten_mark.py [whiteness 0..1, default 0.7]
  then: python tools/brand/extract_logo.py && python tools/brand/make_splash.py
(needs Pillow + numpy: ~/orrery-studio/.venv/bin/python3)
"""
import os
import sys

import numpy as np
from PIL import Image

root = os.path.join(os.path.dirname(__file__), "..", "..")
brand = os.path.join(root, "assets/brand")
src = os.path.join(brand, "ns_logo_master_silver.jpg")
k = float(sys.argv[1]) if len(sys.argv) > 1 else 0.7

im = np.asarray(Image.open(src).convert("RGB")).astype(np.float32) / 255.0
H, W, _ = im.shape
r, g, b = im[..., 0], im[..., 1], im[..., 2]
lum = 0.2126 * r + 0.7152 * g + 0.0722 * b


def smooth(e0, e1, x):
    t = np.clip((x - e0) / (e1 - e0), 0.0, 1.0)
    return t * t * (3 - 2 * t)


# Silver = bright and nearly neutral (the red swoosh is left alone).
neutral = 1.0 - smooth(0.06, 0.18, np.max(im, -1) - np.min(im, -1))
weight = smooth(0.15, 0.40, lum) * neutral

# Tone curve: silver runs ~0.45-0.95 luma; pull it to ~0.82-1.0.
target = 1.0 - (1.0 - np.clip(lum, 0, 1)) ** (1.0 + 2.2 * k)
target = np.maximum(target, lum)
white = np.repeat(target[..., None], 3, -1) * np.array([1.0, 0.998, 0.992])  # a hair warm, not blue
out = im * (1 - weight[..., None]) + white * weight[..., None]
Image.fromarray((np.clip(out, 0, 1) * 255 + 0.5).astype(np.uint8)).save(
    os.path.join(brand, "ns_logo_master.jpg"), quality=95)
print("ns_logo_master.jpg whitened (k=%.2f), mean NS luma %.3f -> %.3f" % (
    k, float(lum[weight > 0.5].mean()), float(target[weight > 0.5].mean())))

# App icon: the whole square artwork (it was drawn as an icon), opaque.
m = Image.open(os.path.join(brand, "ns_logo_master.jpg")).convert("RGB")
icon = m.resize((1024, 1024), Image.LANCZOS)
icon.save(os.path.join(root, "assets/icon_1024.png"))
icon.resize((256, 256), Image.LANCZOS).save(os.path.join(root, "assets/icon.png"))
print("assets/icon_1024.png, assets/icon.png")
