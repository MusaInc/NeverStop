# Assets and licences

Everything in the game is original to Musa Studios except the font.

| Asset | Source | Licence |
|---|---|---|
| City generation, building/ground meshing, shaders, atmosphere, props, trains, ad screens (`src/world/`, `assets/models/`, `assets/ads/`) | Copied from CitySwing (Musa Studios), adapted | Musa Studios own work |
| Vehicles (`assets/vehicles/*.glb`) | `tools/blender/build_vehicles.py`, procedural | Musa Studios own work (original designs, no real makes/logos) |
| Sounds and music (`assets/audio/*.wav`) | `tools/audio/gen_sounds.py`, synthesised with numpy | Musa Studios own work |
| `assets/audio/city_ambience.wav` | CitySwing's synthesised ambience (`gen_audio.py`) | Musa Studios own work |
| Outfit font (`assets/fonts/`) | Google Fonts | SIL Open Font License 1.1 (`assets/fonts/OFL-Outfit.txt`) |
| Saira / Saira Condensed fonts (`assets/fonts/saira/`, the UI typeface since 2026-12) | Google Fonts (github.com/google/fonts, Omnibus-Type) | SIL Open Font License 1.1 (`assets/fonts/saira/OFL.txt`) |
| NEVER STOP logo (`assets/brand/ns_logo_master.jpg`) | Supplied artwork (2026-12-08), used unaltered | Musa Studios |
| Logo cut-outs (`assets/brand/ns_logo.png`, `ns_mark.png`, `ns_wordmark.png`) | Transparent variants extracted from the master by `tools/brand/extract_logo.py` (alpha from brightness / red, colour un-multiplied from black, reflection left out) | Musa Studios |
| App icon (`assets/icon_1024.png`, `assets/icon.png`) | The NS logo master (`assets/brand/ns_logo_master.jpg`) resized, opaque (since 3.0.0; the earlier car artwork stays in `assets/brand/icon_source.jpg`) | Musa Studios |
| Splash (`assets/ui/splash.png`) | The supplied logo master centred on its own background, edges feathered (`tools/brand/make_splash.py` via `tools/make_splash.sh`) | Musa Studios |
| Billboard brands (`assets/ads/`) | Fictional brands drawn for CitySwing | Musa Studios own work |

No third-party code, samples, textures or models. No analytics, ads, tracking
or network access.
