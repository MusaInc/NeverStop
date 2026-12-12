"""Survival-round summary from TLOG lines: per stage, eliminations, how many
uncredited (fell on their own), and when they went out."""
import json
import sys
from collections import defaultdict

agg = defaultdict(lambda: [0, 0, []])
for path in sys.argv[1:]:
    venue = "?"
    for line in open(path):
        if not line.startswith("TLOG "):
            continue
        e = json.loads(line[5:])
        if e["type"] == "round" and e.get("kind") != "race":
            venue = e["venue"] + (" (final)" if e.get("kind") == "final" else " (round 2)")
        if e["type"] == "eliminated" and venue != "?":
            a = agg[venue]
            a[0] += 1
            a[1] += e["by"] == -1
            a[2].append(round(e["t"]))
for v, (n, own, ts) in agg.items():
    ts.sort()
    print(f"{v}: {n} out, {own} on their own; median out at {ts[len(ts)//2] if ts else 0}s; first 30s: {sum(t < 30 for t in ts)}")
