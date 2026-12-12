"""Summary for tools/tourney_race_eval.sh: python3 tools/tourney_race_summary.py <dir> <label> <seeds...>"""
import json, sys, collections
d, label, seeds = sys.argv[1], sys.argv[2], sys.argv[3:]
tot_f, tot_s, fin = collections.Counter(), collections.Counter(), []
for s in seeds:
    lines = open(f"{d}/{label}_s{s}.log").read().splitlines()
    errs = sum(1 for l in lines if "SCRIPT ERROR" in l)
    ev = [json.loads(l[5:]) for l in lines if l.startswith("TLOG")]
    ends = [i for i, e in enumerate(ev) if e["type"] == "round_end"]
    ev = ev[:ends[0] + 1] if ends else ev   # round 1 only
    rnd = [e for e in ev if e["type"] == "round"]
    if not rnd:
        print(s, "no round"); continue
    segs = [x.split("/")[0] for x in rnd[0]["segs"]]
    f, st = collections.Counter(), collections.Counter()
    for e in ev:
        if e["type"] == "fall": f[segs[e["seg"]]] += 1
        if e["type"] == "stall": st[segs[e["seg"]]] += 1
    q = [round(e["t"]) for e in ev if e["type"] == "qualified" and e.get("t", 0) < 179.9]
    tot_f.update(f); tot_s.update(st); fin.append(len(q))
    print(f"seed {s}: finished in time {len(q)}/16  times {q}  falls {sum(f.values())} stalls {sum(st.values())}  errors {errs}")
    print(f"   course {' '.join(segs[1:-1])}")
print("falls by obstacle ", dict(tot_f.most_common()))
print("stalls by obstacle", dict(tot_s.most_common()))
print(f"TOTAL falls {sum(tot_f.values())} stalls {sum(tot_s.values())} finishers {fin}")
