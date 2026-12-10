#!/usr/bin/env python3
"""NEVER STOP App Store campaign: genuine game frames -> finished store art.

  PYTHON=~/.cache/ns-pillow/bin/python  (needs Pillow)
  tools/store_campaign.py [iphone69|ipad13|all]

Reads store/campaign.json: for each shot, the raw capture per device (under
store/screenshots/raw/<device>/) and its headline. Writes
  store/screenshots/<device>/NN_<slug>.png   finished (headline + mark)
  store/screenshots/clean/<device>/NN_<slug>.png  the frame alone, same size
The frame itself is never retouched beyond a crop to the exact store size and
a dark vignette behind the type: every pixel of the game is the game.
Type: Saira wide italic (the logo's stance, the game's display face), the
red slash from the menus, the NS logo cut-out.
"""
import json
import os
import re
import sys

from PIL import Image, ImageDraw, ImageFilter, ImageFont

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SIZES = {"iphone69": (2868, 1320), "ipad13": (2752, 2064)}
RED = (236, 10, 16)  # the logo slash (2026-12-10 artwork)
WHITE = (243, 244, 246)
SILVER = (213, 217, 222)
SAIRA_IT = os.path.join(ROOT, "assets/fonts/saira/Saira-Italic-VF.ttf")
SAIRA_CN = os.path.join(ROOT, "assets/fonts/saira/SairaCondensed-Bold.ttf")


def font(size, weight=800, width=112):
    f = ImageFont.truetype(SAIRA_IT, size)
    f.set_variation_by_axes([weight, width])
    return f


def cover(img, w, h, focus=(0.5, 0.5)):
    """Scale to cover w x h, crop round the focus point (fractions)."""
    s = max(w / img.width, h / img.height)
    im = img.resize((round(img.width * s), round(img.height * s)), Image.LANCZOS)
    x = min(max(0, round(im.width * focus[0] - w / 2)), im.width - w)
    y = min(max(0, round(im.height * focus[1] - h / 2)), im.height - h)
    return im.crop((x, y, x + w, y + h))


def vignette(w, h, side, strength):
    """Dark gradient under the type: side = 'left' | 'top' | 'bottom'."""
    import numpy as np
    xs = np.arange(w, dtype=np.float32)[None, :].repeat(h, 0)
    ys = np.arange(h, dtype=np.float32)[:, None].repeat(w, 1)
    if side == "left":
        t = 1.0 - xs / (w * 0.62)
    elif side == "top":
        t = 1.0 - ys / (h * 0.50)
    else:
        t = (ys - h * 0.50) / (h * 0.50)
    t = np.clip(t, 0.0, 1.0)
    return Image.fromarray((255 * strength * t * t * (3 - 2 * t)).astype("uint8"), "L")


def slash(draw, x, y, h, w):
    # The menus' red slash: a slanted bar, leaning like the italic.
    lean = h * 0.32
    draw.polygon([(x + lean, y), (x + lean + w, y), (x + w, y + h), (x, y + h)], fill=RED)


def load_raw(dev, ref):
    """A dict names a per-device render; a string is the 4:3 iPad render
    (clean scenes), cropped for the iPhone."""
    f = ref[dev] if isinstance(ref, dict) else ref
    d = dev if isinstance(ref, dict) else "ipad13"
    return Image.open(os.path.join(ROOT, "store/screenshots/raw", d, f)).convert("RGB")


