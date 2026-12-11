# NEVER STOP — Visual integrity & performance pass (Phase 0 + Phase 1)

Branch `perf-overhaul` (from `sky-tournament` 2f37493, the 3.3.0 TestFlight
build). Not submitted, not on TestFlight: for review first.

Roadmap: the third-party audit (`never_stop_audit_report.md`, Antigravity /
Gemini, 2026-12). Every claim was re-checked against the code or a render
before acting; several were wrong (see "Audit findings not acted on").

## How it was measured

* **Baseline**: a frozen copy of 2f37493 plus the measurement-only tooling
  (`~/.cache/ns-perf-base`), run by the same `tools/bench_suite.sh`.
* **CPU** (headless, `--fixed-fps 60`, seed 5, autopilot, `--bench`): wall
  time per frame + the game's own profiler sections. This VPS is an x86
  server shared with other services: absolute ms are not a phone's; the
  before/after pairs were run interleaved under the same load.
* **GPU work** (Mobile renderer under Xvfb, software Vulkan): frame times are
  meaningless there, but draw calls, primitives and memory are the real
  counts of what the renderer submits.
* **Memory**: `--memlog=N --memdetail` (new) — static / video memory, object
  counts and where vehicle memory sits, sampled through a run.
* **Visuals**: `tools/look_compare.sh` (new) — the same moments rendered at
  1920×886 per look; before/after defect captures from the audit's own
  scenes (`build/compare/`).

## Results (2026-12-11, base = 3.3.0 2f37493, new = this branch)

Run back to back on the same machine, same seed / autopilot
(`tools/bench_suite.sh`, outputs in `build/bench/base_*.txt` and `final_*.txt`).
No script errors in any run.

**CPU (headless, 60 Hz fixed step; frame = scripts + physics + audio):**

| Scenario | Frame avg | p95 | p99 | Scripts avg | Static memory |
|---|---|---|---|---|---|
| Chase, heat 1 → 5, 90 s | 22.05 → **16.85 ms** (−24 %) | 29.3 → **21.3** | 33.9 → **24.1** | 11.65 → **9.08** | 740 → 724 MB |
| Swarm, 60 s | 19.42 → **17.81 ms** (−8 %) | 24.2 → **22.4** | 26.7 → **25.4** | 10.92 → **9.66** | 712 → 737 MB |
| Sky Tournament, 60 s | 8.27 → 8.41 ms (same) | 11.7 → 12.0 | 14.2 → 13.8 | 2.75 → 2.66 | 1030 → **973 MB** |

