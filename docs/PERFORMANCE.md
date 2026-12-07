# Performance

## Pursuit pass before/after (2026-12-07)

Same scenarios, same seed (5), same autopilot, run back-to-back on the
otherwise idle VPS (8 vCPU, no GPU): `tools/bench_suite.sh <label>` in the
2.0.1 tree ("before") and `pursuit-pass` ("after"). The autopilot drives the
car through the same city but the chases diverge (the police behave
differently now), so the runs are like-for-like scenarios, not identical
frames. CPU = headless (scripts + Jolt + audio + UI, no rendering).

| Scenario | | Frame avg | p95 | p99 | worst | frames > 33 ms / > 100 ms |
|---|---|---|---|---|---|---|
| cpu_heat1 (90 s, heat 1→6, rapid travel) | before | 21.8 ms | 28.3 | 32.0 | 165 | 15 / 2 |
| | after | 19.6 ms | 25.7 | 28.7 | 39 | 0 / 0 |
| cpu_swarm (60 s, extreme pursuit, pile-ups) | before | 21.5 ms | 26.9 | 33.8 | 160 | 11 / 3 |
| | after | 20.5 ms | 26.2 | 28.8 | 36 | 0 / 0 |

Render runs (Mobile renderer on **software** Vulkan under Xvfb – the frame
times are meaningless for a phone; counts and memory are comparable):

| Scenario | | Draw calls avg (max) | Primitives avg (max) | Video / texture mem |
|---|---|---|---|---|
| render_cold (40 s from a cold start, heat 1) | before | 909 (1108) | 2.61 M (3.39 M) | 562 / 297 MB |
| | after | 796 (1156) | 1.62 M (2.17 M) | 536 / 297 MB |
| render_swarm (40 s, extreme pursuit) | before | 742 (1068) | 1.92 M (2.49 M) | 543 / 296 MB |
| | after | 877 (1091) | 1.81 M (2.29 M) | 536 / 296 MB |

Same frame, same camera, toggling one thing at a time (`--census=20`,
`tools/render_census.gd`, swarm at 20 s): everything 2.59 M primitives /
1126 draws before → 1.90 M / 931 after. The sun's shadow pass was 1.27 M
primitives / 388 draws, of which other cars' full bodies were 1.07 M / 241;
with shadow proxies the vehicle shadows are ~0.1 M / 56. The swarm average
draw-call rise above is most likely route variance (on average 7.9 police
ahead of the camera vs 2.6 before – more cars in view); the census is the
controlled comparison.

Cold start (world + road graph build): 12.8 → 12.5 s headless (unchanged
work; noise). Both trees show one 2–3 s frame 13–18 s into the render runs
(software Vulkan pipeline compiles – check on device).

What changed, biggest first:
1. **Dents** were ~16–20 ms of GDScript in the frame of each impact (the
   pile-up stutter); now a worker computes them on private copies and the
   main thread swaps arrays in (~0.2 ms + ~2 ms a frame later).
2. **First dent / torn panel of a car model** built the model's dent cache
   inline: 50–110 ms. Now always off-thread (the panel comes off ~0.1 s
   later); your car's and the police bodies are pinned in the cache, which
   traffic used to evict (an ~85 ms hitch on your next crash).
3. **Panel extraction** (~30 ms) on a worker.
4. **Flow fields** (1.1 ms every frame, time-sliced) on a worker: director
   3.8 → 2.6 ms/frame.
5. **Shadows**: other cars cast from a two-box proxy (24 triangles).
6. **LOD bias** per quality preset (`mesh_lod_threshold` Low 3 / Medium 2 /
   High 1.25 px).

Still the biggest CPU costs (swarm, ms/frame): director 2.6 (per-unit
updates 1.5), car physics 2.3, civilians 2.1. Not touched this pass.

**Device-only checks**: real fps/thermals on iPhone and iPad, GPU time of
the shadow pass with proxies, shader/pipeline hitches on Metal, worker
threads on a 6-core phone (dents/fields assume a free core).

## What has actually been measured (2026-11-06)

CPU cost of a whole frame (scripts + Jolt physics + audio mixing + UI logic),
headless, `--fixed-fps 60`, on the development VPS (AMD EPYC 9645, 8 vCPU).
**No rendering is included** (headless) and **nothing has been measured on an
iPhone** – the VPS has no device and no GPU.

| Scenario (60 s, autopilot) | Quality | Physical police (max) | Units in pursuit (max) | Frame avg | p95 | p99 | worst |
|---|---|---|---|---|---|---|---|
| Heat 1–2 | Medium | 2 | 4 | 5.8 ms | 8.3 | 10.7 | 15.3 |
| Heat 4 | Medium | 7 | 14 | 8.4 ms | 12.2 | 13.6 | 18.2 |
| Heat 8 swarm | Low | 8 | 43 | 7.4 ms | 10.8 | 12.6 | 17.5 |
| Heat 8 swarm | Medium | 12 | 48 | 8.3 ms | 11.7 | 13.6 | 18.4 |
| Heat 8 swarm | High | 16 | 47 | 8.9 ms | 12.6 | 15.0 | 22.1 |

Reproduce: `godot --headless --fixed-fps 60 res://scenes/main.tscn -- --play --bot --scenario=swarm --bench --quit-after=60 --quality=1 --save=user://scratch_save.json`
(prints `BENCH` lines and a per-section `PROF` breakdown).

A phone CPU core is slower than this server's and rendering comes on top, so
these numbers are an upper bound on what the simulation *needs*, not a device
frame rate. They do show the cost scales with the physical-car budget, not
with the size of the pursuit.

## Budgets that keep it flat
- **Simulation tiers**: only `cars_near` (Low 8 / Medium 12 / High 16) police
  are physical; the rest move along the road graph as points and are promoted
  out of view when they get close. Distant cars are demoted.
- **Shared routing**: one flow field to the player and one to the intercept
  point serve every unit, computed in ~1 ms slices (`RoadNet.FieldJob`).
  Before slicing, each recompute was a ~22 ms hitch twice a second.
- **AI**: tier-B units decide 5×/s; whiskers 10×/s.
- **Pools**: police cars per kind, civilians (14/22/30 by quality),
  particles (MultiMesh, 500 total), skid marks (1,400 ring buffer), debris
  chunks and thrown street furniture (budgeted by quality, 7–10 s lifetimes).
- **City**: CitySwing's streaming chunks, LODs, occluders, visibility ranges.

## Notes
- Godot's `TIME_PHYSICS_PROCESS` / `TIME_PROCESS` monitors report the worst
  frame of each second, not an average – the benchmark measures wall-clock
  time per frame instead.
- The web build (Compatibility renderer, single-threaded, software GL in the
  test harness) runs at ~1 fps headless; its test checks behaviour, not speed.
- On device: Settings → Show performance overlays FPS, frame ms, draw calls
  and police counts during a chase.
