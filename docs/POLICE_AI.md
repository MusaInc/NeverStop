# NEVER STOP — Police intelligence pass (2026-12-11/12, 3.4.0)

Owner brief: "Final Police Intelligence Overhaul": police that anticipate,
coordinate and adapt, hard because they are smart, not because they cheat,
without giving back the 3.4.0 performance work. Built on the existing
systems (PursuitDirector, AmbushPlanner, AIDriver); nothing that worked was
rebuilt.

## 1. Audit: what was there, and what was wrong with it

Already in place (kept): heat escalation with simulation tiers A/B/C and a
150-unit cap; one shared flow field to the player and one to a predicted
intercept point (no per-unit path-finding); the AmbushPlanner's forward
attacks (cut-off, pull-out, T-bone, oncoming) staged out of view, announced
and capped; PIT manoeuvres with velocity-matched aim; box-in slots round a
slow player; a cap on how many units may attack from behind at once;
spawning only out of view and never behind.

Weaknesses found:

| # | Finding | Effect |
|---|---|---|
| A1 | Every tactic gate compared `level()`, which is heat × 10 since the owner's rescale, so **all gates were open at heat 1**: random roadblocks every ~10–15 s, spikes and the helicopter from the first heat. | Heat changed counts, not behaviour. The helicopter gives every unit within 220 m sight of the player, so breaking line of sight never worked at any heat. |
| A2 | Roles fixed for life at dispatch. | A pursuer that fell 100 m behind stayed a pursuer, wasting a slot; no flanking, containment or reserve. |
| A3 | One intercept point (the straightest way on), shared by every interceptor. | Turning off made every interceptor wrong at once; they then drove to a point behind the player. |
| A4 | No read on the player at all. | NOS, drifting, U-turns, ramming and lapping the same blocks met the same response. |
| A5 | With the player slowed, every unit within reach converged (13 within 15 m in a traced run). | A sealed pile with no counterplay, and police wrecking each other in it. |
| A6 | Direct-chase corner-speed limit skipped targets more than ~150° off the nose. | A unit that overshot a sudden turn swung round flat out into the scenery. |
| A7 | No pause after a spin-out: the next attacker could hit a car that couldn't steer. | Chains of unavoidable hits. |
| T1 | Test 2e ("forward interception") failed ~half the runs. | Root cause: the test autopilot braked for every police car like a wall, got boxed in, and ambushes (correctly) don't stage against a crawling player, so few launched. |

## 2. What changed

### Player read (`src/ai/pursuit_intel.gd`, new)

Decaying counters sampled 4×/s, reset each chase, never saved:
NOS share, drift share (handbrake drift or > 25° slip), reversals (direction
turned > 130° within 3 s), rams the player dealt (their velocity into the
police car), circling (share of recent 80 m-cell entries that revisit a cell
from 15+ s earlier, with the loop's centre and radius), and route habits (the
lane the player took out of each lane lately). Scores fade within about a
minute, so the police adapt back.

### Adaptation (scaled by the heat's `adapt`, 0.3 at heat 1 → 1.0 at 5–6)

| The player… | The police… |
|---|---|
| lives on NOS | predict further ahead (route horizon ×1.35) and stage ambushes further out; flank points move out |
| drifts a lot | weight the turns in route prediction (×2.2) and favour pull-outs on the corner exit over T-bones |
| keeps turning round | hold reserves BEHIND the player (on the graph, out of view), so a U-turn runs into them |
| rams police | keep a wider following gap (×1.6) and start PITs by lining up alongside instead of nosing into the bumper |
| laps the same blocks | post containment units on the loop's exits (parked, lights on, visible) |
| repeats an escape route | weight that exit up at that junction (×2.6) in prediction |

### Tactical roles (`PursuitDirector._assign_roles`, once a second)

* **Flanker** — a unit that has lost touch (> 85 m behind, unseen 4 s) is
  sent down the *second*-likeliest predicted route instead of queuing in
  the tail (one shared flow field for all flankers, refreshed every 2 s).
  If the player passes the flank point or the flank makes contact, it
  rejoins as a pursuer ("failed flank → renewed chase").
* **Reserve** — units held on the road graph out of view (to the sides,
  or behind a player who keeps turning round), released when the player
  comes within 160 m or after 30 s; they stand in for losses.
* **Containment** — on the exits of a detected loop; released when the
  player is within 75 m or after 45 s.
* **Perimeter** — with the player slowed, only the box-in units and the
  paced attackers close in; the rest hold a ring on the exits (34 m at heat
  1 down to 17 m at heat 6).
* Interceptors whose target has ended up behind the player give it up at
  once and take the chase field.

### Heat (`PursuitDirector.TACTICS`)

