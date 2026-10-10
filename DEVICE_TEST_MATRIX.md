# Device Test Matrix (nothing below has been run by this audit)

Status key: NOT RUN unless noted. Android must be tested on a **Play-installed** build (billing, Play Games). iOS via TestFlight. Suggested devices: A = recent Android (15/16), B = low-end Android (<=4 cores, 3 GB), C = Android with display cutout, I = iPhone with notch/Dynamic Island, P = iPad.

| # | Area | Test | Android | iOS | Expected |
|---|---|---|---|---|---|
| 1 | Install | Fresh install, first launch | NOT RUN | NOT RUN | Splash, age screen (Android only), main menu |
| 2 | Age screen | Pick 12-or-younger, then 13-17 on a clean install | NOT RUN | n/a | 12-: no Play Games prompts; Account shows local profile |
| 3 | Save | Complete level, force-kill, relaunch | NOT RUN | NOT RUN | Progress and stars kept |
| 4 | Save | Kill during completion/save moment (repeat 10x) | NOT RUN | NOT RUN | No reset to Level 1 (see B4) |
| 5 | Save | Uninstall/reinstall | NOT RUN | NOT RUN | Progress gone (local only); entitlement restorable |
| 6 | Resume | Mid-level kill, Continue | NOT RUN | NOT RUN | Same board and move count |
| 7 | NEW GAME | With progress: confirm dialog; tutorials and settings kept | NOT RUN | NOT RUN | Main run reset only |
| 8 | Internet | Airplane mode at launch / mid-play; reconnect | NOT RUN | NOT RUN | Blocker panel, resumes without scene reload |
| 9 | Rewarded Hint | Confirm dialog, watch ad, reward | NOT RUN | NOT RUN | Hint ring shown once; cancel/close early gives none |
| 10 | Hint Arrow | Persists until an accepted tile tap | NOT RUN | NOT RUN | Cleared only on accepted interaction |
| 11 | Rewarded Reset | 1st reset free; 2nd needs ad; no-fill case | NOT RUN | NOT RUN | Reward grants reset once; no-fill shows message (B8) |
| 12 | Interstitial | 4 normal completions, >=120 s | NOT RUN | NOT RUN | Shows at Next Level; counter persists across restart |
| 13 | Interstitial exclusions | Campaign QA, tutorials, after a rewarded ad | NOT RUN | NOT RUN | None shown |
| 14 | Ads background | Home during an ad, return | NOT RUN | NOT RUN | No double reward, state returns to idle |
| 15 | Consent | UMP behaviour with child-directed tag | NOT RUN | NOT RUN | No ATT; Privacy Options only if required |
| 16 | IAP buy | Buy No Forced Ads (license tester / sandbox) | NOT RUN | NOT RUN | Thanks message; interstitials stop; Reset free; Hint ad stays |
| 17 | IAP cancel / pending | Cancel; slow-card/Ask-to-Buy | NOT RUN | NOT RUN | No change; pending message, unlocks later |
| 18 | IAP restore | Reinstall then Restore Purchases; offline launch while owned | NOT RUN | NOT RUN | Owned again; offline keeps entitlement |
| 19 | IAP refund | Refund then relaunch online | NOT RUN | NOT RUN | Entitlement revoked after authoritative query |
| 20 | Account | Play Games (13+) / Sign in with Apple: sign in, cancel, offline, switch account | NOT RUN | NOT RUN | Never blocks play; name displayed |
| 21 | Gameplay | One level per era plus each of 17 tile types; tile info legend | NOT RUN | NOT RUN | Legend matches behaviour |
| 22 | VFX | FULL vs REDUCED (device B defaults to REDUCED); frame time during celebration | NOT RUN | NOT RUN | No dropped completion popup; smooth |
| 23 | Layout | Cutout/notch, nav bar, 20:9 and 4:3, rotate | NOT RUN | NOT RUN | HUD inside safe area, portrait locked |
| 24 | Back / lifecycle | Android Back everywhere; background 10 min | NOT RUN | NOT RUN | Pause menu, no accidental exit, audio resumes |
| 25 | Audio | Sound/music toggles, ads ducking and restore | NOT RUN | NOT RUN | Master mute restored after ad |
| 26 | Perf / memory | 30 min session on device B | NOT RUN | NOT RUN | No growth, no ANR/jetsam |
| 27 | Privacy screen | Settings to Privacy Policy, scroll, Back | NOT RUN | NOT RUN | Text matches hosted page |
| 28 | Fresh-install generator | Level 1 and Level 700 versions | NOT RUN | NOT RUN | Generator V6 (B12) |

