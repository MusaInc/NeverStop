# Release: 3.4.2 (first public App Store release; 3.1.x–3.4.1 were earlier RCs)

Release candidate built from branch `perf-overhaul`. **Do not submit for App
Review until the owner has approved the RC and the marketing set.**

## Where everything is

| What | Where |
|---|---|
| Listing text (name, subtitle, promo, keywords, URLs) | `store/listing.json` |
| Description | `store/description.txt` |
| App Review notes | `store/review_notes.txt` |
| Answers for privacy, age rating, content rights, categories | `store/APP_STORE.md` |
| Privacy policy | `store/privacy-neverstop.html`, live at https://musastudios.co.uk/privacy/neverstop |
| Screenshots, finished | `store/screenshots/iphone69/` (2868×1320), `store/screenshots/ipad13/` (2752×2064) |
| Screenshots, without type | `store/screenshots/clean/<device>/` |
| Screenshot picks + tools | `store/campaign.json`, `tools/store_campaign_shots.sh`, `tools/store_campaign.py` |
| App icon | `assets/icon_1024.png` |
| Licences | `docs/ASSETS.md`, in game under Settings → Credits & licences |
| Build to TestFlight | Actions → TestFlight (`gh workflow run testflight.yml -R MusaInc/NeverStop --ref perf-overhaul -f version=3.4.2`) |
| Fill the draft listing | Actions → App Store listing (`gh workflow run appstore_listing.yml -R MusaInc/NeverStop --ref perf-overhaul -f version=3.4.2 -f build=<n> -f age_rating=true`): text, categories, review notes, build, screenshots, age rating, price Free, content rights; never submits |

## Checklist

Done on the build server:

- [x] Unit tests and game tests (results in `docs/STATUS.md`)
- [x] Gameplay audit, every car (`tools/pursuit_audit.sh rc310 120`)
- [x] Dependencies and licences audited (Godot 4.5.1 MIT, Jolt MIT, OFL fonts, CC0 textures)
- [x] Store images no longer bundled into the app
- [x] No network code reachable in the public build; privacy policy published
- [x] Debug paths gated: the web test hook needs a debug build or `?debug=1`; capture flags are command-line only (not reachable on iOS); "Show frame rate" is a user setting (FPS only; developer counters need a debug build or `--perf`), off by default
- [x] Version 3.4.2 in `project.godot` (About screen) and the workflow input
- [x] Release signing: done by the TestFlight workflow (App Store Connect API key in repo secrets, automatic signing, team 9U7AG8V7K8)

For the owner, in this order:

1. Install the 3.4.2 TestFlight build on a real iPhone **and** iPad. Check: first launch (no stall behind the loading screen), a five-minute chase, a battle, Garage/Workshop, backgrounding mid-chase and coming back, a phone call or Control Centre interruption, relaunch (progress kept), and frame rate on the oldest device you have.
2. Approve or change the screenshots and the text.
3. Run **App Store listing** with the build number (and `age_rating: true` once you agree with the answers in `store/APP_STORE.md`).
4. In App Store Connect: App Privacy → **Data Not Collected** (not in the API); review contact name and phone; check price shows **Free**, content rights and the age rating result (expect 9+).
5. Record a short screen recording of the device run (Apple asked for one for CitySwing).
6. Submit for review.
