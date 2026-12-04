# NEVER STOP – next-generation overhaul (branch `next-gen`, from 1.3.1 / 25412da)

Started 2026-12-04. Source library: **WorldState 0.33.0** (`MusaInc/CityEmpire` c379f23), read
only – exported with `git archive` to a scratch folder, never checked out or edited.
Rule: take WorldState's best *stable* implementation, keep NEVER STOP's identity, handling and
game rules. Every transfer is a 3-way merge where a common ancestor exists (WorldState 6c78add
for everything the 20 Nov cross-game pass shared; NEVER STOP e6f4bca for code WorldState forked
from NEVER STOP on 13 Nov), so NEVER STOP's own changes survive.

## Audit (start of the overhaul)

Baseline: unit 53/53, game tests 19/19. Captures (`before` worktree at f75e67e).

| Area | NEVER STOP 1.3.1 | WorldState 0.33 | Gap |
|---|---|---|---|
| Vehicle bodies | Kestrel meshes (20 Nov), flat materials | same meshes + Blender UV unwrap, baked AO/cavity/edge maps, tiled PBR library (paint peel, leather, rubber, tread, sidewall lettering, rotor) | large |
| Vehicle damage | breakable panels, side dents, bare frame | + localised lamps/glass cracks/tyres/struts/radiator/overheat, scrapes + paint transfer, exposed internals, debris budget | large |
| Vehicle physics | the reference (arcade grip, U-turns, drift assist) | NEVER STOP's Car + asymmetric damping, wheel inertia, Ackermann, weight-transfer pose; *snappier* turning constants | keep NS handling, take the rest |
| Ground / roads | flat asphalt, garish yellow box hatching | packed PBR asphalt/pavement scans, wet sheen, puddle mirrors, rain splashes, worn paint | large |
| Buildings | procedural facades | + CC0 wall/brick/metal/concrete detail, structures (viaducts, bridges) textured | medium |
| Lighting | 2 splits, hard 0.62 shadow, LUT grade | AgX, blended splits + PCF blur, night rebalance (lamps/shopfronts/headlights carry the night), bright/haze/showers weather, dawn mist | large |
| Water / sky | older wave + sky | wave trains + glitter, two cloud layers | medium |
| Audio | AudioDirector engines per car | same samples (CarAudio was built from NS's wavs) + ambience | small |
| UI | Outfit, frosted panels, cluttered HUD (heat bars + unit count + 3 contract cards + chain) | Glass design system (Inter / SF Pro), corner-anchored HUD | large (HUD) |
| Performance | FrameGovernor, ShaderPrewarm, Prof | + DeviceProfile, LoadPacer, bench harness, budgets | medium |

## Transfer matrix

| WorldState system | Suitability | Adaptation | Status |
|---|---|---|---|
| VehicleTex + baked vehicle GLBs (`assets/vehicles`, `tex/`) | high | NS body set only (no `_lod1`/`_traffic` player variants); door-entry meshes skipped (no on-foot) | **done** |
| CarVisual (merged), car_surface / wheel_rubber / brake_rotor / lamp_lens / reverse_lamp / glass damage | high | VehicleAccess seat profile replaced by a size estimate | **done** |
| Car localised damage, scrapes, wheel inertia, Ackermann, asymmetric damping, body pitch/roll | high | WorldState's sharper turning (TURN 2.55, steer 0.075 s, turn 1.9, path-follow 3.8) **not** taken – it snapped heavy cars into drifts (test_hard_turn_stays_a_grip_turn) | **done** |
| Car kickdown / park lock / reverse_enabled | n/a | dormant (WorldState-only callers) | merged, unused |
| VehicleFx (tyre spray, ripples, damage FX) | high | – | **done** |
| ground / building / water / sky / hinterland / look / traffic / pedestrian shaders | high | expressway ring paint kept; yellow box hatch dropped; clouds 4× faster (sub-pixel drift judders on 8-bit) | **done** |
| PBR detail textures | high | CC0 Poly Haven + owner studies, 16 MB | **done** |
| Atmosphere (lighting/weather model) | high | NS day 05:30–18:30 kept (WorldState's long day is WorldState-only); no interiors; shade ≤ 0.80 opacity (readability at speed); puddles only from rain | **done** |
| WaterMirror (planar reflection) | low | an extra full render of the scene: wrong trade for a 60 fps chase | skipped |
| CityReflections (box probes) | medium | probe updates cost frames at 40 m/s; fake_reflect fallback carries it | skipped (Low path) |
| LampLights (real spot lights near camera) | medium | candidate for High preset | later |
| Tree impostors / card foliage / InfraKit | medium | need their mesher/kit builders; big asset set | later |
| DeviceProfile + FrameGovernor 30/60 | high | per-device budgets | planned |
| LoadPacer | medium | NS loads in ~seconds with its own LoadingScreen | later |
| Glass UI system | medium | design language only; NS keeps Outfit + its own accent | planned (HUD redesign) |
| CarAudio | low | NS already has the source samples | – |
| Economy, characters, interiors, Skyport, careers | none | WorldState-only | never |

## Stages

1. Vehicles (done) 2. World look (done) 3. HUD + menus 4. Driving feel / camera / controls
5. Pursuit AI audit 6. Audio + haptics 7. Performance profile 8. Defect audit + release prep.
