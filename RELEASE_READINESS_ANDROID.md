# Android Release Readiness (audit 2026-10-09)

## Verdicts
| Gate | Verdict | Why |
|---|---|---|
| A. Ready to build for Internal Testing | **READY WITH CONDITIONS** | Pipeline exists (`release.yml`, signed AAB, version stamp). Conditions: commit the work (B1); `PLAY_GAMES_GAME_ID` + keystore + AdMob secrets present in CI (B7) |
| B. Ready to distribute to internal testers | **READY WITH CONDITIONS** | Needs a fresh AAB containing current work (B2). Billing-dependent tests require a Play-installed build |
| C. Ready for public production | **BLOCKED** | B3 (AD_ID strip VERIFIED on a built debug APK in Phase 3; RELEASE/AAB manifest still to inspect), B5, B7, B10, B11, console forms, no device evidence |

## Feature matrix (Android column; iOS in RELEASE_READINESS_IOS.md)
| Feature | Android status | Evidence | Remaining |
|---|---|---|---|
| Build config | OK | `BUILD_MODE = MODE_PRODUCTION`; QA flags derive from `QA_TOOLS` (SOURCE) | Fresh-install check of generator routing (B12) |
| Package/version | OK | `com.foursagez.beamshift`, 1.0.2 / code 10007 (uncommitted bump from 10006) (SOURCE) | Commit; never reuse an uploaded code |
| SDK / ABIs | OK | min 24, target/compile 36, arm64-v8a + armeabi-v7a, gradle build, AAB (SOURCE: presets, `android/build/config.gradle`) | Device spread |
| Renderer | Unverified | `mobile` (Vulkan) | Low-end/no-Vulkan device (B16) |
| Permissions | OK | Preset: INTERNET only; SDKs add ACCESS_NETWORK_STATE, BILLING, AD_ID, etc. (PRIVACY_AUDIT) | AD_ID removed by `addons/beamshift_export` (source); inspect the RELEASE merged manifest after the next approved build (B3) |
| Save / progress | Works, fragile | LOCAL ONLY; non-atomic write (B4); `allow_backup=false` so uninstall/reinstall/device change = progress lost | Atomic write; accept or add backup |
| Account | Optional, display only | Play Games for 13+ after age screen; `game_id` empty in source (B7) | SHA-1/OAuth, device test |
| Rewarded Hint | Source OK | Reward only from callback; dedupe guard; confirm dialog (`ad_manager.gd`, `hint_ad_dialog.gd`) | Device test with real ads |
| Rewarded Reset | Source OK, UX risk | First reset free, then ad; blocked if none loaded (B8) | Decide fallback |
| Interstitial | Source OK | Every 4 normal-procedural completions and >=120 s, at Next Level; counter persists; resets only on show; suppressed after rewarded on the level; campaign/tutorial/QA excluded (`game.gd` `_interstitial_eligible_session`) | Device test |
| AdMob config | Source OK | Child-directed, G rating, UMP; production ids from `config/ad_ids.local.json` (CI); local file holds production-looking Android ids, gitignored | AdMob app review/linking (CONSOLE) |
| IAP | Source OK | `beamshift_no_forced_ads`, acknowledged, pending handled, only an authoritative query revokes (`play_billing_backend.gd`); price shown live on a real device (docs) | Purchase/restore/reinstall/refund (B5) |
| Age screen / Families | Source OK | `age_selection`, `AgeGroup`; ads child-directed for all | Play Console Families declaration |
| Internet gate | Works | B9 | Product decision |
| Gameplay / 17 tile types | OK | enum has 17 non-empty types; 310 tests pass | Manual play |
| VFX-1..5, Hint Arrow, Tile Info | In working tree only | Test files exist and pass; not in any AAB (B1/B2); no user VFX setting (B13) | Commit, build, device perf check |
| Back button / lifecycle | Source OK | `quit_on_go_back=false`, handlers guard `InternetManager.is_blocking()` | Device |
| Crash logging | None | No analytics/crash SDK by design | Rely on Play vitals |
| Signing | Source OK | CI verifies keystore + alias, release run refuses debug-signed AAB; Play App Signing is a console step | Console |

## Verified from source / automated / device / console
- **SOURCE:** all of the above.
- **AUTOMATED:** 310 production tests (14,947 assertions) + 41 QA-pass tests, 0 failures, exit 0.
- **DEVICE:** none re-verified by me. Project docs record: live localized IAP price on a device (2026-09-29), earlier debug/Play Games test APKs. Nothing for ads, purchase, VFX.
- **Needs Play Console:** app record, Internal track upload, App Signing SHA-1 into Play Games credentials, license testers, IAP product (docs say ACTIVE), Data Safety, IARC, Families/target audience, Advertising-ID declaration, store listing.
- **Needs AdMob console:** app linked to the listing, production units, test-device registration.

