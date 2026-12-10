#!/usr/bin/env python3
"""Bakes assets/ui/splash.png (boot splash, iOS launch storyboard, loading
screen) from the supplied logo artwork, unaltered: the square master is
centred on a 1920x1080 canvas of its own background colour, its edges
feathered so the jpeg's square never shows. Needs Pillow + numpy.
   python3 tools/brand/make_splash.py
Prints the background colour (keep boot_splash/bg_color and the storyboard
colour in step)."""
import sys
from pathlib import Path
import numpy as np
from PIL import Image

root = Path(__file__).resolve().parents[2]
src = Image.open(root / "assets/brand/ns_logo_master.jpg").convert("RGB")
a = np.asarray(src).astype(np.float32)
# Background: median of a band round the edges.
band = np.concatenate([a[:24].reshape(-1, 3), a[-24:].reshape(-1, 3), a[:, :24].reshape(-1, 3), a[:, -24:].reshape(-1, 3)])
bg = np.median(band, axis=0)
W, H = 1920, 1080
size = int(H * 0.98)
logo = np.asarray(src.resize((size, size), Image.LANCZOS)).astype(np.float32)
# Feather: fade to the background over the outer 14% of each side.
y, x = np.mgrid[0:size, 0:size].astype(np.float32) / (size - 1)
edge = np.minimum(np.minimum(x, 1 - x), np.minimum(y, 1 - y))
m = np.clip(edge / 0.14, 0, 1)
m = (m * m * (3 - 2 * m))[..., None]
logo = logo * m + bg * (1 - m)
canvas = np.ones((H, W, 3), np.float32) * bg
ox, oy = (W - size) // 2, (H - size) // 2
canvas[oy:oy + size, ox:ox + size] = logo
# Near-black fades to pure black, so the art meets the black launch/boot
# background without a seam on any renderer (2026-12-10).
peak = canvas.max(axis=2, keepdims=True)
canvas *= np.clip((peak - 4.5) / (18.0 - 4.5), 0, 1)
Image.fromarray(np.clip(canvas + 0.5, 0, 255).astype(np.uint8)).save(root / "assets/ui/splash.png", optimize=True)
c = bg / 255.0
print("SPLASH bg Color(%.3f, %.3f, %.3f, 1)" % tuple(c))