Frames over 33 ms in the chase: 1.26 % → 0. (This is an 8-core x86
server; a phone's absolute times differ, the proportions are what count.)

**Rendering (Mobile renderer, 960×540, software Vulkan):**

| Scenario | Draw calls avg | Primitives avg | Video memory |
|---|---|---|---|
| Swarm | 811 → **759** (−6 %) | 1660k → **1515k** (−9 %) | 544 → 577 MB |
| Sky Tournament | 774 → 767 | 1331k → 1305k | 745 → 771 MB |

Frame times in these runs are CPU-emulated GPU time and say nothing about a
phone; they rose 2–3× because the new default look renders with 4× MSAA,
which software rasterisation pays for in full (tile GPUs resolve it on chip).
Checked: the new build forced to the old look (`--look=crisp`, no MSAA)
renders the tournament at 283 ms a frame against 3.3.0's 287 ms
(`build/bench/finalcrisp_render_tourney.txt`). The extra ~30 MB of video memory is the MSAA buffers.

**Long session**: a 27-minute (game time) heat chase
(`build/bench/soak_chase_30m.txt`, `--memlog`) sits between 780 and 890 MB
static memory from minute 10 on; the swings follow how many dented cars are
alive (14–29). Nodes stay at ~13.4k and resources at ~760–810. Orphan
objects went 149 → 233 over the run: small, but worth a look on device.

## What changed

### Phase 0 — defects, leaks, zero-risk wins

| Item | Change |
|---|---|
| Audio heap churn | `AudioDirector._loop()` cache check was after the copy: every police engine re-created its loop stream every frame and restarted playback. Cache first. |
| Car glass | Camera-in-model-space moved from the fragment (a matrix inverse per pixel) to the vertex stage. |
| Suspension rays | RayCast3D `enabled = false` (cast only by `force_raycast_update()`, which the car already did): every ray was cast twice, and on frozen / parked cars too. |
| Resting wrecks | A disabled, non-immortal car at rest for 1 s may sleep (no CCD, no script work); wakes on contact or reuse. |
| HUD polygon error | `UiStyle.slant()` guards degenerate rects ("Invalid polygon data" from `_draw_speed`). |
| HUD / minimap / menus | No marker builds or scans while hidden; safe area recomputed on resize (not per frame); cash labels pruned. |
| Building shader | The closed street-front stand-ins' near-range `discard` moved to their own mesh + `building_fronts.gdshader`; the facade shader every building pixel uses has no `discard`, so Apple GPUs keep hidden-surface removal for the whole city. |
| Cinematic look | Keeps hardware MSAA (its pass reads no depth) — `apply()` disabled it. |
| Default look | **Clean** (see "Crisp → Clean"). Separate commit, revertible on its own. |

Visual defects (audit IDs):

| ID | Defect | Fix |
|---|---|---|
| VD-01 | Skyport clad hangars hollow 180–650 m | Per-building flat shells fill the band between the clad detail and the skyline. |
| VD-02 | Spin Arena: missing inner wall, z-fight ring, back-face-culled end wall, floating glow ring | Inner wall + tucked step (no coplanar strip), end-wall winding mirrored, the glow band is part of each falling sector. |
| VD-03 | Sharp lighter rectangle over junctions in the rain | Root cause in `ground.gdshader`: the half width comes from the nearest road-field texel, so in a junction box's corners the pixel was "off the carriageway" and lost the junction's wear and pooling. `on` now matches the shader's own kerb test. |
| VD-04 | Chalk-white rain rings | Splashes are dim, sky-tinted water (brighter in standing water), and rings thinner than a pixel are widened and dimmed in proportion (no aliased lines). City and Skyport ground. |
| VD-06 | Dispatch / repair text over the speedometer | Moved above the gauge on dark plates. |
| VD-07 | Sky Arena round-1 wall z-fight | Hidden until the arena shrinks. |
| VD-08 | Parked cars "pop back" past 520 m | **Not a defect**: verified with a render test that a `visibility_parent` child stays hidden once the parent is past its end range. No change. |
| VD-09 | Recycled cars keep damage / lens fade | `reset_dents()` refreshes damage materials and clears the lens fade. |
| VD-11 | Shopfront A-boards / planters float or sink on slopes | Placed on the pavement height at their own position. |
| VD-12 | Tall vehicles' windscreen cracks miss the glass | Crack epicentre scales with body height (identical for the default height). |
| VD-14 | Sparks / fire drawn as opaque discs | Real additive variant (`particle_add.gdshader`); smoke unchanged. |
| VD-15 | Tournament countdown over the rule line; overlapping name tags; black gate undersides | Countdown centred with the font it's drawn in, rule line below the largest digit on a plate; overlapping tags step up or drop; a small bounce term on the course's gloss material. |
| VD-17 | Off-screen arrows under the notch / Dynamic Island | Placed on an ellipse inside the safe area. |
| VD-18 | Intro card names the wrong district with `--start` | Uses the spot actually used. |

### Phase 1 — CPU, rendering budget, memory

**Police & traffic (no behaviour removed):**
* `PursuitDirector._route`: `route_t` became an absolute time — Tier A
  units (which think every tick) were re-routing ~12× more often than the
  1 s the code intended.
* Player-lane refresh and tier promotion at 20 Hz, wreck clean-up at 4 Hz
  (staggered ticks); virtual (Tier C) units stepped at 20 Hz in thirds with
  the time they are owed, so they cover the same road.
* `CivilianTraffic`: one list of physical police + player per tick (it used
  the director's marker list, which included virtual units — phantom
  braking for police that weren't there); road look-ups staggered at 15 Hz;
  a cheap box reject before the gap test.
* Wrecks and destructibles idle in battle / tournament modes.

**Garage**: the world behind it is paused and 3D-disabled while it's open
(the attract chase used to keep simulating and rendering underneath); the
car swap waits until you leave; the studio's viewport follows the preset's
MSAA and render scale (MetalFX on Metal); the panorama is built once.

**Water reflections**: the mirror pass is skipped when the water in view is
hidden behind buildings (one ray on the samples it already took).
**Water shader**: wave trains fully faded for the pixel size are skipped
(identical output). **Ground shader**: street age computed once per pixel.

**Damage pipeline (Sky Tournament memory, hitches):**
* Later dents patch the car's own mesh in place
  (`surface_update_vertex_region`): positions copied natively, normals
  re-encoded only for the moved vertices on the worker. Before, every dent
  built and uploaded a new 20-surface mesh on the main thread.
* Dented bodies keep LODs. Godot 4.5 can't read imported LODs back
  (`mesh_get_surface()` returns a self-referencing `lods` array), so the
  dent cache generates the model's LODs with `ImporterMesh` on the worker;
  the vertices are unchanged, so the lists index the dented arrays. With a
  panel missing the body is drawn without LODs (as before) so the lost
  panel can never reappear in the distance.
* Vertex→triangle adjacency stored as two packed arrays (was one array per
  vertex): ~5 → 1 MB per model; the cache no longer copies arrays it only reads.
* Police bodies' dent data is pinned only in modes with police (~36 MB of
  unused data in the tournament); the cache cap counts the pins.
* Vehicle caches (`CarVisual`, `VehicleTex`) trimmed on a mode change and
  under memory pressure; the shared traffic bodies always stay.

**Adaptive performance (`FrameGovernor`, rewritten):** decisions on the 85th
percentile of half-second windows, ignoring the seconds after a resume, an
unpause or its own change.

| Pressure | Response |
|---|---|
| GPU (p85 GPU time > 0.85 × budget and frames late, 1.5 s) | render scale down one of four coarse rungs (1.0 / 0.86 / 0.74 / 0.62 of the preset's cap); back up after 6 s of clear headroom. HUD stays native. |
| CPU (p85 script + physics > 0.85 × budget and frames late, 6 s) | a steady 30 fps (resolution can't help a busy CPU); retries 60 after 20 s of clear headroom, waiting twice as long each time a retry fails. |
| GPU at its floor | also a steady 30. |
| Memory (polled every 2 s; OS memory warning) | over 78 % of the device budget: vehicle caches and the city's retired-chunk cache trimmed. |
| Thermal | no engine API: shows up as rising CPU / GPU times and is answered above (see remaining work). |

## Crisp → Clean

The 3.3.0 default ("crisp") turned hardware MSAA off and ran a full-screen
post pass (a Kuwahara-style smoothing plus dark edge ink) that reads the depth
buffer. On Apple's tile-based GPUs that pass forces the depth tile out to
memory every frame, and with MSAA off the edges fell back to FXAA, which is
where the audit's jagged viaducts and window moiré (VD-05) came from.

"Clean" keeps the preset's 4× MSAA (Medium/High) and adds no pass. Side by
side (`build/compare/looks/`, same seed and moment per look) it is sharper on
building edges, windows and cars, and the road grain is no longer smeared;
the ink outlines are gone, which is the look's one visible loss.

* New installs start on Clean. A save from 3.3.0 or earlier that is still on
  Crisp moves to Clean once (`Settings.VERSION` 2); anyone who then picks
  Crisp in Settings keeps it.
* Separate commit (`Default look: Clean …`): reverting it alone restores the
  old default without touching the rest of the pass.

## Audit findings not acted on (verified wrong or not worth the risk)

* **VD-08** — false (render test).
* **Dent capture in world space** — false; the callback already works in
  local space.
* **Camera physics priority** — no effect: cars move in the physics step,
  not their scripts.
* **Early `return` for back faces in car paint / surface** — reverted:
  undefined derivatives at silhouettes (sparkle on Metal), and hidden
  back faces are already removed by the GPU.
* **Remove the building `discard` outright** — would break the shopfront
  stand-ins; split onto their own material instead.
* **`tree_bark` discard** — it is the LOD dither cross-fade; kept.
* **Medium shadow map 4096 → 2048, MSAA 4× → 2×, water mirror off on
  Medium, lamp shadows off, `PRESETS["lights"]` wired (6 → 4 street-lamp
  lights on Medium)** — quality reductions; not done (brief).
* **Shopfront / tree cell sizes ×2–4** — fewer draw calls but coarser culling
  (more vertex work on faded trees) and earlier pops; not measurable here.
* **Sky-mode city streaming** — ~0.2 ms/frame; the venue is within detail
  range of the city below; left as is.
* **Depth precision (VD-16a)** — Godot 4.3+ uses reversed-Z.

## Remaining limitations

* **Nothing here is measured on an Apple GPU.** CPU numbers are from an x86
  server, GPU-side numbers are counts (draw calls, primitives, memory), not
  frame times. The adaptive governor's thresholds are reasoned, not tuned on
  a device.
* **Thermal state / Low Power Mode**: Godot has no API for them; the governor
  only sees their effect (slower frames). A small native bridge would let it
  step down before the device throttles.
* **Not done from the audit's later phases**: physics interpolation for
  120 Hz displays, music/ambience WAV → OGG (about 40 MB of RAM), startup
  load pacing, chunked Hinterland / occluders for the CBD towers, camera
  near-plane change (VD-16 is mitigated by reversed-Z; untested on Metal).
* **Visual items left as they were**: VD-10 (bright shopfront interiors at
  night) did not reproduce in the night captures; VD-13 (a park grove missing on Low) not
  re-checked: Low halves prop density by design (`PRESETS` props 0.5), and
  whether a whole grove should go is an art call; tree canopy colour
  (part of VD-14) is an art call, not a defect.
* `test_2e`, `test_2h` and `test_2j` fail in some runs on both this branch
  and 3.3.0 (pre-existing test-bot randomness; reruns pass).

## Physical-device testing (required before release)

Before this goes to the App Store, on real hardware (Xcode Instruments:
Time Profiler, Metal System Trace, Allocations):

1. **Oldest supported iPhone/iPad you have** (A13-class, 3–4 GB): a 10-minute
   heat-5 chase at night in the rain, then Sky Tournament. It should hold 30
   fps without the app being killed, and memory should level off.
2. **A recent iPhone (Pro, Dynamic Island)**: 60 fps on the Medium preset;
   check the HUD arrows and text clear the island and home bar.
3. **iPad**: same chase; the governor may lower the render scale (watch for
   visible blur steps) and the HUD must stay sharp.
4. **Background / resume** 5 times mid-chase, and open the Garage 10 times:
   no hitch longer than a second, no crash.
5. **Look**: compare Clean and Crisp in Settings on the device; Clean is the
   new default.
