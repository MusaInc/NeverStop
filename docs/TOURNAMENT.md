# Sky Tournament

24 drivers, three rounds on game-show stages above the clouds, one crown.
Replaced Rooftop Rumble in 3.3.0. Entirely offline: the other 23 drivers
are AI. The code is laid out so that online play can be added later without
rewriting the rounds (see *Multiplayer seam* below).

## Rounds

| Round | Stage | Entrants | Rule | Through |
|---|---|---|---|---|
| 1 | Obstacle race (`TourneyRace`) | 24 | First 16 over the finish line qualify (time limit 3:00; at the limit the furthest along fill any places left) | 16 |
| 2 | Survival (`TourneySurvival`: Tile Drop or Spin Out) | 16 | Last 8 on the stage qualify (sudden death at 70 s; at 2:40 the lowest drop out) | 8 |
| Final | Survival (the other stage, harder) | 8 | Last car standing wins (sudden death at 55 s) | 1 |

Each tournament draws a sky (sunset, dusk or night; clear weather), a course
and the order of the two survival stages from its seed. The city's own time
and weather are put back afterwards.

### Race course
Start grid (24 slots, 4 abreast), then six obstacles drawn from nine, with a
short run deck (a checkpoint, sometimes with boost chevrons) before each one,
gentle bends (±26°) between, and the finish arch. The jump is never first or
last. Hammers, turntables and the bridges are never first either: the first
obstacle has to take all 24 cars at once.

| Obstacle | What it does |
|---|---|
| Spin Cycle | Three turntables in a row; you cross between them at the neck in the middle |
| Hammer Time | Three pendulum hammers swinging across a railed deck; a full-speed hit hops the rail |
| The Sweeper | A round deck with a kerb and one or two spinning bars |
| Gatecrashers | Four rows of sliding blocks; find the gap |
| Crumble Floor | Tiles shake and fall after you touch them, back after 6 s |
| See-Saws | Three slick tilting platforms |
| Shifty Bridges | Two planks shuttling side to side across a gap |
| Blink Floor | Tiles that vanish and come back in a rolling pattern (warned before they go) |
| Leap of Faith | A run-up that sets everyone to the same take-off speed, a kicker and an 18 m gap |

A fall puts you back at your last checkpoint (the run deck before the
obstacle). Bots that make no progress for 7 s are put back too.

### Survival stages
- **Tile Drop**: three floors of hex tiles, 13 m apart, each with a low
  kerb. A tile wears while a car sits on it (0.75 s of contact, darker and
  redder as it goes), then shakes and drops. Driving through is safe for a
  while; stopping is not. Fall through the bottom floor and you're out. Tiles
  hold for 2.5 s after GO. Sudden death wears tiles faster and crumbles random
  ones.
- **Spin Out**: a disc with a sweeper bar, a second bar from 30 s, the rim
  sectors (each with a kerb) dropping away on a schedule, and the bars
  speeding up. Sudden death brings the drops forward.

Nothing on a survival stage moves or wears before GO.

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