Recorded in project docs (not re-verified here): Android device showed live localized IAP price (2026-09-29). No other device result found.

## RC Phase 1 additions (2026-10-09)
| # | Test | Platforms | Pass criteria |
|---|---|---|---|
| S1 | Kill during save: play several moves, force-stop right after a move, relaunch | Android + iOS | Progress, stars, entitlement and ad counter intact; no reset to Level 1 |
| S2 | Update over an old save: install the 10006 build, make progress, install this build over it | Android + iOS | Same progress; `savegame.json.bak` appears after the second save |
| S3 | Low storage | Android | Game stays playable; a failed save only logs a warning |
| A1 | After the AD_ID strip: release merged manifest has neither entry; rewarded Hint and interstitial still fill | Android | Ads load |

## iOS additions (2026-10-09; NOT RUN - need an iPhone, TestFlight and sandbox accounts)
Devices: I = iPhone with Dynamic Island, E = iPhone SE / home-button class, P = iPad (family=2).

| # | Test | Pass criteria |
|---|---|---|
| I1 | Capture the console (`idevicesyslog` / Xcode) on first launch; filter `[Ads]` | Lines: plugin present, consent status, `SDK initialised ok=true`, `rewarded load started`; on failure a `domain/code`. A line `AdMob native plugin missing` means the plugin did not register (B6 cause 1) |
| I2 | Rewarded Hint on iOS (ad ready, confirm dialog, watch, close) | Reward only after the SDK callback; closing early gives no hint; audio restored |
| I3 | Interstitial after 4 normal completions, >= 120 s, at NEXT LEVEL only | Shows once; counter resets only when shown; none after No Forced Ads |
| I4 | Sign in with Apple: sign in, CANCEL, sign in again, Sign out | Cancel shows no error; name shown after first authorization and kept; play never blocked |
| I5 | StoreKit sandbox: buy, cancel, Ask-to-Buy (pending), restore after reinstall, airplane mode mid-purchase | Thanks once; cancel silent; pending message then unlock; restore message; no double grant |
| I6 | StoreKit: refund in sandbox then relaunch, then Restore | Expected on iOS: relaunch keeps the entitlement; Restore revokes (B21) |
| I7 | Safe area on I and E: menus, gameplay HUD (top plate vs Dynamic Island, bottom plate vs home indicator), tutorial panel | Nothing overlaps the island, status area or home indicator; board still comfortable size |
| I8 | Safe area on P in portrait | Letterboxed, nothing clipped |
| I9 | Background the app 10 min during a level, return; also lock/unlock the screen during an ad | Board intact; internet blocker only if truly offline; no double reward |
| I10 | Kill the app during play (swipe up), relaunch | Continue restores the board; no reset to Level 1 (S1/S2) |
| I11 | Read the App Store Connect e-mail after upload | No ITMS-91053/91056 (required-reason API) warnings |
| I12 | Memory/thermal: 30 min session on E | No jetsam, no thermal throttling that drops the celebration |


## iOS final fixes additions (2026-10-09, D133; NOT RUN - need an iPhone, TestFlight and sandbox accounts)
iOS V1 is iPhone only: device P (iPad) is out of scope; drop rows I8. Devices: I = Dynamic Island iPhone, E = iPhone SE class.

| # | Test | Pass criteria |
|---|---|---|
| I13 | Inspect the built IPA's `Info.plist` | `UIDeviceFamily` is exactly `[1]`; App Store Connect offers no iPad build/screenshots |
| I14 | StoreKit sandbox: buy No Forced Ads, then Settings > Restore Purchases on a signed-in account | "Purchases restored."; entitlement kept; no second grant |
| I15 | Restore with airplane mode on / Apple ID prompt cancelled | "Purchases could not be restored..." (restore_failed); entitlement NOT removed; button usable again |
| I16 | Restore on an account that never bought | "No purchases to restore on this account." after up to ~8 s; nothing granted |
| I17 | Restore right after a sandbox refund | Expected (limitation B21): "The App Store did not confirm right now. Your purchase stays active on this device." Record what actually happens |
| I18 | Kill the app while Restore is spinning, relaunch | Entitlement unchanged; button not stuck busy |
| I19 | `[Ads]` startup line and `SDK initialised ok=` within 30 s | If the 30 s warning "SDK initialisation has not completed" appears, the native plugin stalled (capture the full log) |
| I20 | Dynamic Island iPhone and iPhone SE: main menu, gameplay HUD, Tile Info popup, hint arrow, Settings/Restore/Account dialogs, VFX-1..5 | Nothing under the island/status area/home indicator; popups centred and scrollable |