| Heat | Adds |
|---|---|
| 1 | basic pursuit + ambushes; forgiving: 1.7 s spin-out grace, 2 s slow before a box-in, wide perimeter, weak adaptation |
| 2 | a flanker, a reserve; adaptation 0.55 |
| 3 | 2 flankers, 2 reserves, containment, occasional roadblocks, the helicopter |
| 4 | regular roadblocks with spikes, 3 containment posts |
| 5–6 | 3 flankers/reserves, 4 posts, full adaptation, shortest grace (0.7 s), tightest perimeter |

Numbers (units, physical cars, attackers) are unchanged: the owner's
heat-1-is-the-whole-city intensity stands.

### Driving and fairness

* Overshoot: a target more than ~150° off the nose caps speed at 6 m/s to
  turn round (A6).
* Spin-out grace: after the player spins, no unit may ram for the heat's
  grace (A7).
* Unchanged fairness rules: spawn/promotion only out of view and ≥ 45 m;
  ambushes announced ≥ 1.3 s before contact; no rubber-band in view.

## 3. Results

Measured with `tools/pursuit_styles.sh` (autopilot player, busts off, 60 s
runs, fixed 60 Hz, headless): 5 styles (default, casual, drifter, rammer,
slow) × heat 1 and 6 × seeds 5 and 11 = 20 runs per tree, before = dd6589c
(3.4.0 + eval harness, AI before this pass), after = this pass incl. the perimeter ring. Raw files in
build/ai/cmp, table via `python3 tools/pursuit_compare.py build/ai/cmp/before build/ai/cmp/after2`.

| Mean per 60 s run | before | after |
|---|---|---|
| would-be busts (lower = player gets out of more stops) | 39.3 | 34.0 |
| touches on the player | 21.2 | 25.3 |
| spins / PITs landed | 2.9 / 2.5 | 3.5 / 2.8 |
| ambushes launched | 2.8 | 3.3 |
| police hitting police | 4.0 | 4.1 |
| police self-wrecks | 1.5 | 1.6 |
| first would-be bust (s) | 20.9 | 19.6 |

Reading: the police land more hits and more PITs while the number of
would-be busts falls (the perimeter leaves gaps instead of a sealed pile).
At heat 6 touches rose 18 → 27 and PITs 2.5 → 3.3; at heat 1 would-be busts
fell 37 → 31. The default style saw spins 2.5 → 5.0 and PITs 1.8 → 4.8.

Caveats, honestly: 4 runs per style/heat is a small sample and per-run
variance is large; the autopilot spends most of every run boxed in
(0.3–0.4 km covered per minute), so these numbers describe close-quarters
fighting far more than open-road chasing, and the nos/erratic/looper styles
were not in the paired set (they ran once, in build/ai/after_*). Not
play-tested on a device.

## 4. Performance

Same 20 runs (headless, so script and physics cost only, no rendering):

| | before | after |
|---|---|---|
| frame avg / p95 (ms) | 22.6 / 34.4 | 18.8 / 24.7 |
| scripts avg / p95 (ms) | 12.6 / 20.4 | 10.5 / 14.1 |

The after tree is not slower. The two sets ran at different times on a
shared VPS, so the improvement is not claimed as a gain from this pass.
New per-unit work is cheap by construction: roles are re-assigned once a
second, the flank field is one shared field refreshed every 2 s, PursuitIntel
samples 4×/s, and the ring state is a direct target (no path-finding).

## 5. Tests

Unit suite 66/66; game suite 27/28 on the ring tree (build/audit/ring_tests.log).
The one failure was the new test 2k's erratic half ("turning round is
noticed", reverse peak 0.00): it relied on the autopilot turning round, which
it can't do while boxed in at heat 4. The test now drives the U-turns itself
(a shuttle up and down one lane, turning every 6 s), as it already did for the
looper; 2k then passed 2 of 2 (build/audit/t2k_1.log, t2k_2.log). 3.4.0 went to
TestFlight from 04bbcfe (run 48898192437, green) before this test-only fix.

## 6. Limitations

* No device play-test yet: feel (fairness of the ring, how readable the
  flankers and containment posts are) needs the owner on an iPhone.
* The evaluation autopilot is poor at escaping, so it can't show whether a
  skilled player now finds the police smarter on open roads; it mostly
  measures close-quarters fighting.
* Shuttling up and down one street also reads as circling (circle 1.0 in
  test 2k's erratic run), so containment posts go up for it as if it were a
  loop.
* Adaptation counters reset each chase by design; nothing is learned
  across sessions.
* Game tests 2e/2h/z were already flaky before this pass (random traffic
  and police); rerun before blaming the AI.