## Minimum changes to start Android Internal Testing
1. Review and commit B1 (tracked + untracked + `.uid`).
2. Ensure CI secrets: `ANDROID_KEYSTORE_*`, `PLAY_GAMES_GAME_ID`, `ADMOB_ANDROID_*`.
3. Run Release CD (Android lane); upload AAB by hand; install from the opt-in link.
4. (Recommended first) atomic save write (B4).

## Production-only blockers
B3, B5, B7 (verified), B10, B11, Data Safety/IARC/Families, listing assets, device pass.

## RC Phase 1 update (2026-10-09)
- **Save / progress row**: now crash-resistant (tmp + verify + `.bak` + recovery; B4 closed in source). Still local-only; `allow_backup=false`, so uninstall/device change loses progress by design.
- Tests: 323 production (15,013 assertions) + 41 QA, 0 failures (Phase 1). Phase 2: **326 production (15,033 assertions), 0 failed** (run directly through `test_runner.tscn` on the instrumented copy; the `run_coverage.ps1` wrapper's console output omitted the production `TESTS` line in this environment although the engine exit code was 0, so the direct run is the evidence) + 41 QA / 269 assertions, 0 failed.

## AD_ID review (evidence)
| Fact | Evidence |
|---|---|
| Two AD_ID permissions are merged | Debug merged manifest (`android/build/.../merged_manifests/.../AndroidManifest.xml`) lines 33 and 36. The manifest-merger report attributes `android.permission.AD_ID` to `poing-godot-admob-ads-debug.aar` and `com.google.android.gms.permission.AD_ID` to `ads-mobile-sdk:1.4.0` (also merged from `play-services-ads-identifier:18.0.0`). The release AAR declares `android.permission.AD_ID` too (`unzip -p poing-godot-admob-ads-release.aar AndroidManifest.xml`) |
| Not from project config | `export_presets.cfg` requests only INTERNET; `android/build/src/release/AndroidManifest.xml` has no AD_ID entry and no `tools:node="remove"`; no export plugin or CI strip exists |
| Every ad request is child-directed | `AdConfig.CHILD_DIRECTED := true`; `ad_backend_admob.gd` sets TFCD=TRUE, TFUA=TRUE, max rating G for all age groups; no ATT, no personalised ads |
| BeamShift code never reads the advertising ID | no AAID access in `scripts/` |
| Google guidance (fetched today) | AdMob "Privacy strategies for Android": apps whose audience includes children "must not transmit certain identifiers (including the advertising ID) for children or users of unknown age"; GMA SDK >= 20.6.0 withholds the ID on child-tagged requests; TFCD/TFUA are deprecated in favour of TFAT ("child" is equivalent). Without the permission the advertising ID is returned as zeros |
| NOT verified | The Play Console Help page on the Advertising-ID declaration and the exact `tools:node="remove"` wording were not retrievable (the AdMob page does not mention it). Next-Gen SDK 1.4.0 behaviour on child requests is Google-documented, not source-proven or device-tested |

### Phase 2 implementation (2026-10-09, source only, NOT built)
**Both permissions are removed, and both are needed in the removal list**: they are different permission names, declared by different libraries (`android.permission.AD_ID` by the Poing bridge AAR; `com.google.android.gms.permission.AD_ID` by `ads-mobile-sdk:1.4.0` and `play-services-ads-identifier:18.0.0`). Removing one leaves the other merged in.

| Item | Detail |
|---|---|
| Mechanism | Tracked editor/export plugin `addons/beamshift_export/` (`plugin.cfg` + `plugin.gd`, enabled in `project.godot` `[editor_plugins]`). `EditorExportPlugin._get_android_manifest_element_contents()` returns `<uses-permission android:name="..." tools:node="remove" />` for both names. Android only (`_supports_platform`), debug and release, AAB and APK, local and CI (CI already loads project editor plugins headless, exactly like the AdMob and Billing plugins). |
| Why this place | `android/` is gitignored and CI recreates it from the stock template each run, so a template edit would be lost. The stock `src/main/AndroidManifest.xml` already declares `xmlns:tools`, and the exporter splices plugin elements into it, so the manifest merger sees the `remove` marker with highest priority and drops the permission contributed by any library. |
| Not done | AdMob is not disabled; `AdConfig`, `AdBackendAdMob`, interstitial/rewarded code, `CHILD_DIRECTED` (TFCD/TFUA/G rating) are untouched. `export_presets.cfg` unchanged (no version change). |
| Does the SDK need the ID? | No. Google documents that an app without the permission simply gets a zeroed advertising ID on Android 13+ and ads still serve (non-personalised). All BeamShift requests are already child-tagged, so no personalisation is lost. Nothing in `scripts/` reads the AAID. Next-Gen SDK 1.4.0 specifics remain Google-documented, not device-proven: **confirm ad fill on a device with the stripped build.** |
| Policy basis | AdMob "Privacy strategies for Android": apps whose audience includes children must not transmit the advertising ID for children or users of unknown age; Google lists disabling AD_ID as the best practice for child-directed apps. The legal audience classification is NOT decided by the ad-request flags: it is decided by the target-audience/Families answers the owner gives in Play Console (planned 9-12, 13-15, 16-17, 18+). The strip is consistent with every audience choice that includes children; it does not replace those declarations. |
| Console answers (owner, CONSOLE) | Advertising ID declaration: **No** (only valid once the built manifest is confirmed free of both permissions). Data safety: do not list "Device or other IDs / advertising ID" as collected for advertising by the app itself; Google's SDK disclosure still applies per the Console form wording. Align with `PRIVACY_AUDIT.md`. |
| Privacy docs | `PrivacyPolicyText` section 5 now says the Android app is built without the advertising-ID permission (Last updated 9 October 2026); `docs/privacy-policy/index.html` regenerated. **Do not publish that policy copy until the built AAB is confirmed**, otherwise the public text would describe a build that does not exist yet. |
| Automated check | `tools/tests/cases/test_android_manifest.gd` (both names present in the injected XML, plugin enabled, presets do not re-add, AdMob still installed). |
| STILL UNVERIFIED (needs an approved build) | (1) That the exporter really emits the elements in the Godot 4.7.1 gradle path; (2) the RELEASE merged manifest and `aapt2 dump permissions` of the AAB/APK contain neither AD_ID permission and still contain INTERNET, ACCESS_NETWORK_STATE, BILLING; (3) ad requests still load on a device (rewarded + interstitial); (4) the manifest-merger report shows the `remove` marker taking effect with no merge error. Suggested after approval: `./gradlew` is run by the export; inspect `android/build/build/outputs/logs/manifest-merger-*-report.txt` and `aapt2 dump permissions`. |

Plan the TFCD/TFUA -> TFAT migration with the next SDK bump.

## Phase 3: exported-artifact verification (2026-10-09)

Verification build (debug-signed APK, local only, NOT for upload): `builds/android/beamshift-1.0.2-10007-adid-verify-debug.apk`, 203,743,210 B, SHA-256 `ac54e81ce1a009c9150cfbb4750d021858ed8c03d95b08996dc374d27527e043`. Package `com.foursagez.beamshift`, versionName 1.0.2, versionCode 10007 (unchanged), targetSdk 36, signed with the Godot debug keystore (apksigner: v2 verified). Built with `--export-debug "Android Debug"` from the working tree; no gameplay/monetization/version change.

| Check | Result |
|---|---|
| Plugin executed during export | PASS: `android/build/src/debug/AndroidManifest.xml` (rewritten 20:15 by this export) contains the `BeamShiftExport` block with both `tools:node="remove"` elements |
| `android.permission.AD_ID` in APK (`aapt2 dump permissions`) | ABSENT (PASS). Older APKs 10006/10007 built before the plugin DO contain it |
| `com.google.android.gms.permission.AD_ID` in APK | ABSENT (PASS) |
| Merged manifests (merged_manifest, merged_manifests, packaged_manifests, standardDebug) | 0 AD_ID occurrences each |
| Remaining permissions | INTERNET, ACCESS_NETWORK_STATE, READ_BASIC_PHONE_STATE, com.android.vending.BILLING, WAKE_LOCK, FOREGROUND_SERVICE, DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION |
| AdMob SDK retained (PASS) | `com.google.android.gms.ads.APPLICATION_ID` meta-data, `com.google.android.libraries.ads.mobile.sdk.common.AdActivity`, all Poing AdMob plugin meta-data (interstitial/rewarded/UMP/consent), SDK + Poing + UMP classes in dex; BILLING and `PlayGamesInitProvider` intact |
| Export warnings | Only the known `[GodotPlayGameServices] Export [Game id] is empty` (export still succeeds). No errors |

**Not verified (release verification remains PENDING):** the Godot gradle path writes the plugin output per build type (`src/debug/` for this build). The `release` variant (`src/release/`, used by the AAB / CI) was not exercised because that needs the release keystore / an AAB, which this phase forbids. The injection API (`_get_android_manifest_element_contents(platform, debug)`) is called for both, and the test asserts the plugin returns the same XML regardless of `debug`, but the RELEASE merged manifest and AAB must still be inspected after the next approved release build (`aapt2 dump permissions` on the AAB's base manifest / bundletool). This artifact is NOT identical to the CI configuration: CI builds the release preset (AAB, upload key, `config/ad_test_devices.local.json` excluded, production ids stamped by `stamp_store_config.sh`). Same plugin, same project.godot enablement, different build type/signing.

Side observations on the verification APK (debug preset, working tree): it packages `config/ad_ids.local.json` (production AdMob ids, by design for the debug preset) and `config/ad_test_devices.local.json` (registered test device kept); it also packages the three unstaged `assets/ui/amcient_amber` PNGs because they exist in the working tree. A CI build from the committed tree will not contain them. The manifest APPLICATION_ID in this local build is the Google sample AdMob app id (the production id is only stamped by CI into `project.godot`); that is expected locally and must be re-checked on the CI artifact.

## Phase 3: versionCode 10007 findings
- Git: `export_presets.cfg` is 10006 at HEAD (`024e189`); 10007 exists only in the working tree. No tag exists.
- CI (`gh run list`): the last Release CD run is 2026-10-01 20:46 (dev_abhilas, workflow_dispatch), before 10006/10007 existed. No CI build or upload of 10006/10007 is recorded.
- Local artifacts: `beamshift-1.0.2-10006-internal.aab` (Oct 6 22:43) and `beamshift-1.0.2-10007-internal.aab` (Oct 7 18:20). An AAB existing proves nothing about upload; the repo's docs record no upload of 10005, 10006 or 10007 either (they say "uploaded" nowhere for these).
- Play Console: no evidence available locally (no API access). **Upload status of 10007 (and 10006) is UNKNOWN.**
- Recommendation: next unused versionCode **10008** (1.0.2 stays the name). It skips 10007 whether or not it was uploaded, so it cannot collide, and the monotonic counter forbids lowering anyway. Owner should still glance at Play Console > Internal testing > App bundle explorer for the highest code before the CI run. Apply with `ANDROID_VERSION_CODE=10008` / the preset value in the release commit (not changed here).

## Ad load reliability + test-ads debug APK (2026-10-09, uncommitted)

- Fix: bounded ad-load watchdog, single in-flight load per kind, stale-callback handling, reconnect restart (details: `ADS_MONETIZATION.md` "Load reliability pass"). Frequency rules untouched.
- Automated: full suite **344 tests, 0 failed, 15,104 assertions** (production pass) and internal-qa pass **41 tests, 0 failed, 269 assertions**; no SCRIPT ERROR. (+10 new ad tests vs the previous 334.)
- APK (debug-signed, local only, NOT for upload): `builds/android/beamshift-1.0.2-10007-ad-reliability-debug.apk`, 203,746,433 B, SHA-256 `0afd981c9b8dc795c668fdac5da489afdda3b172a7e11ced24fe396fe6c74239`, package `com.foursagez.beamshift`, versionCode 10007 / 1.0.2 (unchanged), built with `--export-debug "Android Debug"` while `BuildConfig.BUILD_MODE` was temporarily `internal_qa` (=> `USE_TEST_IDS`, Google sample ad units) and `config/ad_ids.local.json` (production ids) was temporarily moved out. Both restored afterwards (`BUILD_MODE` is `MODE_PRODUCTION` again; the id file is byte-identical to before). The APK file list has NO `ad_ids.local.json`; it carries `ad_test_devices.local.json` (owner test device `669C3A63...`). `aapt2 dump permissions`: no AD_ID permission (either name); INTERNET, ACCESS_NETWORK_STATE, BILLING present.
- Not proven from the APK: the sample ad-unit strings could not be grepped (scripts are packaged as compressed `.gdc`); test-id use rests on the build mode, so confirm on device (logcat below / AdMob test-ad label). Play Games `game_id` is still empty (export warns, as before).
- Device-only uncertainties: (1) whether a real device hang is actually cured by the 20 s watchdog + `abandon_load` (the plugin has no cancel API; a stale native request keeps running, we only stop waiting for it); (2) show-side hangs (no dismiss callback) are not watched; (3) real no-fill behaviour with sample units; (4) offline/online transitions on cellular vs Wi-Fi; (5) interstitial cadence (4 completions, 120 s) end to end on device.
- Logcat: `adb logcat -c; adb logcat -v time | grep -a -E "\[Ads\]|godot"` (PowerShell: `adb logcat -v time | Select-String "\[Ads\]"`).
