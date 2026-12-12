# Sky Tournament

24 drivers, three rounds on steel sky circuits above the city, one crown.
Replaced Rooftop Rumble in 3.3.0. Entirely offline: the other 23 drivers
are AI. The code is laid out so that online play can be added later without
rewriting the rounds (see *Multiplayer seam* below).

## Rounds

| Round | Stage | Entrants | Rule | Through |
|---|---|---|---|---|
| 1 | Obstacle race (`TourneyRace`) | 24 | First 16 over the finish line qualify (time limit 3:00; at the limit the furthest along fill any places left) | 16 |
| 2 | Survival (`TourneySurvival`: Meltdown or Spin Out) | 16 | Last 8 on the stage qualify (sudden death at 70 s; at 2:40 the lowest drop out) | 8 |
| Final | Survival (the other stage, harder) | 8 | Last car standing wins (sudden death at 55 s) | 1 |

## Look (2026-12-12)
The stages wear NEVER STOP's own street-racing look, not a pastel game show
(the first version read as a copy of another game): graphite steel decks
with an asphalt grain, plate seams and painted markings, red-and-white
kerbs, gunmetal fascias with LED strips, hazard paint (amber/black,
red/white) on anything that moves or blocks the way, and floodlight towers
rising out of the drop. `TourneyKit` keeps its old colour names (PINK,
LEMON, ...) but they now hold the brand palette (comment on each); `GO` is
the green for start lights and "qualified". Obstacles were renamed to fit:
the code's `kind` ids are unchanged.

Each tournament draws a sky (sunset, dusk or night; clear weather), a course
and the order of the two survival stages from its seed. The city's own time
and weather are put back afterwards.

### Race course
Start grid (24 slots, 4 abreast), then six obstacles drawn from ten, with a
short run deck (a checkpoint, sometimes with boost chevrons) before each one,
gentle bends (±26°) between, and the finish arch. The jump is never first or
last. Wrecking Crew, Turntables, the bridges and Tyre Run are never first either: the first
obstacle has to take all 24 cars at once.

| Obstacle (`kind`) | What it does |
|---|---|
| Turntables (`spin`) | Three turntables in a row; you cross between them at the neck in the middle |
| Wrecking Crew (`hammer`) | Three steel wrecking drums swinging across a railed deck; a full-speed hit hops the rail |
| Crane Sweep (`sweep`) | A round deck with a kerb and one or two hazard-striped booms turning |
| Roadblock (`gates`) | Four rows of sliding barrier boards; find the gap |
| Collapse (`crumble`) | Plates shake and fall after you touch them, back after 6 s |
| Tilt Deck (`tilt`) | Three slick tilting platforms |
| Shifting Lanes (`bridge`) | Two planks shuttling side to side across a gap |
| Blackout (`blink`) | Panels that switch off and come back in a rolling pattern (warned before they go) |
| The Gap (`jump`) | A run-up that sets everyone to the same take-off speed, a kicker and an 18 m gap |
| Tyre Run (`strike`) | Four lanes, one giant truck tyre rolling back down each (spread evenly, so one lane is always clear); a hit throws you back and sideways |

A fall puts you back at your last checkpoint (the run deck before the
obstacle). Bots that make no progress for 7 s are put back too.

### Survival stages
- **Meltdown**: three floors of steel hex plates, 13 m apart, each with a
  low kerb. A plate heats while a car is on it (dull red to orange as it
  goes, white-hot just before), then shakes and drops. Driving through is safe for a
  while; stopping is not. Fall through the bottom floor and you're out. Tiles
  hold for 2.5 s after GO. Sudden death wears tiles faster and crumbles random
  ones.
- **Spin Out**: a disc with a sweeper bar, a second bar from 30 s, the rim
  sectors (each with a kerb) dropping away on a schedule, and the bars
  speeding up. Sudden death brings the drops forward.

Nothing on a survival stage moves or wears before GO.

### How bots run the course (2026-12-12 pass)
Each obstacle's `advise()` gives a bot a line and a speed cap. The rules
that made round 1 finish properly (all 16 places by crossing the line, not
the time limit):
- **Wait short, then commit.** Timed obstacles (Roadblock, Wrecking Crew, The
  Sweeper) stop a bot short of the danger with room to steer, and never stop
  it inside the danger: a car that can't stop in time commits at speed.
- **Judge at the crossing speed**, speeding up from the speed the bot has
  (`HammerSeg.arrival`), never at a waiting car's crawl (that deadlocked).
- **Line up early.** Roadblock rows precompute their good lines (gaps open
  and shut about fixed centres); a stopped car can't move sideways.
- **Impatience.** No bot waits more than ~2.5–4 s for a perfect gap.
- The previous deck asks the next obstacle with the real distance left, so
  timing starts before the bot arrives.
