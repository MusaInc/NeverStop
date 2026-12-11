"""Compare two tools/pursuit_styles.sh runs: means by heat and by style.
   python3 tools/pursuit_compare.py <dirA>/<labelA> <dirB>/<labelB>"""
import glob, re, sys, statistics as st

def load(prefix):
    rows = []
    for f in glob.glob(f"{prefix}_*_h*_s*.txt"):
        m = re.match(r".*_(\w+)_h(\d+)_s(\d+)\.txt$", f)
        t = open(f).read()
        if "BENCH police" not in t:
            continue
        g = lambda pat: float((re.search(pat, t) or [None, "nan"])[1])
        hb = re.search(r"hit by \{([^}]*)\}", t)
        pol = 0.0
        if hb:
            mm = re.search(r'"police": (\d+)', hb[1])
            pol = float(mm[1]) if mm else 0.0
        fb = g(r"first bust (-?\d+) s")
        rows.append({"style": m[1], "heat": int(m[2]),
            "first_bust": 60.0 if fb < 0 else fb, "would_bust": g(r"would-bust (\d+)"),
            "touches": g(r"touches (\d+)"), "spins": g(r"spins (\d+)"), "pits": g(r"pits (\d+)"),
            "police_selfwreck": g(r"self-wrecks (\d+)"), "police_hits_police": pol,
            "near25": g(r"within 25 m (\d+)%"), "windshield": g(r"windshield (\d+)%"),
            "ambush": g(r'"launched": (\d+)'), "km": g(r"dist ([\d.]+) km"),
            "script_ms": g(r"scripts \(profiled\) ms: avg ([\d.]+)"),
            "errors": float(t.count("SCRIPT ERROR"))})
    return rows

A, B = load(sys.argv[1]), load(sys.argv[2])
keys = ["first_bust", "would_bust", "touches", "spins", "pits", "police_selfwreck", "police_hits_police", "near25", "windshield", "ambush", "km", "script_ms", "errors"]
def mean(rows, k):
    v = [r[k] for r in rows if r[k] == r[k]]
    return st.mean(v) if v else float("nan")
def table(group):
    vals = sorted({r[group] for r in A + B})
    print(f"\n### by {group}  (before -> after; {len(A)} / {len(B)} runs)\n")
    print("| " + group + " | " + " | ".join(keys) + " |")
    print("|" + "---|" * (len(keys) + 1))
    for v in vals:
        a = [r for r in A if r[group] == v]; b = [r for r in B if r[group] == v]
        print(f"| {v} | " + " | ".join(f"{mean(a,k):.1f} → {mean(b,k):.1f}" for k in keys) + " |")
table("heat"); table("style")
print("\n### all\n")
print(" | ".join(f"{k} {mean(A,k):.2f} → {mean(B,k):.2f}" for k in keys))
