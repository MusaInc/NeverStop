# NEVER STOP UI (identity 2026-12)

Built round the supplied logo (`assets/brand/ns_logo_master.jpg`): brushed
silver lettering, one red slash, red rules either side of the wordmark, a wet
road and black fog. Everything is drawn in code; the tokens and pieces live in
`src/ui/ui_style.gd`.

## Tokens
| Token | Value | Use |
|---|---|---|
| `BLACK` `GRAPHITE` `GRAPHITE_HI` `STEEL` | #050607 #0D0F12 #171A1E #2A2E34 | backgrounds, plates, rows |
| `TITANIUM` `SILVER` `WHITE` | #8E959E #D5D9DE #F3F4F6 | secondary text, figures, primary text |
| `RED` / `RED_HOT` / `RED_DEEP` | #E5121C #FF333B #6E0A0F | the one accent: PLAY, selection, rules, alerts |
| `BLUE` | #2F7BFF | police information only (units, dispatch, warnings) |
| `NOS` | #A8E6FF | nitrous (paler than police blue) |
| `GREEN` | #3BE07F | repair stations |
| `WARN` | #FFB23D | caution (wear, heat) |
| `DIM` `FAINT` | silver at 56 % / 22 % | labels, tracks |
| `SLANT` | 0.26 | the house lean (x per y) for plates and buttons |

Legacy names (`AMBER`, `GOLD`, `INK`, `TEAL`) still resolve, to red / silver /
black / blue.

## Type
Saira (SIL OFL) — `UiStyle.font(role)`:
- `display` (alias `black`): Saira Italic, weight 800, width 112 — titles, figures.
- `wide`: Saira Italic 600 at width 125, tracked — the logo's line.
- `bold` / `semibold` / `medium`: Saira Condensed — UI text and body.
- `caps`: Saira Condensed Bold, tracked +2 — labels, always in capitals.

## Pieces
- Buttons (`UiStyle.style_button(b, kind)`): `primary` is the NS mark — a
  silver plate in the logo's own gradient (`UiStyle.METAL`, dark `METAL_INK`
  type) with the red slash cap after a parallel gap, drawn by
  `UiStyle.MetalFace` (2026-12-10, from the redrawn logo); secondary graphite
  slants with a red edge on hover; tabs; ghost. Accent slashes use the logo's
  lean `UiStyle.LEAN` (0.48, measured off the artwork; `UiStyle.slash`);
  section labels are the logo's "— NEVER STOP —" line (red rule + `wide`).
- Panels: flat graphite, square corners, a hairline top edge; no glass.
- Draw helpers: `slant`, `slant_outline`, `rule` (the logo's tapering red
  rule), `text` (with shadow), `caps`.
- Motion: `UiStyle.enter` (fade + slide, staggered), the menu `Wipe` (slanted
  black panel with a red leading edge, the NS mark in the middle), the logo
  light sweep (`logo_sweep.gdshader`), the results count-up and final-score
  landing. Reduce motion turns them into plain fades.
- Sound: `ui_click`, `ui_tick` (focus moves, keyboard / pad), `ui_whoosh`
  (wipes), `ui_confirm` (purchases), `ui_stamp` (BUSTED, final score).
  Haptics on presses, purchases, the stamp and the count-up.

## Screens
Title (cinematic camera on your car, `ChaseCamera.cinema`), Garage showroom
(`GarageView`: black studio, lacquer floor, softbox reflections, red rim;
specs against the car you drive), Maps (districts + arenas), Career, Settings,
How to play, About, Pause, Results, the loading intro (logo art, light sweep,
red progress rule), and in-run: HUD, the PURSUIT title card, the BUSTED /
CHAMPION stamp.

Before/after captures: `tools/ui_shots.sh <label>` → `screenshots/ui_<label>/`.
