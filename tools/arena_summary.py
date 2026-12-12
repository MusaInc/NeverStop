"""Summarise tools/arena_eval.sh logs: knockouts, self-falls, follow-offs
(the hitter going over the edge within 0.6 s of its victim), match length."""
import re
import sys

ko = re.compile(r"^KO (\S+) t=([\d.]+) by (\S+)")
tot = selff = follow = 0
lengths = []
for path in sys.argv[1:]:
    rows = [(m[1], float(m[2]), m[3]) for m in (ko.match(l) for l in open(path)) if m]
    if any("SCRIPT ERROR" in l for l in open(path)):
        print(path, "SCRIPT ERROR")
    tot += len(rows)
    selff += sum(1 for r in rows if r[2] == "-")
    for i, (who, t, by) in enumerate(rows):
        for who2, t2, _ in rows[i + 1:]:
            if t2 - t > 0.6:
                break
            if who2 == by:
                follow += 1
    if rows:
        lengths.append(rows[-1][1])
    print(f"{path}: {len(rows)} KOs, end {rows[-1][1] if rows else 0:.0f}s")
print(f"TOTAL {tot} KOs | self-falls {selff} | follow-offs {follow} | mean match {sum(lengths)/max(1,len(lengths)):.0f}s")
