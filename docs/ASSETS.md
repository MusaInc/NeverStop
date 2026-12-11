# Assets and licences

Everything in the game is original to Musa Studios except the fonts (SIL OFL) and a few CC0 surface scans (Poly Haven). Audited for the 3.1.0 release candidate, 2026-12-09.

| Asset | Source | Licence |
|---|---|---|
| City generation, building/ground meshing, shaders, atmosphere, props, trains, ad screens (`src/world/`, `assets/models/`, `assets/ads/`) | Copied from CitySwing (Musa Studios), adapted | Musa Studios own work |
| Vehicles (`assets/vehicles/*.glb`) | `tools/blender/build_vehicles.py`, procedural | Musa Studios own work (original designs, no real makes/logos) |
| Sounds and music (`assets/audio/*.wav`) | `tools/audio/gen_sounds.py`, synthesised with numpy | Musa Studios own work |
| `assets/audio/city_ambience.wav` | CitySwing's synthesised ambience (`gen_audio.py`) | Musa Studios own work |
| Outfit font (`assets/fonts/`) | Google Fonts | SIL Open Font License 1.1 (`assets/fonts/OFL-Outfit.txt`) |
| Saira / Saira Condensed fonts (`assets/fonts/saira/`, the UI typeface since 2026-12) | Google Fonts (github.com/google/fonts, Omnibus-Type) | SIL Open Font License 1.1 (`assets/fonts/saira/OFL.txt`) |
| Oswald font (`assets/fonts/brand/Oswald.ttf`, Skyport signage) | Google Fonts, via WorldState | SIL Open Font License 1.1 (`assets/fonts/brand/OFL-oswald.txt`) |
| PBR detail textures (`assets/textures/pbr/`) | Poly Haven scans (CC0) + owner's colour studies; see `assets/textures/pbr/SOURCES.md` | CC0 / Musa Studios |
| World atlases (`assets/world/`: foliage, graffiti, tree impostors, sea bed, shop signs) | WorldState tools (`build_foliage_cards.py`, `make_atlas.py`, `bake_tree_impostors.py`, `bake_seabed.gd`) | Musa Studios own work |
| NEVER STOP logo (`assets/brand/ns_logo_master.jpg`) | Supplied artwork (2026-12-08; replaced 2026-12-10 by the owner's clean flat redraw: same lock-up, no fog or wet-road reflection), used unaltered | Musa Studios |
| Logo cut-outs (`assets/brand/ns_logo.png`, `ns_mark.png`, `ns_wordmark.png`) | Transparent variants extracted from the master by `tools/brand/extract_logo.py` (alpha from brightness / red, colour un-multiplied from black, reflection left out) | Musa Studios |
| App icon (`assets/icon_1024.png`, `assets/icon.png`) | The 2026-12-11 owner logo (NS + red swoosh), letters whitened by tools/brand/whiten_mark.py, whole square artwork, opaque (`assets/brand/icon_source.jpg` = the supplied artwork) | Musa Studios |
| Splash (`assets/ui/splash.png`) | The supplied logo master centred on its own background, edges feathered (`tools/brand/make_splash.py` via `tools/make_splash.sh`) | Musa Studios |
| Billboard brands (`assets/ads/`) | Fictional brands drawn for CitySwing | Musa Studios own work |

No third-party code, samples or models; third-party textures are CC0 only. No analytics, ads, tracking
or network access.
