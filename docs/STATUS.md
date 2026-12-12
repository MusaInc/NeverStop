# Status: 2026-12-12, second pass (CPUs, title overhaul, tournament look, Mammoth glass; branch `perf-overhaul`)

Owner: "a yellow CPU van always has a dodgy front window; CPUs aren't good
enough in other game modes, make them smarter; overhaul the main menu
(premium, restrained, keep the live background and the NS logo; mode
cards with previews, modern PLAY / progression / currency / nav, switch
vehicle from the menu, transitions, touch feedback, iPhone + iPad, no
performance regressions); the Sky Tournament should match the game rather
than copy another game's design".

- **Mammoth (the yellow cab-over truck):** its clear cab glass showed a bare,
  hollow cab, so the windscreen read as half missing. Drawn sealed now
  (tinted glass tracing a cabin, `CarVisual.SEALED_CAB`).
- **Smarter CPUs.** Sky Arena: brake and steer in after landing a hit near a
  drop, charge only if they can stop before the edge, quicker targeting and
  dodging. 8 seeds: self-falls 10 → 2, follow-offs 7 → 4, matches 40 → 64 s
  (`tools/arena_eval.sh`). Tournament survival: deadly-ground lookahead,
  predicted sweeper positions, a stopping-distance speed cap, a pull off the
  rim and reversing out when nosed at a drop. Median time out: Spin Out
  20/30 → 39 s, Meltdown 18/29 → 25/42 s (`tools/tourney_surv_summary.py`).
  `ARENA_OLD_BOTS=1` / `TOURNEY_OLD_BOTS=1` bring back the old driving for A/B.
- **Title screen overhaul:** smaller NS mark; one slim line for rank, cash and
  settings; preview cards in each mode's colour (Pursuit red, Sky Arena cyan,
  Sky Tournament gold) that open wide with the mode's line; objective and
  reward chips; a silver PLAY carrying what it starts; plain icon + word
  navigation; a car switcher (owned cars; the attract car swaps once you stop
  tapping). Press feedback everywhere; a size up on tall (iPad) canvases.
  Background untouched. Test 9d covers the switcher.
- **Sky Tournament look:** steel decks, kerbs, hazard paint, LED strips,
  floodlight towers instead of balloons and rings; tyres and cones instead of
  bowling balls and pins; wrecking drums instead of hammers; obstacles renamed
  (Roadblock, Wrecking Crew, Crane Sweep, Tyre Run, Meltdown...; `kind` ids
  unchanged). The title's tournament card is a new frame of it.
- Tests: unit 66/66; game 25/28 in the full run, the 3 failures (2h, 2j, 2k: pursuit tests, code not touched here) passed on rerun. Not played on a device.

# Status: 2026-12-12 (Sky Tournament pass + mode art + garage floor, branch `perf-overhaul`)

Owner: "make big improvements to the sky tournament, improve the main menu
showing visuals of each mode, improve the ground in the garage screen".

- **Round 1 actually races now.** Bots used to stall on obstacles (≈600
  stall resets over three seeds; 5 of 16 places often filled by the time
  limit). Per-obstacle bot advice rewritten (see `docs/TOURNAMENT.md`, *How
  bots run the course*): wait short / commit, judge at crossing speed,
  precomputed Door Dash lines, impatience, sticky decisions, the real distance
  passed to the next obstacle, stall check measured from the last respawn.
  Four seeds: all 16 places by crossing the line in three, 10 in the hardest
  course (was 11/16/11 on three seeds); stall resets 93.
- **Hammer Time bug (players too):** heads hit cars from 4–8 m overhead
  (sideways-only check); now only a head low enough to meet the car hits.
- **New obstacle: Strike Zone** — four lanes, one giant ball rolling back down
  each, a hit bowls you back. Deterministic from the round clock (multiplayer
  seam kept). Game test 9g checks the balls stay spread out.
- **Looks:** stage plastic has a rim light + clear coat; obstacles carry the
  floodlight after dark; decks brighter at night.
- **Title: every mode card shows a real frame of that mode**
  (`assets/ui/modes/*.jpg`, the art the cards were built for but never had),
  cards larger and brighter; the Maps screen's arena rows get thumbnails.
- **Garage floor:** polished resin with inset panels, softbox streaks, a brushed
  apron with a red inlay, and a machined turntable (`src/ui/shaders/garage_*`).
- **Tools:** `tools/tourney_race_eval.sh <label> ["seeds"]` (falls/stalls per
  obstacle, qualifying times); `TOURNEY_DEBUG=<kind>` traces bots on one obstacle.
- **Tests:** unit 66/66; game 28/28 with reruns (2e, z, 2c known flaky; each
  passed on rerun). Not played on a device: feel needs the owner.

# Status: 2026-12-11 (performance & visual-integrity pass, 3.4.0, branch `perf-overhaul`)

Owner: "complete a full final pass for never stop". This finishes the
performance pass an earlier session started from the third-party audit;
full write-up with every change and measurement in `docs/PERF_PASS_2026-12.md`.

- **CPU, measured against 3.3.0 back to back**: chase frame time −24 % avg and
  −29 % p99 (no frames over 33 ms, was 1.3 %), swarm −8 %, Sky Tournament the
  same but 57 MB less memory. Police / traffic think on staggered ticks and
  the police re-route bug is fixed (no behaviour removed); the world behind
  the Garage is paused; dents patch meshes in place on a worker.
- **Rendering**: 6 % fewer draw calls and 9 % fewer primitives in a swarm; the
  building shader no longer uses `discard` (keeps Apple GPUs' hidden-surface
  removal); rain splashes, sparks, glass, Skyport hangars, Spin Arena and
  Sky Arena geometry fixed (audit VD-01…18, see the doc).
- **Default look is now Clean** (4× MSAA, no post pass): sharper, no jagged
  edges or window moiré. Old saves on Crisp move once; Crisp stays in Settings.
  Separate commit, revertible on its own.
- **Adaptive performance** (`FrameGovernor` rewritten): GPU pressure lowers the
  3D render scale in coarse steps, CPU pressure holds 30 fps, memory pressure
  trims caches.
- **Tests**: unit 66/66; game 24/27 then the three misses (`2e`, `2h`, `2j`)
  passed on rerun; `2h` also fails on 3.3.0 (pre-existing flakiness).
- **Store**: the screenshot set drops the Rooftop Rumble panel for the Sky
  Tournament; the campaign still has to be re-rendered with the new logo.
- Nothing measured on an Apple GPU: the device checklist is at the end of the
  perf doc and has to be done before App Store review.

# Status: 2026-12-11 (Sky Tournament + ear pass, 3.3.0, branch `sky-tournament`)

Owner: "finish never stop updates and improve sound effects – they are accurate but annoying, especially sirens", then "push testflight".

- **Sky Tournament replaces Rooftop Rumble** (see `docs/TOURNAMENT.md`): 24 drivers, obstacle race → survival → final, profiles/levels/rewards, spectator, results. Unit 64/64; game 26/27 (`test_9g_sky_tournament` ok; the miss is the known-flaky `test_2e_forward_interception`). A full bot tournament (`--mode=tournament --quick --seed=7`) runs to a champion with no script errors.
- **Sound, easier on the ear** (`tools/audio/gen_sounds.py assets/audio soft` regenerates just these):
  - Sirens: sine-led two-driver tone instead of a saturated square-ish horn, no 2.4 kHz horn peak, a broad dip over 2.5–5 kHz (`soften()`), narrower and lower sweeps (wail 560–1100 Hz, yelp 620–1100 Hz at 0.33 s a cycle, was 0.25 s), loops now exactly seamless (whole cycles; the old ones clicked every 4 s). 2–5 kHz share of the energy 10 % → 0.3 %; files 4–6 dB quieter.
  - In game (`AudioDirector`): sirens −6 dB more, smaller unit size, muffled with distance (attenuation filter 2.6 kHz), and they settle up to 6 dB lower over a long chase (`_siren_fatigue`; a unit arriving close or 4 s of quiet resets it).
  - Tyre squeal, metal scrape, glass, crashes and the air horn retuned away from the 2–5 kHz glare and capped lower; a gentle EQ on the SFX bus (−3 dB at 3.2 kHz, −2 dB at 10 kHz).
- **New logo** (owner-supplied 2026-12-11: NS over a red swoosh, no NEVER STOP line), and per the owner "more white, less silver": `tools/brand/whiten_mark.py` lifts the silver letters to near-white (keeps a soft sheen, red untouched) from the untouched artwork in `assets/brand/ns_logo_master_silver.jpg` → `ns_logo_master.jpg`, app icon = the whole square artwork. Then `extract_logo.py` (mark = logo now) and `make_splash.py`. The title screen puts "NEVER STOP" in the wide italic under the mark. Store screenshots still carry the old logo.
- Not verified on a real iPhone/iPad, and nobody has listened on real speakers yet: the mix is judged from spectra and levels only.

# Status: 2026-12-10 (new logo, 3.2.1 release candidate, branch `pursuit-pass`)

Owner: "new logo for neverstop, adjust game to match logo style".