def compose(dev, shot, n):
    W, H = SIZES[dev]
    if shot.get("triptych"):
        frames = [load_raw(dev, r) for r in shot["triptych"]]
        gap = round(W * 0.006)
        pw = (W - 2 * gap) // 3
        frame = Image.new("RGB", (W, H), (5, 6, 7))
        for i, im in enumerate(frames):
            frame.paste(cover(im, pw, H), (i * (pw + gap), 0))
    else:
        frame = cover(load_raw(dev, shot["raw"]), W, H, tuple(shot.get("focus", [0.5, 0.5])))
    slug = re.sub(r"[^a-z0-9]+", "_", shot["headline"].lower()).strip("_")
    name = f"{n:02d}_{slug}.png"
    clean_dir = os.path.join(ROOT, "store/screenshots/clean", dev)
    os.makedirs(clean_dir, exist_ok=True)
    frame.save(os.path.join(clean_dir, name), optimize=True)
    if shot.get("band"):
        return band(dev, shot, frame, name)

    side = shot.get("side", "left")
    unit = H if dev == "iphone69" else H * 0.72      # type scale per device
    art = frame.copy()
    shade = Image.new("RGB", (W, H), (5, 6, 7))
    art = Image.composite(shade, art, vignette(W, H, side, shot.get("shade", 0.82)))
    d = ImageDraw.Draw(art)
    margin = round(unit * 0.085)

    logo = Image.open(os.path.join(ROOT, "assets/brand/ns_logo.png")).convert("RGBA")
    if shot.get("hero"):
        # Shot 1: the logo is the headline.
        lw = round(W * (0.40 if dev == "iphone69" else 0.50))
        lg = logo.resize((lw, round(logo.height * lw / logo.width)), Image.LANCZOS)
        art.paste(lg, (margin, round(H * 0.5 - lg.height * 0.62)), lg)
        sub = font(round(unit * 0.040), 600, 125)
        d.text((margin + round(lw * 0.06), round(H * 0.5 + lg.height * 0.45)), shot["sub"].upper(), font=sub, fill=SILVER)
    else:
        size = round(unit * shot.get("scale", 0.105))
        f = font(size)
        lines = shot["headline"].split("\\n") if "\\n" in shot["headline"] else wrap(shot["headline"], f, W * 0.50)
        lh = round(size * 1.02)
        block = lh * len(lines)
        y0 = margin if side == "top" else (H - margin - block - round(unit * 0.03) if side == "bottom" else round(H * 0.42 - block / 2))
        bar_w = round(size * 0.16)
        slash(d, margin, y0 + round(size * 0.12), block - round(size * 0.10), bar_w)
        tx = margin + bar_w + round(size * 0.42)
        for i, line in enumerate(lines):
            d.text((tx, y0 + i * lh), line, font=f, fill=WHITE)
        if shot.get("sub"):
            sf = ImageFont.truetype(SAIRA_CN, round(unit * 0.036))
            d.text((tx + 4, y0 + block + round(unit * 0.022)), shot["sub"].upper(), font=sf, fill=SILVER)
        # The mark, small, opposite corner from the type.
        mw = round(W * (0.085 if dev == "iphone69" else 0.11))
        mk = logo.resize((mw, round(logo.height * mw / logo.width)), Image.LANCZOS)
        mx = W - margin - mw
        my = H - margin - mk.height if side == "top" else margin
        art.paste(mk, (mx, my), mk)
    out = os.path.join(ROOT, "store/screenshots", dev)
    os.makedirs(out, exist_ok=True)
    art.save(os.path.join(out, name), optimize=True)
    print(dev, name)


def band(dev, shot, frame, name):
    """HUD shots: the frame inset whole (HUD uncovered), the headline in a
    band above it, over a blurred, darkened copy of the same frame."""
    W, H = SIZES[dev]
    unit = H if dev == "iphone69" else H * 0.72
    bg = frame.resize((W // 8, H // 8)).filter(ImageFilter.GaussianBlur(6)).resize((W, H), Image.BICUBIC)
    art = Image.blend(bg, Image.new("RGB", (W, H), (5, 6, 7)), 0.72)
    top = round(H * (0.205 if dev == "iphone69" else 0.17))
    pad = round(H * 0.035)
    ih = H - top - pad
    iw = round(ih * W / H)
    inset = frame.resize((iw, ih), Image.LANCZOS)
    x0 = (W - iw) // 2
    # Hairline steel edge round the frame.
    d = ImageDraw.Draw(art)
    d.rectangle((x0 - 2, top - 2, x0 + iw + 1, top + ih + 1), outline=(42, 46, 52), width=2)
    art.paste(inset, (x0, top))
    size = round(unit * 0.088)
    f = font(size)
    tw = f.getlength(shot["headline"])
    bar_w = round(size * 0.16)
    total = bar_w + round(size * 0.42) + tw
    tx0 = round((W - total) / 2)
    ty = round((top - size * 1.1) / 2)
    slash(d, tx0, ty + round(size * 0.14), round(size * 0.92), bar_w)
    d.text((tx0 + bar_w + round(size * 0.42), ty), shot["headline"], font=f, fill=WHITE)
    logo = Image.open(os.path.join(ROOT, "assets/brand/ns_logo.png")).convert("RGBA")
    mw = round(W * (0.06 if dev == "iphone69" else 0.075))
    mk = logo.resize((mw, round(logo.height * mw / logo.width)), Image.LANCZOS)
    art.paste(mk, (W - x0 - mw, round((top - mk.height) / 2)), mk)
    out = os.path.join(ROOT, "store/screenshots", dev)
    os.makedirs(out, exist_ok=True)
    art.save(os.path.join(out, name), optimize=True)
    print(dev, name, "(band)")


def wrap(text, f, maxw):
    words, lines, cur = text.split(), [], ""
    for w in words:
        t = (cur + " " + w).strip()
        if cur and f.getlength(t) > maxw:
            lines.append(cur)
            cur = w
        else:
            cur = t
    return lines + [cur]


def main():
    which = sys.argv[1] if len(sys.argv) > 1 else "all"
    spec = json.load(open(os.path.join(ROOT, "store/campaign.json")))
    for dev in SIZES:
        if which not in ("all", dev):
            continue
        out = os.path.join(ROOT, "store/screenshots", dev)
        for d in (out, os.path.join(ROOT, "store/screenshots/clean", dev)):
            if os.path.isdir(d):
                for f in os.listdir(d):
                    if f.endswith(".png"):
                        os.remove(os.path.join(d, f))
        for n, shot in enumerate(spec["shots"], 1):
            compose(dev, shot, n)


if __name__ == "__main__":
    main()
