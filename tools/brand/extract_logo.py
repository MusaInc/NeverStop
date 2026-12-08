"""Transparent variants of the supplied NEVER STOP logo (assets/brand/ns_logo_master.jpg).

The artwork is silver lettering and a red slash on near-black with fog and a
wet-road reflection. Nothing is redrawn: alpha comes from the pixels (silver =
brightness, red = how much red exceeds green/blue), colour is un-multiplied
from the black, and each piece is cropped to its own bounds.

  python tools/brand/extract_logo.py   (needs Pillow + numpy)
Writes assets/brand/ns_logo.png (full lock-up), ns_mark.png (NS),
ns_wordmark.png (NEVER STOP with its red rules), icon_1024.png (app icon).
"""
import sys, os
import numpy as np
from PIL import Image

root = os.path.join(os.path.dirname(__file__), "..", "..")
src = os.path.join(root, "assets/brand/ns_logo_master.jpg")
out = os.path.join(root, "assets/brand")
im = np.asarray(Image.open(src).convert("RGB")).astype(np.float32) / 255.0
H, W, _ = im.shape
r, g, b = im[..., 0], im[..., 1], im[..., 2]
lum = 0.2126 * r + 0.7152 * g + 0.0722 * b


def smooth(e0, e1, x):
    t = np.clip((x - e0) / (e1 - e0), 0.0, 1.0)
    return t * t * (3 - 2 * t)


# The fog behind the letters is at most ~0.13 luma; the silver is 0.45+.
a_silver = smooth(0.17, 0.40, lum)
a_red = smooth(0.10, 0.32, r - np.maximum(g, b))
alpha = np.maximum(a_silver, a_red)
# Fog wisps that clear the threshold here and there: keep faint alpha only
# close to the solid artwork (antialiased edges, the slash's glow).
solid = alpha > 0.6
near = solid.copy()
for _ in range(7):
    grown = near.copy()
    grown[1:] |= near[:-1]; grown[:-1] |= near[1:]
    grown[:, 1:] |= near[:, :-1]; grown[:, :-1] |= near[:, 1:]
    near = grown
alpha = np.where(near, alpha, 0.0)


def piece(y0, y1, name, pad=10):
    a = alpha[y0:y1].copy()
    a[a < 0.03] = 0.0
    ys, xs = np.nonzero(a > 0.08)
    if len(xs) == 0:
        print("empty", name); return
    x0, x1 = max(xs.min() - pad, 0), min(xs.max() + pad, W)
    ya, yb = max(ys.min() - pad, 0), min(ys.max() + pad, y1 - y0)
    a = a[ya:yb, x0:x1]
    c = im[y0:y1][ya:yb, x0:x1]
    # Un-multiply from black so the edges don't keep a dark fringe.
    col = np.clip(c / np.maximum(a[..., None], 1e-3), 0.0, 1.0)
    col = np.where(a[..., None] > 0.0, col, 0.0)
    rgba = np.dstack([col, a])
    Image.fromarray((rgba * 255 + 0.5).astype(np.uint8), "RGBA").save(os.path.join(out, name))
    print(name, rgba.shape[1], "x", rgba.shape[0], "from y", y0 + ya, "-", y0 + yb, "x", x0, "-", x1)


# Rows: the NS mark sits above ~y 700, the wordmark and its rules below it,
# the reflection starts ~y 830 (excluded).
rows = alpha[:, :].max(axis=1)
mark_rows = np.nonzero(rows[:700] > 0.5)[0]
word_rows = np.nonzero(rows[690:830] > 0.5)[0] + 690
print("mark rows", mark_rows.min(), mark_rows.max(), "word rows", word_rows.min(), word_rows.max())
piece(mark_rows.min() - 30, mark_rows.max() + 20, "ns_mark.png")
piece(word_rows.min() - 10, word_rows.max() + 10, "ns_wordmark.png", pad=6)
piece(mark_rows.min() - 30, word_rows.max() + 10, "ns_logo.png")
# App icon: the artwork itself, square, no transparency (App Store rule).
Image.open(src).convert("RGB").resize((1024, 1024), Image.LANCZOS).save(os.path.join(out, "icon_1024.png"))
print("icon_1024.png")