- Waiting on purpose counts at 0.3× toward the 7 s stall reset, and the
  stall check measures progress from the last respawn (`Racer.stall_s`), not
  from the furthest point ever reached (bots were reset again and again).

Hammer heads only hit a car when they are low enough to meet it (at the ends
of the swing they pass overhead; they used to knock cars off from 4–8 m up).

Evaluate with `tools/tourney_race_eval.sh <label> ["seeds"]`: falls and stall
resets per obstacle and qualifying times for round 1. `TOURNEY_DEBUG=<kind>`
prints every bot on that obstacle once a second. Bots use randomness, so the
same seed doesn't replay exactly: compare several seeds.

## Flow
`Tournament.Phase`: LOBBY (matchmaking: the field joins, your card; READY
skips) → INTRO (flyover, round card) → COUNTDOWN (start lights) → RUNNING →
ROUND_OVER (qualified and eliminated) → next round, or CHAMPION (crown,
orbit, confetti) → results.

Qualified or eliminated mid-round: you spectate (‹ › to change driver,
RESULTS to leave once you're out). If you're out before the final, the rest of
the tournament is decided quickly (skill-weighted) so the results can name
the champion.

## Drivers
`TourneyRoster.deal(seed, ...)`: you plus 23 bots, each with a generated
gamer tag (no repeats in a field), level, badge, colour, car, paint and a
personality:

| Persona | Pace | Nerve | Rough | Focus |
|---|---|---|---|---|
| Racer | 1.0 | 0.65 | 0.25 | 0.85 |
| Bully | 0.9 | 0.7 | 0.95 | 0.6 |
| Careful | 0.78 | 0.2 | 0.1 | 0.95 |
| Showboat | 0.95 | 0.95 | 0.45 | 0.55 |
| Steady | 0.86 | 0.45 | 0.3 | 0.8 |
| Wildcard | 1.0 | 1.0 | 0.7 | 0.35 |
| Rookie | 0.8 | 0.5 | 0.2 | 0.45 |

Pace scales cruising speed; nerve is how close they cut timing obstacles;
rough is how often they shove (and how hard their hits land); focus is how
well they read the stage. Skill (0.25–0.97, rookies capped at 0.5) scales
all of it. Each stage gives bots advice (`advise()`): a target point and a
speed cap.

## Profile and rewards
`SaveData.data["tourney"]`: name (3–16 letters, digits, `_` or `-`), badge
(12, drawn as vectors), colour (8), XP and level (level 2 at 1,000 XP, each
level 120 XP more than the last, up to 99), and stats: played, crowns,
finals, rounds qualified, knockouts, falls, best finish, best round, win
streak. Edited on the Driver Profile screen (Maps → Driver profile, or
Career).

Per tournament: tournament XP 120 + 260 per round cleared + 60 per knockout
+ 900 for the crown; cash 150 + 250 per round + 40 per knockout + 1,500 for
the crown, plus the run score / 40 as in every mode. Score (career XP) comes
from QUALIFIED (800 + 400 per round, more for a high place), KNOCKOUT (600)
and SKY CHAMPION (5,000).

## Multiplayer seam
- Every car is driven by a `Tournament.Controller`: `LocalCtl` (this
  device's input), `BotCtl` (AI), or `RemoteCtl` (applies the newest
  snapshot `{t, xf, vel, steer, throttle, brake}` pushed from the network and
  lets physics carry it in between). Offline, there are no remote ones.
- Every stage moves as a pure function of the round clock and the seed
  (`TourneyRace.t`, `TourneySurvival.t`), so a client given the seed and the
  clock draws the same course and the same obstacle positions.
- Everything that happens is appended to `Tournament.events` and emitted on
  `logged`: `lobby` (seed, sky, field), `round` (kind, venue, seed, course),
  `countdown`, `go`, `fall`, `qualified`, `eliminated` (place, who got the
  knockout), `sudden`, `round_end`, `champion`. A host would broadcast this
  stream and clients would apply it; `--tlog` prints it.
- Roster entries carry `kind` (`local` / `bot` / `remote`).

## Testing
- `game_tests.gd` `test_9g_sky_tournament`: field, determinism, grid on the
  deck, held until GO, fall → checkpoint, survival slots (no stacking),
  arenas still until GO, not over in 8 s, clean-up.
- Bot playthroughs: `godot --headless --fixed-fps 60 res://scenes/main.tscn --
  --play --bot --mode=tournament --quick --seed=N --tlog --tlog-all
  --quit-after=420` (`--round=1|2` jumps ahead; `TOURNEY_DEBUG=1` prints
  survival floors and tiles each second).
