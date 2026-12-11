"""Summary table for tools/pursuit_styles.sh: one row per style x heat x seed."""
import glob, os, re, sys

label = sys.argv[1]
rows = []
for f in sorted(glob.glob(f"build/ai/{label}_*_h*_s*.txt")):
    m = re.match(rf".*/{re.escape(label)}_(.+)_h(\d+)_s(\d+)\.txt$", f)
    if not m:
        continue
    t = open(f).read()
    g = lambda pat, d="-": (re.search(pat, t) or [None, d])[1]
    rows.append([m[1], m[2], m[3],
                 g(r"first bust (-?\d+) s"), g(r"would-bust (\d+)"), g(r"contacts (\d+)"), g(r"touches (\d+)"), g(r"spins (\d+)"), g(r"pits (\d+)"),
                 g(r"self-wrecks (\d+)"), g(r"within 25 m (\d+)%"), g(r"nearest avg (\d+) m"),
                 g(r"windshield (\d+)%"), g(r'"launched": (\d+)'), g(r"top (\d+) km/h"), g(r"dist ([\d.]+) km"),
                 g(r"scripts \(profiled\) ms: avg ([\d.]+)"), g(r"frame \(wall\) ms: avg ([\d.]+)"),
                 str(t.count("SCRIPT ERROR"))])
hdr = ["style", "heat", "seed", "1st_bust", "wouldbust", "contacts", "touches", "spins", "pits", "selfwreck", "near25%", "nearest",
       "windshld%", "ambush", "top", "km", "script_ms", "frame_ms", "errors"]
w = [max(len(str(r[i])) for r in rows + [hdr]) for i in range(len(hdr))]
print("  ".join(h.ljust(w[i]) for i, h in enumerate(hdr)))
for r in rows:
    print("  ".join(str(c).ljust(w[i]) for i, c in enumerate(r)))