- **Logo:** the owner's clean flat redraw replaces `assets/brand/ns_logo_master.jpg`; the cut-outs (`tools/brand/extract_logo.py`), splash (`make_splash.py`) and app icon (cropped round the lock-up) are regenerated from it. The tools need Pillow + numpy.
- **UI to match:** primary buttons are the NS mark (silver plate in the logo's measured gradient, red slash cap; `UiStyle.MetalFace`), accent slashes at the logo's lean (0.48), section labels in the wordmark's "— LINE —" style, red nudged to the logo's #EC0A10, PLAY's halo silver.
- **Store screenshots still carry the old logo** (and Rooftop Rumble shots); most raw captures aren't kept locally, so redo the campaign (`tools/store_campaign_shots.sh` + `store_campaign.py`) after the Sky Tournament replaces Rooftop Rumble.

# Status: 2026-12-10 (final release pass, 3.2.0 release candidate, branch `pursuit-pass`)

- **Launch:** splash, boot colour, storyboard and loading screen all pure black, so there's no seam between them (`tools/brand/make_splash.py` fades the art to black).
- **Menus:** the Downtown blurb names the City Loop rail.
- **Tests:** test_5 counts nodes outside the streamed World (it used to depend on test order); test_9f counts crate spawns (rivals grab them between polls). `test_2e_forward_interception` is flaky on 3.1.2 and on the commit before it too (1–2 launches in some 80 s bot runs): it's a pre-existing test-bot issue, not a regression.
- **Privacy:** online Last Car Standing is compiled out (`ONLINE_PUBLIC := false`; iOS can't pass `--online`), so "Data Not Collected" stands.
- Nothing in this pass is verified on a real iPhone/iPad.

# Status: 2026-12-10 (AI + Rooftop Rumble map pass, 3.1.2, branch `pursuit-pass`)

Owner: "improve ai in both modes too and then push testflight", then "rooftop rumble map needs much better upgrade wider platforms more player interconnecting buildings".

- **Police plan around the getaway gate** (`AmbushPlanner._predict`, `PursuitDirector._gate_guard_update`).
  - Route prediction weights each branch toward the active gate (up to ×2.8, gate within 750 m), so ambushes and roadblocks are staged on the way you're actually going.
  - Once you have a streak, a gate may get a roadblock on its approach. It is set up 170–340 m out and out of sight, 50 % of the time at heat 1 and 80 % from heat 2, and is announced like any roadblock. `_spawn_roadblock(at)` takes a position now.
- **Battle bots** (`Arena.Bot`, A/B with `ARENA_OLD_BOTS=1`):
  - They hit toward the drop. A bot on the drop side of a target near an edge swings round to the inside first, and from the inside drives the target out (`Arena.edge_out`).
  - They read charges: an attacker lined up and closing fast near a drop (anywhere if it holds SLAM) gets sidestepped toward the middle. One judgement per charge, skill 0.25–0.6 per bot.
  - Targets: cars near an edge, on their backs or without a shield are preferred, and edges count more while the bot holds SLAM.
  - Sudden death makes bots more aggressive and quicker to react.
  - Link warning: a rooftop link strobes red for 3 s before it is blown ("BRIDGE GOING").
  - Measured (3 runs each, same map): knockout pace is the same within noise. Nearly every KO is a push by a rival (the test's old "with a pusher" count missed freed cars and read ~25 %; it now counts credits).
- **Rooftop Rumble map**:
  - Every battle roof gets a steel apron deck out over the street, up to 8 m a side wherever the air is clear. Neighbouring aprons never overlap, and there are brackets back to the walls.
  - Links are wider: bridge 8 → 11 m, road 9 → 12, ramp 7 → 10, narrow 4.4 → 6, jump-road 8 → 11.
  - Clusters of up to 9 towers. Links can be up to 115 m (was 90). Clusters with loops score higher. A blocked link slides sideways along both roof edges to a free spot.
  - Current city: 7 towers, 7 links (one loop), heights 129–194 m. Before: 5–6 towers, a chain. Render: `screenshots/roof_new_sheet.png`.
- Version 3.1.2.

# Status: 2026-12-09 (both modes pass, branch `pursuit-pass`)

Owner: "make big improvements to both game modes".

- **Pursuit: GETAWAY gates** (`src/modes/getaway.gd`). One red gate at a time, 320–650 m away on a road and weighted to the way you're heading, with a clock set by the distance (straight distance × 1.45 at 21 m/s, plus 9 s).
  - Making a gate in time adds +0.25 to a run-wide multiplier on every skill point (up to ×2.5), tops up the NOS by half and pays 500 + 250 × streak points.
  - Every 4th gate shakes the heat: the director's clock moves back one level, and up to 4 trailing units out of sight are sent away.
  - Missing the clock loses the streak; the chase goes on and a new gate appears after 4 s.
  - HUD: a plate under the minimap (streak, multiplier, distance, the clock with its bar), a diamond on the gate or an arrow at the screen edge, and a pinned minimap marker.
  - Also: a new contract ("Make N getaway gates"), a results row (gates · best streak), and a line in How to play.
- **Battle: the arena comes apart.**
  - Sky Arena: the disc's edge falls in four stages (40/62/84/106 s → 54/45/36/28 m across). Each stage is warned 4 s ahead with the doomed band strobing red on the deck shader, then the band drops away in pieces. Collision, KO line, hazard stripe, wall, rim and underside all shrink together. Bots get in off the band.
  - Rooftop Rumble: sudden death at 70 s, then a link is blown every 16 s, the busiest first. A link only goes if every roof with a car on it can still reach the others, and bots ignore cars they can't reach.
  - Sudden death makes every shove ×1.4. A rematch restores everything.
- **Battle: power-up crates** (`src/modes/arena_powerups.gd`). Up to 3 on the floor, the first 6 s after GO, then every 7–10 s; never on the band that's about to fall, never on a bridge.
  - SLAM: the next hit ×2.2, kept for up to 12 s.
  - SHIELD: hits move you ×0.3 for 6 s.
  - BOOST: 2 s of ground thrust plus a full NOS tank.
  - Rivals grab crates when one is near and nearer than the fight. Shield bubble and slam ring auras; HUD plates with time bars; minimap squares.
  - Applied to every shove through `Arena.shove_mult` (the bot impact handler and `Game._ram`).
- **Capture flags**: `--gate-near` (the first gate 55 m up your lane), `--arena-time=s` (jump the battle clock at GO), and `--view` now holds in battles. Sheets: `screenshots/sky_collapse3_sheet.png`, `screenshots/gate_hud4_sheet.png`.
- **Tests**: new `game.test_2j_getaway_gates` and `game.test_9f_battle_hazards`.
- **Not device-verified**: how the gate clock and the arena timings feel in human play still needs a real session.

# Status: 2026-12-09 (3.1.0 TestFlight feedback, branch `pursuit-pass`)

Owner, after build 24: "vehicle attachments need to be wrapped to the vehicle when the vehicle is damaged, all accessories need to react to damage", "remove 360 spins", big rectangular holes in buildings "from the shops in WorldState, add the shops or cover it".

- **Kit wrapped to the body** (`src/vehicle/kit_damage.gd`): every Workshop piece (ram bar / plough, the four armour plates, window cage, dropper) takes the same dent as the panel under it (same falloff, inward push, crease and 0.28 m limit as the body), so a crushed nose bends the ram with it (it used to slide in whole and float off a crumpled panel). Runs on a worker like the body dents: a hit costs 0.3–0.7 ms on the main thread, the swap-in 0.3–0.65 ms (it was 10–90 ms in GDScript on the main thread before it moved). Rest data is built off-thread once per kit mesh when a car is fitted.
- **Kit reacts to wear**: a plate sags off its bolts as it wears (up to 16° out, 10° down at the loose corner) and comes off from wherever it hangs; the ram droops with front damage, the dropper with rear damage, the cage a little with any; all rattle on a damped spring driven by body pitch/roll, the road and every hit. Soot and scratches build on worn steel (`kit_wear.gdshader`, one shared overlay, wear per instance). Spiked hubs on a battered side run out of true and wobble. Headlamp glows, the headlight beam and the NOS flames move with the dents under them. A repair restores everything.
- **360 removed** (`Car._drift_state` / `_drift_control`): no pushed spin, no slide U-turn, no "360" ring or score. Pushed as hard as the controls go (full lock + DRIFT + full throttle for 4 s at 80 km/h), every car holds its drift at about 56° and straightens up on release (`test_handling.test_pushed_drift_never_spins_round`). Controls help updated.
- **Shop holes sealed** (`Premises.seal`): WorldState cuts 81 shop / warehouse / office units into ground floors for its business sim; NEVER STOP has no `ShopInterior` (4,200 lines on WorldState's economy), so they were empty holes cars could drive into. The units keep their data; their buildings get the solid ground floor, normal facade, `ShopfrontKit` 3D shopfronts and full collision back. Sealed after the district pass, so building heights are unchanged.
- Tests: unit 64/64 (new `test_dent_async.test_kit_wraps_and_reacts`, all 10 cars). Not device-verified.

## 2026-12-09 police aim pass

Owner: "too easy, police AI not smart enough, poor aim".

- **Velocity-matching guidance** (`AIDriver.chase`, `closing`): rams, PITs, box-in and tail attackers steer along the player's velocity plus a closing speed toward the aim point, instead of at the point. Before, a car drawing alongside turned hard into empty road, and the arc speed limit braked it to 7 m/s just before contact, so it dropped back.
- **Arc prediction** (`AIDriver.direct_omega`, `predict_arc`): the lead follows the curve the player is turning on (yaw rate), not a straight line, so a swerve or corner no longer leaves them aiming at empty road.
- **Ram first, PIT when alongside**: an attacker drives straight through the rear quarter (closing 14 m/s) and twists into the PIT strike once it is beside the player. The old align-first dance spent seconds matching speed before committing.
- **Rammers push through**: within 30 m of the player a ramming car's whiskers ignore other cars (walls still stop it). They used to sit dead behind a pack-mate or a civilian.
- **Hits count**: police spin-out threshold `Car.SPIN_OUT_DV` 12.5 → 8 m/s; lighter police hits keep 85 % of the yaw they cause (was damped to 50 %, like a civilian bump). PIT: sideways push ≥ 0.8 m/s (was 1.2), up to 30 % of the length ahead of centre (was 15 %), cooldown 3 s at heat 1–2 and 2 s from heat 3 (was 3.5 s).
- **Measured** (new `game.test_2i_police_aim`: one attacker 35 m behind a fast autopilot, no civilians, 8 × 25 s, old vs new back to back): first hit 3.5 → 2.9 s, hits 96 → 131, spin-outs 16 → 21, player average 63 → 48 km/h. Single runs are noisy (another new-code run: 7/8 trials hit, 106 hits, 19 spins, 52 km/h).
- Tests: unit 64/64. Game 22/24 on the first run; on reruns 2e passed, and 2h is flaky on the old code too (failed 1 of 3 runs there). Not device-verified.

# Status: 2026-12-08 (visual identity + UI overhaul, branch `pursuit-pass`)

Owner brief: a full identity / UI / presentation overhaul around the supplied NS logo (silver brushed metal, red slash, wet road, black fog). Reference: `docs/UI.md`.

- **Brand assets**: the supplied logo is used unaltered (`assets/brand/ns_logo_master.jpg`). Transparent cut-outs (`ns_logo.png`, `ns_mark.png`, `ns_wordmark.png`) come from `tools/brand/extract_logo.py`. The splash / iOS launch / loading art is the master centred on its own background (`tools/brand/make_splash.py`); the old code-drawn splash (`SplashArt`, `tools/make_splash.gd`) is gone. The app icon is now the NS logo too (owner request): the master resized to `assets/icon_1024.png` / `assets/icon.png`, opaque.
- **Design system** (`UiStyle`): black / graphite / steel, silver / titanium, one electric red; police blue only for police information; NOS icy blue-white. Saira (OFL) wide italic for display and figures, Saira Condensed for UI, tracked capitals for labels. Slanted plates, tapering red rules, no glass or rounded cards (the GlassSheet frosting is no longer used by the menus). Button kinds: primary / secondary / ghost / tab. Motion: staggered entrances, a slanted black wipe with a red edge and the NS mark between menu and game, and the logo light-sweep shader (`src/ui/logo_sweep.gdshader`). Reduce motion turns these into plain fades.
- **Screens rebuilt**:
  - Title over a new `ChaseCamera.cinema()` mode: slow long-lens shots of your car driving the attract route, drifting and blending, the car on the right.
  - Mode tabs, a big PLAY, and navigation to Garage / Upgrades / Maps / Career / How to play / Settings.
  - Garage showroom (`GarageView`): black studio, lacquer floor, softbox reflections from a generated studio panorama, red rim light, a glide-in camera that keeps breathing, the car framed large. Specs are compared against the car you drive.
  - New **Maps** screen: districts with buy / lock states, and the arenas.
  - Career (was Records), Settings in sections, How to play, About, Pause (a slanted sheet with time / score / heat and contracts), Results (BUSTED slam, count-up, final-score landing with flash, stamp sound and haptic).
  - Loading intro: the logo art, its light sweep and a red progress rule.
- **HUD** (`Hud`):
  - Segmented speedometer, gear plate, NOS arc.
  - Segmented body bar plus the panel diagram; HEAT plate with a segmented strobe bar and unit beacon.
  - Score with a pace line to your best and NEW BEST; chain plate.
  - Slanted warnings (police warnings blink a blue edge); a siren-coloured edge pulse as the pursuit closes in, and a red edge on hits.
  - PURSUIT title card at the start of a run; BUSTED / CHAMPION stamp over the end cinematic.
  - Touch controls restyled (GAS white, BRAKE red, NOS icy).
- **Audio / haptics**: new subtle UI sounds from `gen_sounds.py ui` (`ui_whoosh`, `ui_tick`, `ui_confirm`, `ui_stamp`). Haptics on presses, purchases, the stamp and the count-up (throttled).
- **Gameplay audit** (`tools/pursuit_audit.sh`, every car, districts in rotation, 120 s, heat 6, busts off). No errors. Every car survives the full escalation; health ends at 0.20–1.00.
  - Outlier: heavy trucks scored 2–3× (Goliath 201k, Mammoth 166k vs 53–106k) because they ram far more often. Ram points now scale by 1/weight^0.75 (×0.64 at the cap). After: 160k / 108k. Single bot runs are noisy (±40 %).
  - The AI, collision, kit and feel work is unchanged.
- **Captures**: `tools/ui_shots.sh <label>` (every screen, HUD, pause, bust, results, maps, intro card). Before: `screenshots/ui_before_sheet.png`; after: `screenshots/ui_after_sheet.png` (19.5:9) and `screenshots/ui_after_ipad_sheet.png` (4:3).
- **Performance** (`tools/bench_suite.sh`, pre-overhaul 8bb8d7f worktree vs now, back to back): render_cold draw calls avg 843 → 812 (max 1110 → 976), primitives 1690k → 1671k, video mem 530 → 539 MB, static 458 → 449 MB, frame times equal (software Vulkan, not device numbers). The CPU heat-1 run came out ~30 % slower on every section, including untouched simulation code (`car` ×1.96, `director` ×1.31), with the box loaded (load avg 2.7–3.8): host noise, not the UI (the HUD and menus do not appear in the profile).
- **Verification**: desktop only (Xvfb, software Vulkan, Mobile renderer). Layout, look and logic are checked; frame rate, haptics, safe areas on a notched phone and touch feel are **not device-verified**.

# Status: 2026-12-08 (feel pass, branch `pursuit-pass`)

Owner feedback on 2.2.0: still too easy, police don't hit, player car too strong, AI cars catch fire too easily, night too dark, wants rollovers, cars see-through when hit, front kit floats on a crushed nose, 360 should be part of the drift (no double-tap).

- **Police**: every unit within 60 m behind attacks (aggressor/heavy always); attackers at once by heat `ATTACKERS = [4, 5, 6, 8]` (was 1–3), breather between attacks `TAIL_REST` 1.5–0.3 s, waiting units follow at 8 m (was 18 m); PIT lines up within a looser window and falls back to a plain quarter ram after 1.4 s; strike speed +10 m/s. `combat` now also counts physical touches (`touches`, `fast_touches` above 54 km/h, `touch_t`).
- **Power** (`CarCatalog`): player engine ×0.88, top speed ×0.95; police engine ×1.15, top ×1.06; civilians engine 4.2 → 5.0, top 40 → 42.
- **Damage / fire**: AI damage multiplier police 2.2 → 1.35, civilians 1.6 → 1.15; AI engine fire only below 12 % health (player 20 %).
- **Night**: deep-night ambient 0.24 → 0.36, moon key 0.34 → 0.5, night exposure 1.3 → 1.4; player headlight 15 → 19, range 65 → 85 m. Sky, lamps and grade unchanged (before/after: `screenshots/night_new_sheet.png`).
- **Rollovers** (player): a side hit whose closing speed × mass ratio (other/own, 0.7–1.6) > 21 m/s rolls the car away from the blow (`Car._start_roll`, "ROLLOVER!"); roll damping and air levelling are off while it tumbles; on its roof/side it grinds (13 m/s²) instead of sliding like ice; once settled it rights itself in place (`_righting`, ~0.6 s). The game's teleport recovery now waits 6 s upside down (was 2 s). Game test 2h.
- **Hollow cars**: car paint / surface shaders and the shared StandardMaterials are two-sided; back faces are dark bare metal, so a dent or a missing panel shows the inside of the shell, not a hole.
- **Kit on a crushed body**: rams, plates and spikes follow the panel behind them (`CarVisual._shove_mods`: same falloff and 0.28 m limit as the body, from the piece's nearest point). `tools/lineup.sh "marlin+ram2!front"` renders a crushed nose.
- **Pushed spin replaces the double-tap 360** (`Car._drift_state` / `_drift_control`): in a drift, full lock with DRIFT held (or full throttle) at the drift's widest angle for 0.3 s and it rotates on, rate set by how far the stick is pushed (40–100 % of 8.5 rad/s, ×0.85 without DRIFT). Ease off below ~35 % lock and it stops there: under 110° back into the drift, 110–250° a slide U-turn (heading held while the tyres scrub the old travel, "SLIDE U-TURN" +250), past 250° it completes the 360 (clean = centred wheel). Tests: `test_handling` 360 (all 10 cars clean, 91–103 % speed kept) + `test_pushed_spin_is_controllable`.

# Status: 2026-12-07 (police AI pass, branch `pursuit-pass`)

- **Harder, smarter police** (owner: "do a pass on the police harder and smarter ai").
  - `AIDriver`: aims at an intercept point (solves |r + v·t| = s·t, ≤ 1.6 s lead), not a fixed lead; a corner-speed limit on direct chases (arc to the aim point); five whiskers that set the speed it can still stop from / follow at, instead of braking only when something was already close dead ahead.
  - Real PIT (`PursuitDirector._pit` / `_check_pits`): align beside your rear quarter at your speed → strike into it; a touch with sideways push while you're moving spins you out (`spin_out_t`, yaw kick, radio "PIT!"). Falls back to a plain quarter ram if it can't line up in 3.5 s.
  - Pincer from heat 3: attackers allowed at once by heat `ATTACKERS = [1, 1, 2, 3]`, the second takes the other side (heat 1–2 keep the threat coming from ahead: game test 2e). Box-in: stopped (< 5 m/s for 1 s) with 2+ units within 45 m, up to four take front/rear/side slots and hold there.
  - Spacing between police within 7 m (packs no longer pile into each other); skill rises with heat but capped at 0.95 (higher overcooked corners); from heat 3, out-of-sight units > 90 m behind run `Car.pace` 1.24 (never visible).
  - Measured (`game.test_2g_police_pressure`, heat 2, 90 s, autopilot, busts off; 8 old vs 6 new runs): spin-outs 0.6 → 2.2 per chase, police wrecking themselves 8.9 → 4.3, nearest unit 19 → 14 m; touches 7.8 → 2.8 (fewer aimless bumps, more that count). Combat numbers live in `PursuitDirector.combat` (incl. wreck reasons and what police hit hard).
  - Cost: director ~+0.5 ms/frame on the VPS CPU bench.

# Status: 2026-12-07 (collision pass, branch `pursuit-pass`)

- **Every car you hit is a real car** (owner: "some cars are like rocks, some I drive straight through"). Four kinds of car felt different: parked cars were boxes in the street's static body (infinitely heavy), the city's GPU traffic and Skyport's MultiMesh traffic had no body at all, CivilianTraffic cars were kinematic until hit (a wall on the contact frame; a gentle push never woke them).
  - `src/world/wrecks.gd` (ported from WorldState, extended): just before a driven car – you, or one of the 5 nearest police within 70 m – reaches one (footprints overlap within 0.24 s of relative motion), it is made physical first: traffic / parked cars are swapped for a `Car` of the same model, paint, place and speed; civilians wake as dynamic bodies (`CivilianTraffic.wake_soft`). Untouched swaps go straight back (traffic slot / kerb / lane). Wrecks roll to a stop, become obstacles traffic brakes for, and clear once you're away. Parked cars in chunks not drawn yet are swapped too (their collision exists before the chunk is drawn), and their static box goes the same tick.
  - `src/world/traffic_bodies.gd`: the 14 nearest GPU / island traffic cars get a model-sized kinematic box as a backstop (so nothing is drive-through even when the look-ahead misses).
  - Measured (`game.test_2f_every_car_is_solid`, 26 m/s ram from behind, ~15 runs): the car hit is shoved 4–24 m, the rammer keeps ~60–120 % of its approach speed (momentum shared), never driven through.
  - Cost: Wrecks 0.42 ms/frame on the VPS heat-1 CPU bench (broad phase by reach, traffic positions listed every 0.1 s).

# Status: 2026-12-07 (vehicle kit pass, branch `pursuit-pass`, after 2.1.0)

- **Workshop kit rebuilt as fitted models** (`tools/blender/build_workshop_kit.py` -> `assets/vehicles/kit/<body>.glb`): every piece is ray-cast onto the real body, so armour follows each car's sides, bonnet and tail instead of standing off it as flat slabs. Push bar (tube bull bar, brackets, spot lamps), spiked plough (raked concave blade, hazard lip, teeth, gussets), plating tiers 1-3 as segmented panels with bolts (tier 2 + sill rail, bonnet ribs, tow tube; tier 3 nose-to-tail with arch guards, louvred bonnet intake, window cages), hopper / mine rack under the rear bumper, spiked hub caps. Holes are kept for lamps, glass and the number plate; side intakes are plated over. Finishes on the car_surface shader (brushed gunmetal, powder coat, machined bolts) + hazard chevron shader. Bodies without a kit file fall back to the old primitive kit.
- **NOS flames** out of each exhaust (tips found per body, `kit.json`), blue light on the road for the player.
- **Deployables**: modelled caltrops that spill out of the hopper, mines that drop from it with a red sensor ring at the trigger radius once armed; tyre-burst smoke/sparks on a caltrop hit; mine blast with flash, shockwave ring, scorch mark and debris; hydraulics jump blasts dust and grit out from the wheels with a ground ring.
- Capture flag `--kitdemo` (bot runs only): NOS bursts, drops and jumps in turn; scratch save with a full kit = user://kit_save.json.
- Tests: unit 63/63, game 20/20. Not device-checked (kit triangle cost ~5–8k per fitted car, flames are additive cones).

# Status: 2026-12-07 (pursuit pass, branch `pursuit-pass` from 2.0.1)

- **Police from ahead** (`src/ai/ambush_planner.gd`): the planner predicts the player's likely routes on the road graph (heading, speed, steering lean, best-first over junctions) and stages units out of sight (>= 85 m, frustum + ray test) at junctions fed by side roads, slip roads and oncoming lanes. Kinds: cutoff, pull-out (with a box-in ram by the nearest tail car at heat >= 2), T-bone, head-on. Launch timing comes from each unit's time-from-rest against the player's ETA; every attack is warned >= 1.3 s before contact (HUD banner + brackets / screen-edge chevrons, pulsing minimap ring). Cap 2/2/3/4 simultaneous attacks by heat, 1–3 routes covered, 3–9 s cool-down. Misses rejoin the chase; a U-turn or a different road stands staged units down. Head-on police already on the road go through the same cap (or yield to the kerb). Tail behind the player capped 2/2/3/3 by heat; one tail attacker at a time, the rest keep an 18 m+ gap. A police hit > 12.5 m/s on a side or rear quarter spins the car out (0.7–1.5 s) – at high heat that can end the run.
  - Measured (`game.test_2e_forward_interception`, heat 2, 80 s, autopilot): 13 attacks launched, 0 warnings under 1.3 s, close encounters 13 from ahead vs 1 from behind (before: 6 vs 13), police through the windshield 73% of samples.
- **Driving** (`src/vehicle/car.gd`, `tests/test_handling.gd`): crawl turns follow the front wheels' arc (yaw/kinematic 1.3–1.4 → 0.9–0.97, rear slip 2.5 → < 0.9 m/s); more lock and a gentler steer rate at crawl speed. Drift mode (player only): handbrake or big-slide entry, angle by steering (27° half lock, ~42° full) and throttle, holds 65–80 km/h, flicks to link bends, exits in ~0.6 s. **360**: double-tap DRIFT at full lock mid-drift; carries ~87% of the speed, clean exit = +900 and NOS, otherwise +350. Camera follows the velocity line in drifts/spins; HUD drift arc and "360" ring.
- **Performance**: dents, torn-off panels and police flow fields now run on worker threads; the first dent/panel of a model no longer builds its cache inline (50–110 ms hitches); player + police bodies pinned in the dent cache; other cars cast shadows from a two-box proxy; mesh LOD threshold per quality preset. Before/after on the same scenarios in `docs/PERFORMANCE.md`.
- Finish pass (captures of two autopilot routes, seeds 3 and 11): the camera now also fades a car that sits between the lens and your car (a police car alongside under the camera used to fill the frame); `signal_time` was used by the traffic-signal glow/halo shaders but never declared as a shader global (130 engine errors in 4 s, the shaders could not compile) – declared.
- Fixed on the way: autopilot handbrake dabs entering drift mode; empty police flow field when the target sat on a lane stub (no police spawned on some starts); `RoadNet.lane_dir` past lane ends returned a fixed −Z (broke intercept prediction); recycled units leaving map dots near the player; sunk wrecks lingering.
- Tests: unit 63/63; game tests 18/20 on the last full run – test_z (node count after a restart depends on where the 5-min run ends; known flaky, passed on rerun, diff = pooled police visuals + streamed chunks) and test_2e's average-presence check (1306 vs 1355 samples, 1 run in 5) – both passed on rerun; that check now allows ±10%.
- **Not done / device-only**: real frame rate, thermals and GPU cost on iPhone/iPad (the VPS has no GPU – render numbers are software Vulkan counts); touch feel of the drift/360 double-tap on glass; whether the attack warnings read at speed on a phone screen; a full both-directions drive of every route (only sampled captures this pass); an occasional ~0.7 s stall seen in 2 of ~8 headless runs outside all profiled code, not reproduced.

# Status: 2026-12-04 (2.0.1, branch `next-gen`)

- **Map: WorldState's, exactly** (owner's call): the island city, Westbank, Skyport Island (airport, marina, high-rise, its bridges) and the strait's landforms. The Diagonal Expressway and Harbour Point are gone. Police and traffic route onto Skyport (RoadNet takes its lanes). Minimap reaches Skyport.
- **Heat ×10** (owner's call): heat 1 is the old heat 10 (≈120 units, rams, roadblocks every 8–12 s, spikes, helicopter from the first second), heat 2 the old 20 (interceptors and heavies), heat 3 the old 30 (no patrol cars, interceptor roadblocks). Units capped at 150 for frame time. Score and music run on the police level (×10). Heat achievements rescaled (2/3/5/7, Kestrel 3); old saves' best heat divided by 10.
- 2.0.0 also fixed: civilian car models had come from an older WorldState checkout; now 0.33's.
- Not done: device checks, human play of the new intensity (it is much harder from the first second, including the first-run coach).

# Status: 2026-12-04 (2.0.0, branch `next-gen`)

- Next-generation overhaul from WorldState 0.33 (read-only source): vehicles, world look, HUD, driving feel, audio/haptics, performance. Detail, transfer matrix and stage results in `docs/NEXT_GEN.md`.
- Unit 54/54; game tests on the branch, see NEXT_GEN.md. Captures under xvfb (software GL) only.
- Not done: device checks (60 fps, thermals, first-launch preset per device), human balance play, tree impostors, viaduct texturing.

# Status: 2026-11-20 (1.3.1, TestFlight build 16)

- Garage frames every car in the free area at any aspect (real bounds → sphere, turntable sized to the car, lens shift into the gap above the switcher).
- Online Last Car Standing hidden from the public build (`Game.ONLINE_PUBLIC = false`; `--online` for development); store text and privacy page now match (offline). Price: Free.
- Rail piers no longer stand inside roundabouts (the audit's median support, SH-04). First-run coach drawn over the skyline, not the road ahead.
- Saves: shared SafeSave + field repair (owned=7 etc.). Long-session test now checks a restart returns to the start's node count (police pool counted separately).
- Not done: balance/pursuit tuning (needs human play), device checks, privacy page publication (owner script in WorldState tools/shared/publish_privacy.sh).

# Status: 2026-11-13 (1.1.0 in progress)

## Harbour Point: the south coast as a destination (`src/world/harbour_point.gd`)

The south coast was a bare quay wall / rock bank with open sea beyond, and from the water (a car
off the edge) you saw the underside of the world: no sea bed, quay walls stopping in mid-water.

- **The Sea Fort**: a round stone fort ~280 m out in the bay: a drivable plaza at 7 m with a
  roundabout round a red-and-white lighthouse (its lamp sweeps the bay at night), battlements round
  the rim, four turrets, a gateway arch over the entrance.
- **The Harbour Leap**: the bridge out to it on sea piles: two lanes, stone parapets, lamps, a pair
  of bascule towers with a high walkway and chains over the shipping channel, and a humped crest
  between them (a gentle hill at traffic speed, air at 80+ km/h). Lanes join the coastal ring and
  loop round the lighthouse, so police and traffic go out there too (no city jumps on it).
- **The Harbour Wheel**: a 60 m observation wheel on a stone pier beside the bridge foot, turning
  slowly with its cabins hanging level (SeaAndSky), rim lamps lit at night; walkway from the
  esplanade.
- **Promenade**: a stone balustrade with lamps along ~400 m of the south sea wall, open at the
  bridge and the wheel's walkway.
- **No underside**: a sea bed under the whole sea at -5.2 m (below the island's skirts and quay
  walls), and the chase camera never goes below the water line.
- Boats and ships keep clear of it (`CityLayout.is_open_water`). Minimap draws the bridge and fort.

## Rooftop Rumble on the city's own roofs (`Arena._build_rooftops`)

- No more steel decks on stilts: the battle floors are 5-7 existing towers' roofs, exactly as the
  city draws and collides them (heights 129-179 m in the current city). Candidates: plain towers
  within 430 m of downtown, roofs 30-260 m up, 14-60 m across, open sky over them (no crowned
  deco/stone towers: their corner piers block the edges).
- Links (added geometry only): `ramp` steep concrete climbs (up to 40 %), `road` elevated roads
  with lamp posts, `narrow` 4.4 m girder crossings, `bridge` steel bridges, and `gap` jump roads
  (the two longest flat roads have a 7 m gap in the middle with a chevroned lip each side: the
  take-off one way and the landing the other; ~50 km/h clears it). Kicker `jump`s between roofs
  are supported too, but this city has no towers close enough at the right heights. Wedges climb
  each roof's 0.3 m parapet lip onto a link. Amber strips mark the roof edges.
- Layout: clusters grown from every tower, the top 16 linked for real (shortest links first, never
  two crossing at a similar height or leaving a roof from the same spot) and scored after keeping
  the largest connected group, so every roof reaches every other.
- Roof plant on the battle roofs is hidden while a battle runs (`Arena.clear_roofs`, via
  `CityWorld.broken`) and comes back after; props never collide with cars.
- Start slots are checked against the physics (flat roof under, nothing solid over).
- Bots: route by cheapest path (jumps one way, a little dearer), line up tightly for narrow
  crossings, and commit to a jump flat out with the edge sense off until they land; a bot knocked
  onto a jump road goes for the end it faces.
- Out: off every surface and 5 m under the level the car was last on (or the lowest surface
  within 12 m, so jumping down is fine), or off for 3 s. Sparks and a crash where it went over;
  a knocked-out rival that hits the street far below explodes (`Arena.crashed_down`).
- `game.test_9c_battle_arenas` updated: roofs are the towers' own, links continuous except jump
  gaps, and it keeps watching after the player is out (it used to stop there, so whether it saw
  three knockouts depended on how fast the player's autopilot went over).
- `ARENA_DEBUG=1` prints every knockout (who, where, which piece).

## Diagonal Expressway (`src/world/expressway.gd`)

- An elevated dual carriageway (one 16 m/s lane each way, central barrier, edge barriers, lamps on
  the median) ~7.4 m over the Grand Diagonal: up a ramp out of the first roundabout east of the
  bridge landing, over the Spine / City Loop roundabout and the cathedral roundabout (pillars on the
  roundabout islands, under the City Loop viaduct), down a ramp after the last roundabout, then at
  street level to the coastal ring.
- Underneath, the Diagonal keeps one local lane each way (`Traffic.build_network` drops the inner
  lanes in the corridor; the express lanes are those lanes, lifted with `Expressway.height_at`), so
  side streets and roundabouts still connect. `Traffic._elevated` keeps deck lanes from joining
  street lanes under them; connectors never cut through a ramp's walls.
- Geometry is a set-piece kit like the bridge approach. The deck collides on the **street** layer
  (`CityLayout.street_obbs` → `CityWorld` "ExpresswayDeck"), so the AI's wall whiskers don't see a
  ramp as a wall; barriers, ramp walls and pillars collide as walls. City Loop piers skip the
  expressway's footprint. Jumps are never placed on it. The minimap draws it amber.
- Camera: the "lens above the ground" ray starts 1 m over the lens (from 3 m it found the deck
  overhead and popped the lens on top of it).
- Checked: road audit 0 dead ends; autopilot drives the whole length (132 km/h on the deck, down to
  the coast); the local lane under it and the roundabouts work.

# Status: 2026-11-13 (1.0.0, TestFlight)

## Feedback pass (from playing 0.5.0)

- **Camera fits the vehicle** (`ChaseCamera.size_fit`): distance, lens height, look-ahead and
  look-at height come from the body's real length and roof height (a touch of extra FOV for big
  ones). Normal cars keep the old framing; the Mammoth now sits ~3 m further back and ~5 m up, so
  the road ahead shows over the box instead of the box filling the screen. Test:
  `test_systems.test_camera_fits_the_vehicle`.
- **Headlights: the two dark circles are gone.** They were the visible "air beams" (two
  additive cones, one per lamp): from the chase camera each cone's dim tip read as a dark hole in
  the lit road. The beams (and `head_beam.gdshader`) are removed. Now: one main spot (42°, 75 m,
  softer edge) plus a wide, short, dim spill spot so the kerbs either side of the nose are lit.
- **Choppy clouds**: they drifted at 0.004 uv/s, under a pixel per frame, so 8-bit output stepped
  them about once a second. They drift ~6x faster now with a faster cross-flow detail layer
  (billowing instead of one sliding sheet), crisper edges, and the sky colours update every frame
  (they were set 4x a second, a visible judder at dusk with the day cycle on).
- **Civilian cars turn like cars** (`CivilianTraffic._pose`): the rear axle follows the lane and
  the nose points at the lane a wheelbase ahead (buses swing wide and their tails cut in), the
  front wheels steer into the bend, the body leans out a little, and it's all interpolated, so the
  heading no longer snaps at every 3 m path point. (They used to pivot on their middle with a
  heading that stepped and static front wheels.)
- **Road markings** (ground shader, from the road field: ring = hw 11, boulevards hw 13):
  - the coastal ring is an expressway: darker fresh surface, a hatched central reservation
    between solid lines, solid edge lines with a hard shoulder, long lane dashes;
  - boulevards: red bus lanes along the kerb on some stretches (solid line beside them);
  - streets: green cycle lanes on some, dashed give-way double lines at their junction mouths
    (boulevards and the ring keep solid stop lines);
  - big junctions get a criss-cross yellow box.
- **Exploring the middle of the city**:
  - **Cash drops** (`RepairPickups` with `kind = "cash"`): 4-9 gold coins on beacons, +600 points
    (chained) and +$120 each (added to the run's cash, `last_result.drop_cash`), gold dots on the
    minimap, always replaced somewhere new.
  - Repair stations and cash drops are placed by lane type: streets x1.6, boulevards x0.9, the
    coastal ring x0.12, never in junctions. (Weighting by length alone put lots of them on the
    long ring road, which pulled you round the edge.)

Not done (bigger jobs, worth doing next): real highways with on/off ramps and interchanges,
elevated sections, more roundabout types (they're all one style), and a hand-made cross-city
route with a reason to take it (e.g. a downtown score multiplier).

# Status: 2026-11-12 (1.0.0, release candidate)

## Completion pass for App Store submission

- **Bridge see-through patch fixed** (`BuildingMesher._bridge`): the road surface, markings, walkways
  and side girders were drawn from the west anchorage's far edge, but the deck you drive on (and
  the approach viaduct it joins) starts 16.5 m further west. Over the anchorage you saw bare stone
  2 m below an invisible road. Drawn from the same x as the collision deck now.
- **New app icon** (`src/ui/icon_art.gd` → `assets/icon_1024.png`, baked with the splash by
  `tools/make_splash.sh`): your amber getaway car from behind, twin stripes and wing, racing down a
  road into the red / blue glow of the police ahead. Opaque, no text. The old one was a dark render
  of a car's nose that read as a blur at home-screen size. `tools/icon_shot.gd` is retired.
- **First-launch stalls (CitySwing's 2.1 rejection)**, ported from CitySwing:
  - `ShaderPrewarm` draws every mid-game shader (sirens, head beams, paint, glass, particles,
    ad screens, rain, water, beacons...) and the StandardMaterial3D variants once behind the
    loading screen, so a fresh install doesn't compile them mid-chase.
  - 3-D pixel budget (`Settings.render_scale_cap`, presets' `pixels`: Low 1.2 MP, Medium 2.0 MP,
    High 2.8 MP) with MetalFX spatial upscaling on iPhone / iPad. Medium/High used to render the
    full panel (an iPhone is ~3 MP, a 13" iPad ~5.7 MP) with 4x MSAA.
  - `FrameGovernor`: dynamic resolution, eases the 3-D scale down when the GPU falls behind.
  - Soft shadow filter quality 1 on mobile (was 3).
- **Store pack** (`store/`): `APP_STORE.md` (fields, keywords, age-rating suggestions, privacy
  label, a pre-submit checklist), `description.txt`, `review_notes.txt`, `privacy-neverstop.html`,
  and the screenshot gallery (`store/screenshots/iphone69`, `ipad13`; `tools/store_shots.sh`
  renders genuine gameplay at native size, `tools/store_compose.sh` adds the headlines).
- Version 1.0.0 (project, iOS export preset, TestFlight workflow default).
- `--view=x,y,z` capture option: fixed lens looking at the car (how the bridge hole was found).

# Status: 2026-11-11 (0.5.0 + start-up and title, unreleased)

## Trees knock down

- Street and park trees were solid (`CityWorld.SOLID_PROPS`): they line every pavement and were
  too hard to avoid at speed. They're breakable street furniture now (`Destructibles`): the car
  loses 12-14 % of its speed and no health, the tree topples over the bonnet as a heavy piece of
  debris, with a thump, a lens punch, a haptic and **TIMBER +120** (chained; not in battles). It
  counts for "smash" contracts and Street Sweeper. Police and civilians knock trees down too.
  Bus shelters and planters stay solid.
- Fix (all furniture): the hit check measured height in the car's own frame, so a car pitched up
  a kerb could pass straight through an item's base. Height is now compared in world terms.
  Furniture also breaks from 1 m/s (was 4 m/s) since nothing breakable blocks you any more.
- Test: `game.test_8b_trees_are_knocked_down` (a clear run-up at 72 km/h: the tree is gone, the
  car drives on past it, no damage).

## Start-up and title screen

- **No Godot splash.** `assets/ui/splash.png` (the NEVER STOP logo on asphalt ink with a red / blue
  siren glow, baked from `src/ui/splash_art.gd` by `tools/make_splash.sh`) is the boot splash, the iOS
  launch screen (`storyboard/custom_image@2x/@3x`) and the web loader image. Its edges are the
  background colour, so letterboxing on iPad / wide iPhones has no seam.
- **Loading screen** (`src/ui/loading_screen.gd`): start-up builds the whole city (~5.5 s on this
  server) on a frozen frame after the splash. `Game._ready` now runs in five drawn stages behind the
  same image (fit-centred exactly like the splash, so the hand-over is invisible) with a red→blue
  progress line, a status line and a gameplay tip, holds a few frames while the first 3-D frames
  compile shaders, then zooms through the logo into the title. Headless runs (tests, benchmarks)
  build in one go as before.
- **Title redesign** (`Menus._build_title`):
  - Top bar: rank shield + name + XP bar + "N XP to <next rank>" (left), cash and a settings gear (right).
  - Mode cards: Pursuit / Sky Arena / Rooftop Rumble, each with a drawn icon and your record in it
    ("Beat 18,477", "2 won of 18"). A card selects; PLAY (now the only primary action) starts it, with
    "PURSUIT · KESTREL · DOWNTOWN" underneath. Modes no longer start on one tap from the title.
  - Dock: Garage / Records / How to play with icons.
  - The attract camera frames your car on the right third (`ChaseCamera.frame_shift`), clear of
    the panels; edge shading top and bottom so the bar and dock read over bright streets.
  - The daily streak bonus is a one-off banner with a chime, not a permanent chip.
  - Blocks fade up in sequence; PLAY fades through black so the cut to the start spot isn't seen
    (both skipped with Reduce motion). Gamepad / keyboard focus starts on PLAY.
- **Safe area**: every menu screen's margins now keep clear of the notch / home indicator (the HUD
  and touch controls already did; menus sat 64 canvas px from the edge, inside the notch on iPhone).
- Test: `game.test_9d_title_screen` (all title controls on screen, card selects without starting,
  PLAY starts the selected mode, camera framing on the title and centred in the chase).
- Checked here at 16:9, 4:3 (iPad) and 19.5:9 (iPhone) under Xvfb. Needs a person: the launch →
  splash → loading → title sequence on a real iPhone (load time there), and whether one extra tap to
  pick a battle mode is fine.

# Status: 2026-11-11 (0.4.0)

## 0.5.0: battle modes, tighter turning, bigger stick, police from ahead

- **Turning** (`Car.TURN`, `LOW_SPEED_PIVOT`, `DRIFT_PATH`): at town speeds (fading out by
  ~50 km/h) full lock pivots the car tighter and may rotate further past tyre grip; held drifts
  curve 1.25x tyre grip (was 0.8x, so a slide used to run wider than gripping). U-turn at
  30 km/h: 1.25-2.05 s and 5-10 m wide (was 1.7-2.9 s, 8-14 m); 60 km/h unchanged for grip cars,
  RWD cars 33-43 m (was 39-49). High-speed handling unchanged (steering tests pass).
  `test_steering.test_u_turns` checks it.
- **Smart stick**: radius 115 (was 72), knob 46, brake 36 px / NOS 54 px / drift 72 px down /
  up / sideways (drift was 32 px, so steering on the stick kept pulling the handbrake), sits
  further in from the corner; JUMP / DROP buttons 90 px.
- **Police come from ahead**: units start on one of the player's possible onward routes
  (random routes through the road graph), usually just round a corner off it, never behind;
  units waiting to come in hold ahead and to the sides instead of behind the camera. Heat 3,
  40 s: 28 / 31 started ahead, 13 / 16 reached the player as cars from in front, 0 seen
  appearing. `game.test_2_police_arrive_fairly` checks >= 80 % ahead.

## Battle modes (Sky Arena, Rooftop Rumble)

Two new modes on the title screen under PLAY (`Game.start_mode`, `--mode=sky|rooftops`;
`src/modes/arena.gd`). Ten cars (yours plus one of each of the other nine garage cars, some with
ram bars / plating), no police, no traffic, no rails: whoever goes over the edge is out, last
car standing wins. 3-2-1 countdown with everyone held; HUD shows cars left and your knockouts;
minimap shows rivals; results show your finish, knockouts and a cash bonus (win $2,500,
otherwise $150 per car you outlasted); Records shows wins / best finish per mode
(`SaveData.data["battles"]`).

- **Sky Arena**: a 64 m floating disc 72 m above the nearest open spot to downtown (picked from
  the layout so no building reaches it), hazard-striped rim, glowing edge and thrusters underneath.
- **Rooftop Rumble**: steel decks on five of the tallest business towers (decks ~330 m up), joined
  by five open girder bridges. Decks may stand up to 24 m over their roof on a frame so towers of
  different heights meet with gentle ramps (≤ 20 %); a thin mast through a deck's middle stays
  as a pillar. Chosen from the layout at start-up (~80 ms).
- **Rivals** (`Arena.Bot`): drive at a victim with `AIDriver` (rams on), route deck to deck over
  the bridges, cap their speed by the deck left ahead so they can stop, back off when the nose is
  over the edge, shove what they hit, spread out (a car hunted by two others is less appealing),
  and are righted when flipped. Knockout credit goes to whoever last touched the car (contact
  checks, so slow pushes count) within 4 s. Mines / caltrops work on rivals.
- Test: `game.test_9c_battle_arenas` (arena placement, slots and bridge ramps drivable, decks
  connected, cars held during the countdown, knockouts happen, city restored afterwards).
- Not published / not on TestFlight yet. Needs a person: whether the fights feel fair on touch,
  the arena sizes, how hard the rivals are, and frame rate on a real iPhone with ten cars.

## 0.4.1: smart stick, harder-hitting crashes, water and ghost-police fixes

- **Smart stick** (Settings → Right hand → Smart stick, the default). Thumb down
  anywhere on the right half = gas; drag down = brake (held = reverse), up = gas
  + NOS (cars with nitro), sideways = drift (and steers, if the left thumb is
  free). Diagonals combine. A haptic tick marks each zone. "Pedals" and "Auto
  gas" are still there. JUMP / DROP sit up the right edge.
- **Rams** (`Game._ram`): driving into a car (closing ≥ 6 m/s, us the faster one)
  shoves and spins it with a pop, gives back part of our speed, hit-stop + lens
  punch, a low crunch layer, the victim's paint flying, a panel ripped off on
  big hits, and SLAM / BIG SLAM / SMASH points without breaking the chain. A cop
  wrecked within 1.5 s of contact = TAKEDOWN with a short slow-motion beat. Time
  effects are off with Reduce motion and in headless runs.
- **Water**: the collision floor sits 1.4 m under the surface, so cars used to
  drive about on the bottom. Now `Car.in_water`: engine dead, heavy drag, a
  splash; the player is fished back onto a dry road after 1.4 s, police are
  written off, sunk civilians recycled.
- **Ghost police**: units on the road graph (over the car budget, or waiting to
  come in out of view) used to drive right up to the player with no car, which
  left map dots with nothing there (and civilians pulled over for them). They now
  hold 150 m out, slip to an out-of-view spot if the player drives up to them,
  and show on the minimap as hollow rings. `test_2b` counts ghosts (0) and wet
  police (0); `test_2d_water_and_ramming` is new.
- Needs a person: stick thresholds on a real iPad / iPhone; whether hit-stop
  feels punchy or stuttery.

## 0.4.0: iPad, police fixes, breakable cars, repair stations, the Workshop

- **iPad.** The iOS build now targets iPhone and iPad (`targeted_device_family=2`, Xcode `TARGETED_DEVICE_FAMILY = "1,2"`,
  iPad icons 152/167 generated, landscape full-screen as before). On a 4:3 screen the chase camera keeps the 16:9
  horizontal field of view (more sky and street above, nothing cropped at the sides) and so does the garage preview.
  Touch controls are scaled by real screen size (`TouchDrive.control_scale`: canvas units are ~2.3x bigger in the
  hand on a 12.9" iPad than on an iPhone), so pedals and the steering slide stay thumb-sized; they still come out a
  little larger than on a phone. Not checked on a real iPad yet.
- **Police / map bugs** (new `game.test_2b_police_stay_sane`: a 90 s heat-5 chase, every police car sampled
  twice a second; checked on 10 seeds):
  - Police nosed into a wall or wreck sat there for good: the whiskers held the target speed at 0 but the throttle
    formula still gave 0.4, under the car's 0.5 stuck threshold, so recovery never started. The driver now backs out
    after 0.9 s blocked, and the stuck threshold is 0.3.
  - Crippled police (front end at 100 %) reversed in circles forever: the "stuck 6 s and damaged = wreck" rule never
    fired because the AI's own reverse reset the stuck timer. The director now has a watchdog that measures real
    progress: a unit that goes nowhere, wanders off the road (away from the player) or ends up inside a building's
    collision is put back on the road graph out of view, or written off if crippled and in view.
  - Demoted units kept the car's off-road position, so their minimap dot (and the next spawn) could sit inside a
    block; they now snap to the nearest lane.
  - A wreck was occasionally shot 130 m into the air by the solver (squeezed out of a pile-up); cars are now capped
    at 18 m/s upwards and 95 m/s overall.
  - Before: 2 inside buildings, 4 stuck per 90 s run. After: 0 inside, 0 stuck, 0 falling through, every map marker on
    a road (off-road counts are cars chasing across plazas).
- **Breakable cars.** Bumpers, bonnet, boot and both doors wear per hit and fall off (`Car.parts`, `part_lost`):
  the panel flies off as debris (16 pieces shared, 9 s each) and primed bare metal shows where it was. A side whose
  panel is gone takes 25 % more per missing panel. Done by filtering the body's index buffer (no extra draw calls
  until something falls off). Police and civilians lose panels too.
- **The engine never dies.** The player's car can't be wrecked by damage any more (`Car.immortal`): health bottoms
  out at 20 %, power at 62 %, with heavy smoke. Busted still means boxed in and stopped.
- **Repair stations** (`src/world/repair_pickups.gd`): green beacons 70 m tall, a spinning wrench-cross and a ring
  on the road. Always 3-6 in the city (a run starts with 4-5; a used one is replaced at once, 230 m+ from the player;
  another appears every 18-32 s up to 6), at least 200 m apart, anywhere on the road network. Drive through one:
  panels back on, dents out, tyres fixed, +250. The minimap shows them and pins the nearest to its rim; the HUD shows
  "REPAIR 340 m" with an arrow once the car is damaged.
- **Workshop** (garage tab; `CarCatalog.MODS`, `src/vehicle/battle_kit.gd`), Arena-style battle conversions that
  show on the car (garage preview and in the chase) and can be knocked off again:
  - Ram Bar: push bar (rams 1.5x, nose takes 40 % less) / spiked plough (2.2x, 60 % less).
  - Armour Plating: light / heavy / Juggernaut (-20/-35/-50 % damage, heavier, slightly slower). The plates are parts
    themselves: a hit wears the plate first and it falls off before the bodywork is touched. Juggernaut adds window cages.
  - Spiked Wheels: side swipes shred police tyres and hit 1.3x harder.
  - Hydraulics: JUMP hops ~3 m every 6 s / ~5 m every 4 s (over roadblocks and spike strips).
  - Rear dropper: Caltrops (3/5 charges, puncture police tyres) or Proximity Mines (2/4, wreck the police car that
    finds one and throw nearby ones about); one fitted at a time, charges refill.
  - Controls: touch JUMP / DROP buttons above BRAKE / DRIFT (with recharge rings), keys E / Q, pad B / LB.
- HUD: a top-down diagram of the car's panels beside the damage bar (and the plates round it).
- Sounds (synthesised, `gen_sounds.py assets/audio battle`): repair, panel off, explosion, hydraulics, drop.
- Tests: 38 unit/physics + 14 whole-game, all passing (new: panels fall off / engine never dies / repair; Workshop
  mods; police sanity; repairs + battle kit). Swarm benchmark (heat 9, 105 units, Medium) avg 10.8 ms / p95 14.8
  (0.3.2 code on the same seed: 13.2 / 17.7). Web build 13/13 in Chromium. iOS Xcode project exports.
- `tools/lineup.sh` takes mods and missing panels: `marlin+ram2+plating3+spikes1+mines2~bumper_f~door_l`.
- **Not checked by a person yet:** iPad layout and control size on a real iPad, the feel of losing panels, whether
  3-6 repair stations is the right number for the map size, Workshop prices against the cash curve.

# Status: 2026-11-09 (0.3.2)

## 0.3.2: driving pass (`tests/test_driving.gd`, every car, every manoeuvre)

Measured before → after; each is now a test with a target.

| Manoeuvre | Before | After |
|---|---|---|
| Lift off GAS at 100 km/h | 0.4 m/s² (coasted: 97 km/h after 2 s) | ~2.1 m/s² engine braking (85 km/h after 2 s) |
| Brake hard mid-corner at 90 km/h | every car slid to ~65° (spin) | 10–15°: ABS keeps cornering grip; the drift assist (which holds a slide) now only engages for the handbrake or power-oversteer |
| GAS while rolling backwards | slow to change direction | brakes first, then drives off (+27 km/h in 1.5 s from −22) |
| Nitro, 2 s from 100 km/h | Brute +11 km/h (boost went into rear wheelspin) | a direct push: +20 to +53 km/h on every car |
| Player hit by police | full spin carried through | spin halved at the hit, 0.6 s of strong stability after |
| Keyboard steering ramp | 0.31 s to full lock | 0.15 s |

Already good and now guarded by tests: lane change at 100 km/h (4.3–5.7 m sideways, settles straight, ≤ 6° slip),
slalom at 80 km/h (≤ 7° slip, keeps pace), handbrake flick at 60 km/h (70–83° in 1 s, drives away clean),
turning circle at 15 km/h (4.2–6.9 m), glancing a wall at 30°/90 km/h (keeps 63–68 km/h, no spin-out).

Also: the test runner's watchdog used game time, which `--fixed-fps` runs much faster than real time, so a
long but healthy suite was killed at "600 s"; it now uses wall-clock time (full unit suite: 12 s).


## 0.3.1: feedback from the first iPhone build

- **Headlights**: two dark discs in the light pool. Each lamp had its own spotlight inside the lamp housing, which
  shadowed its own light. Now one soft, wide spotlight from just ahead of the bumper, no self-shadowing.
- **Steering too weak / no sharp turns**: full lock is now an arcade turn (allowed ~1.7x past plain tyre grip, a turn
  assist brings the nose round, a path-follow force swings the direction of travel with the nose instead of sliding
  wide), wheels reach lock twice as fast. Measured at 90 km/h full lock: 0.53 → 0.79–1.05 rad/s (turning circle
  ~47 m → ~28 m); nose response 0.15–0.22 s; overshoot ≤ 4 %; no rollover at full lock at 144 km/h. Touch slider
  full lock 105 → 85 px. `test_steering` now requires > 0.75 rad/s at full lock.
- **Blurry / blotchy graphics**: Medium (the phone default) rendered 3-D at 85 % and stretched it bilinearly. Now
  full resolution on Medium/High with 4x MSAA, 8x anisotropic filtering, a 4096 shadow map; Low upscales with FSR.
  The road-marking field was sampled every 2 m (smeared paint, blotchy junctions): now 1.25 m (+0.7 s startup here).
- **Build-up too slow, too few police**: heat 2 at 15 s (was 40 s), heat 6 at ~2 min (was ~7 min), then +1 every
  45 s. 3 police from the start (was 1); heat 6 brings 22 chasing cars and 60 units (was 13 / 34); several dispatched
  at once; roadblocks from heat 2, helicopter and spikes from heat 3. Physical police cap: Low 12 / Medium 18 /
  High 24 (was 8 / 12 / 16). Heat-8 swarm on this server, Medium: 18 cars, 105 units, frame avg 10.4 ms,
  p95 13.8 ms; High: 24 cars, avg 12.2, p95 16.8. Heat challenges moved up to match.


## 0.3.0: controls, steering, car designs, a finished game loop

- **Press to accelerate.** Touch now has a tall GAS pedal (far right) with BRAKE beside it; the thumb rocks between
  them without lifting. Keyboard needs W / ↑, pad RT. Settings → Accelerate → Auto brings back the always-on throttle.
  Steering slider: 105 px to full lock (was 80) with a 5 px dead zone; tilt has a small dead zone. NOS shows its tank.
- **Steering model fixed** (`Car.max_steer_angle`, new `tests/test_steering.gd`). Measured before: at 110 km/h a
  60 % steering step overshot the target yaw rate by 40–72 % within 50 ms (the nose snapped in, then backed off), and
  60 % input already saturated grip, so the top of the range did nothing. Now full lock at every speed asks for just
  over what the tyres can deliver, the wheel takes a constant ~0.17 s from centre to lock, and a stability control
  catches yaw beyond what the steering asks for. After: overshoot ≤ 20 % on every car, steering is proportional across
  the range, full-lock grip turns don't fall into drift mode, let-go settles in ~0.2 s.
- **Car designs** (`tools/blender/build_vehicles.py`): the wheel rim "lip" was a solid disc that hid the spokes, so
  every alloy read as a flat silver hubcap; it is a ring now (spokes, discs and calipers show). Tyres fill the arches
  (arch gap 75 → 45 mm), bigger wheels on the sporty cars, body-colour flares and dark sills for stance. The Kestrel
  is a proper hot hatch (was a one-box people-carrier silhouette); the Marlin has a lower, longer glasshouse and a
  blunter nose; the Stiletto's wing is smaller. Physics sizes follow the models as before.
- **Contracts** (`src/core/contracts.gd`): three rolling objectives on the HUD (near misses, wrecks, drift, air, top
  speed, distance, chain, smashing street furniture, roadblocks). Each pays score through the chain plus cash; a
  harder one replaces it.
- **Career ranks**: every point scored is XP; 11 ranks from Joyrider to Never Stop, each rank-up pays cash. Shown on
  the title, results and records.
- **First-run coach**: GAS → steer both ways → brake → drift → goal, one prompt at a time; each gives up after 25 s.
- **How to Play** screen (controls for touch / keys / pad, the rules). 8 new challenges (22 total).
- **Car switching fixed.** The garage's ◀ ▶ buttons sat under the details column, which grew taller than the
  screen, so they were cut off (and off-screen behind an iPhone's safe area). The switcher now sits under the car,
  always visible, with a dots indicator. Also fixed: after switching car, the effects and street-furniture systems
  hit the freed old car (a script error every frame until the list refreshed). `game.test_9` now drives the real
  buttons (Next → Buy → Prev → Drive → Back → Play), checks each is on screen and that the chase uses the chosen car.
- **UI redesign, minimal / Arcade-style**: frosted-glass cards, pill buttons, sentence-case headings, one amber
  accent. Garage: a details card with tabs – Performance (each upgrade shows the stat it improves, the next level as
  a ghost bar, level pips, one price button), Style (paint swatches, wheels), Start (start location) – and one main
  action under the car (Buy / Drive this / Selected). Touch controls: glass pedals with a single chevron, glass
  round buttons. HUD panels are rounded.
- **Completion pass**:
  - Auto-pause when the app is backgrounded or loses focus (call, home swipe, notification centre), and the save is
    flushed when iOS suspends or closes the app.
  - Controller / keyboard: B or Esc goes back on every screen and resumes from pause (no instant re-pause); LB / RB or
    Q / E switch car in the garage.
  - Settings: High-contrast HUD (it was a setting nothing used; now solid backing behind every readout), Replay
    tutorial, Reset everything (two taps), About (version, credits, privacy statement, Godot's licence text).
  - Daily streak bonus on the title ($250 rising to $2,500 on day 7; a missed day restarts the streak).
  - Music: a menu theme and a PEAK layer (arpeggio, 16th hats, stabs) from heat 5, both synthesised like the rest
    (`gen_sounds.py ... music_extra`); the menu theme crossfades with the chase bed.
  - iOS marketing version 0.3.0 (export preset and the TestFlight workflow default).
- Tests: 26 unit/physics + 12 whole-game, all passing; packaged Linux self-test OK; web build 13/13 in Chromium;
  iOS Xcode project exports (the .ipa itself needs macOS / the TestFlight workflow).
- **Still needs a person** (can't be done from this server): playing it on an iPhone (touch feel, steering,
  FPS/thermals), listening to the new music and the sound mix, a difficulty pass with real players, App Store
  screenshots and listing.
- Not checked by a person yet: the new pedals and steering on a phone.

# Status: 2026-11-07 (vehicles pass 2, unreleased)

## Kerbs, handling, smoke, headlights, car looks (2026-11-07)

- **Kerbs and low ledges no longer crash you.** The physics hull floor sits at 0.3 m (kerbs are 0.15 m) with wedged
  nose/tail, the damper speed is capped (no launch when a wheel drops onto a kerb), and anything up to 0.62 m tall
  that the hull touches low down is climbed: the car hops up and keeps its speed, with no damage. Walls still crash
  (a probe ray checks the obstacle's real height). New test `test_kerbs_and_low_ledges_are_driven_over`: on the old
  physics the Stiletto and Kestrel stopped dead (health 0.81 / 0.87); now all six cases climb at 36-58 km/h, no damage.
- **Steering**: unwinding and counter-steer are 1.7x quicker than turning in; the straight-line hold blends out with
  steering instead of switching off at 4 %.
- **Smoke never blinds you**: every puff fades out near the camera and as it fills the screen; tyre smoke is lower,
  thinner and shorter-lived; engine smoke streams back with speed; lumpy rotating puffs instead of discs; dust fades too.
- **Headlights**: player car has two real spotlights (shadows on HIGH) plus a faint visible beam, night only; every
  car gets lamp glows at night (one draw call per car); lenses and tail lamps brighten at night.
- **Looks**: car paint shader with sky reflections, horizon line, sun glint and fake occlusion; glass reflects the sky;
  wheels rebuilt (dark deep wells, brake discs, red calipers that don't spin, sidewall band, brighter alloy).
- Not checked by a person yet: the new kerb behaviour and steering on a phone.

# Status: 2026-11-06 (0.2.0)

## 0.2.0 (2026-11-06, later): vehicles, lighting, bridge

- **Cars rebuilt** (`tools/blender/build_vehicles.py` v2): section-lofted bodies with hard creases, lamps/grilles/vents/
  seams/livery ray-projected onto the surface, wings, exhausts, bull bars, cargo boxes. Review renders:
  `tools/lineup.sh "<ids>" <name>` (real game lighting on the bridge deck).
- **Ten player cars**, four new: Scout (rally hatch), Goliath (lifted pickup), Mammoth (7 t cab-over truck), Stiletto
  (wedge hypercar). Each has a perk that really changes play (ram damage, run-flat tyres, self-repair, score
  multipliers, longer combo window, faster nitro) and its own upgrade limits (1–5 levels per upgrade, per-car pricing).
  Physics sizes come from the models (`assets/vehicles/body_dims.gd`, generated).
  Measured on the bench: 0–100 km/h from 2.8 s (Stiletto) to 7.1 s (Mammoth); no car rolls at full lock at 144 km/h.
- **Civilian traffic** has its own models: compacts, saloons, taxis, SUVs, vans, box trucks, buses (length-aware gaps).
- **Police** rebuilt with proper liveries (patrol white doors, interceptor chequer + stripes, heavy battenburg).
- **Lighting**: sun shadow opacity 0.62, more ambient fill, contrast 1.03, lighter asphalt: shaded streets stay readable.
- **Road gaps**: the bridge deck stopped 16 m short of the approach viaduct (a 2 m drop onto the west anchorage that
  trapped cars). Fixed, and `game.test_0_roads_are_continuous` now ray-casts all ~47,000 lane points: 0 holes; 4 points
  with a 0.64 m step where the island ramp meets its roundabout (cosmetic for kinematic civilians; still listed).
- Not checked by a person yet: how the new cars feel to drive on a phone, and whether the heavy trucks are fun.

## Working and tested
- **Standalone project**, city copied from CitySwing (CitySwing untouched).
  Road audit: ~38 km, both lands joined over the bridge, 0 dead ends, 99.9 %
  of graph nodes reach the centre.
- **Driving** (`test_vehicle`, 9 checks): 0–100 km/h 5.2 s (Kestrel) to 3.0 s
  (Halcyon), 100–0 in 27 m, no rollover at full lock at 144 km/h on any car,
  handbrake drifts held at ~34° and recovered, ramp jumps land on four
  wheels, wall hits damage the side that hit. Six distinct cars.
- **Pursuit**: heat 1→6 then climbing, 5 roles, tiers A–D, roadblocks with
  escapable gaps (announced), spike strips (heat 4+), helicopter (heat 4+),
  wrecks that stay as obstacles. Game tests: every spawn/promotion out of view
  and at a fair distance; a lone touch doesn't bust you; a stopped car
  surrounded is busted; results shown.
- **Civilians, destruction, jumps**, scoring with chains, offline progression
  (cash, 6 cars, 4 upgrade tracks, 10 paints, 5 wheels, 5 starts,
  14 challenges, records, history), garage turntable, settings, pause,
  results with instant RETRY, synthesised audio, particles/skids/dents.
- **Exports**: Linux packaged self-test OK; web build passes 12/12 browser
  checks in Chromium (iPhone 13 landscape, real touch: PLAY, slide steering
  both ways, two-finger brake + steer, pause); iOS Xcode project exports.
- 30 automated tests (20 unit/physics/road, 10 whole-game incl. a 5-minute
  session with bounded nodes/memory).

## Not done / honest gaps
- **No iPhone testing at all** – no device FPS, no thermal, no real touch
  feel. The touch layout is checked only in an emulated browser.
- **Nobody has played it with hands yet.** Handling and escalation were
  tuned with numeric tests and an autopilot; the feel of steering, drift
  and the difficulty curve need a human playtest (expect retuning of
  `CarCatalog` and `PursuitDirector.HEAT_AT`).
- **Balance flags**: an autopilot driver lasts ~1–4 min; police sometimes
  lose the player for stretches at heat 3–4 (they drop to tier C and catch
  up); a stationary car at heat 4 took ~40 s to be busted (units must drive
  in from ≥170 m).
- Not yet done from the brief: traffic lights/junction logic for civilians,
  elevated motorway / tunnels / car parks (the map is CitySwing's road
  network plus ramps – no new road geometry), detachable panels (dents are
  vertex deformation only), broken-headlight effects, vehicle LOD meshes
  (police/civilian bodies are ~5k triangles each, drawn at all distances),
  tilt steering is untested on hardware, controller menu navigation is
  untested, the app icon is a first pass, no music beyond two synthesised
  stems, sounds have not been listened to by a person.
- Civilian cars use the player-car bodies in muted colours (consistent
  style, but a smaller variety than real traffic).

## Next priorities
1. Hands-on playtest on an iPhone (Xcode build) – handling feel, touch,
   FPS with Settings → Show performance; retune from that.
2. LOD meshes for vehicles; check GPU cost of 16 cars + particles at night.
3. Junction logic for civilians; road set pieces (elevated section, tunnel,
   car park ramp) for the "dramatic jumps / hidden routes" brief.
4. Balance pass on heat timings and bust time with real players.
