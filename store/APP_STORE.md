# NEVER STOP: App Store submission pack (first public release, 3.1.0)

Rewritten for the 3.1.0 release candidate (2026-12-09) and checked against the
code and menus of that build. The machine-readable copy of the text fields is
`store/listing.json`; `tools/appstore/listing.py` (run by the **App Store
listing** workflow) writes them into App Store Connect as a **draft**. It never
submits. Items marked **OWNER** need your decision or your attestation.

## Identity

| Field | Value |
|---|---|
| App name (ASC record) | NEVER STOP: Pursuit (plain "NEVER STOP" was taken) |
| Subtitle (30/30) | Outrun the whole city's police |
| Bundle ID / ASC app id | com.musastudios.neverstop / 6831805637 |
| Version | 3.1.0 (the first App Store version; the record's "1.0" is renamed by the listing tool) |
| SKU | neverstop-ios |
| Primary / secondary category | Games → Racing / Games → Action |
| Price | Free (owner decision 20 Nov 2026). No in-app purchases, no ads. **OWNER**: set "Free" in Pricing and Availability |
| Copyright | 2026 Musa Studios |
| Support URL | https://musastudios.co.uk/support (live, 200) |
| Marketing URL | https://musastudios.co.uk/portfolio/ |
| Privacy policy URL | https://musastudios.co.uk/privacy/neverstop. **Not live yet**: it currently redirects to the workspace login. The page is `store/privacy-neverstop.html`; publishing it is `tools/publish_privacy.sh` (**OWNER** approval) |
| Devices | iPhone and iPad (universal), landscape, iOS 15+ |

## Promotional text (134/170, changeable without review)

The whole city's police, one car, no way out. Drift, ram and outthink a
pursuit that plans ahead. No ads, no purchases, fully offline.

## Description

`store/description.txt` (≈2,360 characters). Every feature it lists is in
3.1.0: ten cars, six heat levels, five districts plus Skyport Island, rain,
Sky Arena and Rooftop Rumble, 22 challenges, 11 ranks, daily streak, Workshop
kit, controller support, offline.

## Keywords (93/100)

cop,chase,getaway,car,driving,drift,racing,crash,escape,wanted,offline,ram,smash,arcade,heist

Words already in the name or subtitle (police, pursuit, outrun, city) are
left out: Apple indexes those anyway. No competitor or trademark names.

## What's new

Not shown for a first release. Keep for 3.1.x updates: `listing.json → whats_new`.

## App Review information

Notes: `store/review_notes.txt` (no login; how to play; content provenance).
Contact email support@musastudios.co.uk. **OWNER**: contact first/last name
and phone (Apple requires them; not stored in the repo).

## App Privacy (nutrition label): **OWNER** to answer in ASC

**Data Not Collected.** Verified in the 3.1.0 code: no HTTP or socket use in
the public build (online Last Car Standing is compiled in but unreachable,
`Game.ONLINE_PUBLIC = false`), no analytics, advertising, crash reporting or
third-party SDKs. Progress and settings stay on the device
(`user://save.json`, `user://settings.cfg`). The Godot export ships Apple's
privacy manifest (`PrivacyInfo.xcprivacy`, required-reason APIs: file
timestamps, system boot time and disk space, used by the engine).

## Export compliance

`ITSAppUsesNonExemptEncryption = NO` (set by the TestFlight workflow).

## Content rights

The app contains third-party content that you have the rights to: SIL OFL
fonts (Saira, Outfit, Oswald) and CC0 Poly Haven surface textures. Answer
"Yes, it contains third-party content, and I have the necessary rights".
Detail: `docs/ASSETS.md`.

## Age rating questionnaire (Apple's 2025 system; **OWNER** attests)

The listing workflow can write these answers (`age_rating: true`). Suggested:

| Question | Answer | Why |
|---|---|---|
| Cartoon or fantasy violence | Infrequent / Mild | Arcade vehicle crashes: police and traffic cars are rammed, spun out and wrecked; caltrops and mines stop cars. No people are hurt: no drivers are shown and pedestrians step aside and can't be hit |
| Realistic violence; prolonged/graphic violence | None | |
| Guns or other weapons | None | No guns; the deployables are vehicle-stopping kit (caltrops, mines) |
| Profanity, horror, mature/suggestive, sexual content, nudity | None | |
| Alcohol, tobacco, drugs; medical; simulated gambling; contests | None | |
| Advertising, loot boxes, gambling, messaging/chat, UGC, unrestricted web, social media, parental controls, age assurance, health/wellness | No | |

Expected result: **9+** (mild cartoon violence). Evading the police is the
premise, as in many 9+ racing games; if you prefer to be conservative, you
can choose a higher rating in ASC. Note: since 31 Jan 2026 Apple blocks
submissions until the new questionnaire is answered.

## Screenshots

Campaign: `store/campaign.json` + `tools/store_campaign_shots.sh` (genuine
renders of the 3.1.0 build at the exact store sizes, native 3D resolution) +
`tools/store_campaign.py` (headline, red slash, NS logo over a dark vignette;
the game frame itself is never retouched).

| # | Headline | Scene |
|---|---|---|
| 1 | NEVER STOP (logo) | cinematic camera, supercar at dusk with police |
| 2 | OUTRUN THE LAW | chase camera with HUD, heat 4 |
| 3 | BUILT TO SURVIVE | Workshop: a fully kitted muscle car |
| 4 | TOTAL CHAOS | cinematic camera, a heat-5 swarm |
| 5 | YOUR CAR. YOUR RULES. | Garage showroom |
| 6 | NOWHERE IS SAFE | districts, weather and the rooftop arena |
| 7 | HOW LONG CAN YOU LAST? | heat 6 at night with HUD |

* `store/screenshots/iphone69/`: 2868 × 1320 (6.9″ iPhone landscape; Apple scales it to the smaller iPhone sizes)
* `store/screenshots/ipad13/`: 2752 × 2064 (13″ iPad landscape; required because the app runs on iPad)
* `store/screenshots/clean/<device>/`: the same frames without type
* `store/screenshots/raw/`: every captured moment (git-ignored)

## App icon

`assets/icon_1024.png`: the NS logo master, opaque RGB, no alpha (owner
request 2026-12-08). The iOS export makes every other size from it.

## Submission checklist

See `docs/RELEASE.md`.
