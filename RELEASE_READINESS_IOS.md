# iOS Release Readiness (audit 2026-10-09)

This audit ran on Windows. No Xcode, macOS, Apple Developer or iPhone access, so almost everything about iOS is **SOURCE-only**. Nothing here is proof that Android behaviour carries over.

## Verdicts
| Gate | Verdict | Why |
|---|---|---|
| D. Ready to build for TestFlight | **LIKELY READY, RE-VERIFY** | The CI iOS lane has previously run to a signed, validated IPA and a TestFlight upload (history below). Needs a fresh run on the release-candidate commit; secrets and plugin download pins re-confirmed by that run |
| E. Ready to distribute via TestFlight | **PARTLY PROVEN, ADS BROKEN** | A TestFlight build ran on an iPhone (gameplay OK) but **ads did not work** (cause unknown); IAP product and AdMob iOS setup unconfirmed |
| F. Ready for public production | **BLOCKED** | Zero device evidence; B3-class policy work, ASC forms, IAP, ads all open |

## Confirmed history (owner statement + GitHub Actions evidence, added 2026-10-09)
- **Owner-confirmed**: BeamShift previously built successfully through GitHub Actions; a build was uploaded to Apple TestFlight; the owner installed and launched it on an iPhone; gameplay ran, but **AdMob ads did not work**.
- **Actions evidence (`gh run list/view`, read-only)**: workflow `Release CD`, job `ios-appstore` concluded `success` on 2026-09-30 (run 36710564607 and 36716930567 on `e8f3e77`, TestFlight upload step *skipped*) and, with the full chain *Import signing certificate, Verify signing identity and provisioning profile, Stamp version + signing identifiers, upload-artifact, Validate the built IPA, Upload to App Store Connect (TestFlight)* all `success`, on 2026-09-30 (run 36723609197, `af63fa0`, `main`) and 2026-10-01 (run 36924049624, `71062bd`, `dev_abhilas`, 5m55s). The log of 36924049624 shows `AdMob production ids stamped for ios` and the StoreKit plugin download (`godot-store-kit` v1.5.0). Which of these runs produced the build the owner installed was not recorded and is not assumed.
- **This corrects earlier text in these reports** ("CI never run", "no TestFlight build exists"): the lane has run successfully end to end at least three times and a TestFlight build existed. What is NOT proven is everything the owner's observation points at.
- **Why ads failed on iPhone: unknown.** Not diagnosed; do not assume. Candidates to check, none verified: iOS AdMob app/ad units not yet linked to a live App Store listing or not yet serving (no fill for unreviewed apps); wrong/placeholder ad unit or App ID on the iOS side; UMP/consent state with `tag_for_under_age_of_consent`; the plugin xcframework not linked/initialised in that IPA; SKAdNetwork items; the ads gate (`AdConfig.ads_active()`) being false because an id was missing. A device log from a current build is needed.
- **Still requires verification for the current tree**: current iOS build output, native plugins (AdMob v5.1.0, StoreKit 1.5.0, GodotApplePlugins), AdMob integration on device, StoreKit purchase/restore, Apple signing/profile validity, the effect of the uncommitted gameplay/VFX/save changes on iOS.

## Corrections to the brief
- **Game Center is not integrated.** `entitlements/game_center=false`; no Game Center code in `scripts/`. iOS identity is **Sign in with Apple** via the downloaded GodotApplePlugins AuthenticationServices extension (`platform_account.gd`), display-only, stores `{apple:true,name}` in `user://platform_account.json`. No progress sync exists (LOCAL ONLY).
- Apple sign-in cancel detection is a string heuristic (`contains("cancel")`), unconfirmed on device.

## Feature matrix (iOS column)
| Feature | iOS status | Evidence | Remaining |
|---|---|---|---|
| Bundle / version | OK in source | `com.foursagez.beamshift`; preset `application/version="10000"`, short `1.0.2`; CI stamps build number from run | Confirm in IPA |
| Min iOS / arch | OK in source | 17.0, arm64, iPhone only since D133 (`targeted_device_family=0`; was 2), `UIRequiresFullScreen`, portrait | Device |
| Renderer | Unverified | `mobile` renderer on Metal | iPhone perf run |
| Signing | Pipeline only | CI imports cert + profile, verifies identity/profile/team/bundle before export | Secrets, Apple Distribution cert, profile |
| Entitlements | Sign in with Apple only | preset `entitlements/additional` | Capability enabled on App ID |
| Privacy manifest | OK in source | `tracking_enabled=false`, no collected-data flags, `ITSAppUsesNonExemptEncryption=false`; CI checks `NSPrivacyTracking=false`, SKAdNetworkItems count (>=50) | Inspect built IPA |
| AdMob iOS | Code present, unproven | `AdBackendAdMob` shared with Android; iOS test ids exist; production ids via `ADMOB_IOS_*` secrets; plugin v5.1.0 iOS binaries fetched by CI; `GADApplicationIdentifier` stamped; CI compares to secret | iOS app/units in AdMob (CONSOLE), real test-device ads |
| ATT | Not used by design | no `NSUserTrackingUsageDescription`; child-directed | Keep it that way |
| UMP | Configured as under-age | `tag_for_under_age_of_consent=true` | Device behaviour |
| IAP | Implemented, never run | `store_kit_backend.gd` (godot-store-kit 1.5, StoreKit 2, iOS 17); purchase, restore, Ask-to-Buy pending, revoke handled; Settings has Restore button | ASC product `beamshift_no_forced_ads`, Paid Apps Agreement, sandbox test |
| Entitlement policy | Per-platform | Entitlements live in the local save; an Android purchase does not unlock iOS | State in store copy |
| Save | Same as Android | non-atomic (B4); `user://` is in the app sandbox; whether it lands in iCloud/iTunes device backup was not verified | Decide/verify |
| Account UI | Present | `account_screen.gd` supports Apple | Device |
| Gameplay, VFX, Tile Info | Shared code, same status as Android | Tests pass on desktop only | iPhone run |
| Orientation, safe areas | Unverified | Portrait; shared `SafeAreaMargin` | Notch/Dynamic Island, iPad |
| Icon / launch | Minimal | single 1024 RGB icon; Godot default launch screen | Optional polish |

## Requires Mac / Xcode / Apple access
- Mac/Xcode (or the GitHub macOS runner): archive, signing, IPA validation, simulator/device install, `xcodebuild` of generated project.
- Apple Developer account: distribution certificate, App ID with Sign in with Apple, provisioning profile, App Store Connect API key.
- App Store Connect: app record, IAP product + Paid Apps Agreement, App Privacy answers, age rating, TestFlight internal group, export compliance.
- Real iPhone (and iPad since family=2): everything in DEVICE_TEST_MATRIX.md iOS columns.
- AdMob console: iOS app + units + test devices.

## Minimum changes to begin TestFlight
1. Same B1 commit (shared code).
2. Provide secrets: `APPLE_TEAM_ID`, `IOS_DIST_CERT_B64/PASSWORD`, `IOS_PROVISIONING_PROFILE_B64`, `ASC_KEY_ID/ISSUER_ID/API_PRIVATE_KEY`, `ADMOB_IOS_*` (ads are OFF without them, which is acceptable for a first beta).
3. Run Release CD, lane ios, `testflight_upload` true; read the IPA validation output.
4. Install on an iPhone; then run the iOS rows of the matrix.

## Production-only blockers
Device verification of IAP/ads/lifecycle, App Privacy and age-rating forms, iOS AdMob production ids and app review, a decision on Sign in with Apple (B14), iPad layout check.

## RC Phase 1 update (2026-10-09)
- The save reliability fix (B4/B15) applies to iOS unchanged (POSIX rename is atomic). 323 + 41 automated tests pass; none exercise iOS. TestFlight blockers remain: B6 (lane never run on a macOS runner; signing/ASC/AdMob-iOS/IAP secrets unconfirmed), B14 (keep or drop Sign in with Apple), B10 (App Privacy form). AD_ID is Android-only; iOS has no ATT by design.


---

## iOS production-readiness pass (2026-10-09, NO BUILD; source, CI-log and plugin-source review only)

Scope: audit + safe source fixes + tests + docs. No IPA, no iOS export, no GitHub Actions trigger, no TestFlight, no Android build, no commit, no version change. Evidence labels: **CI-LOG** (read-only `gh run view --log` of run 36924049624, 2026-10-01), **PLUGIN-SRC** (read-only fetch of the pinned plugin source), **SOURCE**, **TEST** (automated), **DEVICE** (needs an iPhone, not done).

### Verdict
| Gate | Verdict |
|---|---|
| Safe to start a NEW TestFlight build later (after the B1 commit and secrets re-confirmed) | **YES, with the fixes below included.** The pipeline itself is proven end to end (CI-LOG); nothing here changes it. |
| Ads on iPhone | **UNPROVEN.** Packaging, SDK linkage, ids and Info.plist were all correct in the earlier IPA, so the original failure is *not* a packaging defect. The root cause is **not established**; the diagnostics added now will establish it from the next device log. |
| Public App Store release | **BLOCKED** on DEVICE evidence (ads, StoreKit sandbox, Sign in with Apple, safe areas) and ASC / Apple Developer / AdMob console work (list at the end). |

### AdMob on iOS - what the evidence rules in, and what it does not
Ruled OUT by the CI-LOG of the successful TestFlight run (1.0.1, build 10001.12.1):
- Ad ids missing or placeholder: `AdMob production ids stamped for ios`; `res://config/ad_ids.local.json` was packed (`Storing File: res://config/ad_ids.local.json`).
- `GADApplicationIdentifier` absent or sample: IPA validation `PASS present`, `PASS matches the production secret`, `PASS not Google's sample id`.
- SKAdNetwork list missing: `PASS SKAdNetworkItems count = 50`. ATT: `PASS NSUserTrackingUsageDescription absent` (by design; child-directed).
- Native SDK not linked: `AdMob: Patched project.pbxproj with SPM dependencies`; `GoogleMobileAds @ 13.9.0` and `GoogleUserMessagingPlatform @ 3.1.0` resolved; `poing-godot-admob-ads.release.xcframework` signed into the archive. (The plugin's `get_binary_path()` names a folder that does not exist and falls back to the `.release.xcframework` variant; the log shows the fallback worked.)
- iOS backend not selected: `AdManager._ready()` builds `AdBackendAdMob` for any `AdConfig.platform() != ""`; `platform()` maps `OS.get_name() == "iOS"` to `"ios"`.
- Android-only assumptions in shared ad code: none. No `OS.get_name()` branch exists in `scripts/ads/**` or `ad_manager.gd` other than `AdConfig.platform()`. The load timeout, retry back-off, stale-load and reconnect logic is pure GDScript over the plugin's uid-keyed callbacks and is identical on both platforms (TEST: `test_ads`, `test_ad_backend_admob`). Connectivity: `InternetManager` is a plain HTTPS probe, nothing Android-specific.

NOT ruled out (candidates, **none verified**):
1. **Silent plugin no-op.** The vendored wrappers are null-safe: if the native singleton `PoingGodotAdMob` is not registered in the running process, `MobileAds.initialize()` does nothing, `initialized` never fires and AdManager waits forever with no log. A clean build and link does not prove the singleton registered at runtime. *Now detected and logged (F1).*
2. **Consent branch.** The `consent_information.update()` callback never arriving (8 s timeout, then the SDK starts anyway - fine), or status REQUIRED with no form available, which deliberately does not start the SDK (`initialized(false)`, previously silent). *Now logged (F2).*
3. **No fill / unlinked app.** A brand-new iOS AdMob app and units, an app not yet in the App Store, child-directed treatment, max rating G and TFUA all reduce fill; AdMob can answer "no fill" for days. Load errors previously carried only `message`; they now carry `domain/code`, so "no fill" is distinguishable from "invalid ad unit" or "network".
4. **A TestFlight build is a production build.** `config/ad_test_devices.local.json` is deliberately excluded from release presets, so real ads (with real fill limits) are requested. Registering the tester's iPhone as a test device would need a debug-only path (not done).
5. UMP/SDK behaviour under `UIRequiresFullScreen` plus the iPad family: unobserved.

What the next device run must capture (Xcode console or `idevicesyslog`, lines prefixed `[Ads]`): plugin present, consent status/form, `SDK initialised ok=`, `rewarded load started` / `FAILED <domain>/<code>`. The 20 s load watchdog and 30 s to 240 s back-off keep retrying on their own.

### Fixes made (Android-safe; Android code paths unchanged)
| # | Defect | Files | Android impact |
|---|---|---|---|
| F1 | A missing native AdMob plugin was a silent no-op | `scripts/ads/ad_backend_admob.gd` (`REQUIRED_SINGLETONS`, `OPTIONAL_SINGLETONS`, `missing_singletons()`, `_preflight()`; `initialize()` now emits `initialized(false)` and a `push_error`) | When `PoingGodotAdMob` exists (every working Android build) behaviour is identical; one log line is added |
| F2 | Load failures lost the SDK error code; consent decisions were unlogged | same file: `describe_error()` gives `"domain/code: message"` for `rewarded_load_failed` / `interstitial_load_failed`; `[Ads]` logs for consent status, update failure, timeout and REQUIRED | Message text only; AdManager treats it as an opaque string |
| F3 | Safe-area insets were **Android-only**; on iPhone the HUD ignored the notch, Dynamic Island and home indicator | `scripts/ui/safe_area_margin.gd` (`uses_os_safe_area()`, pure `compute_insets()`; Android and iOS share the existing conversion) | Same math as before for Android (the body was only extracted) |
| F4 | Sign in with Apple: a user **cancel** was reported as a failure (Apple's cancel is `ASAuthorizationError` 1001 and the plugin forwards `localizedDescription`, which has no word "cancel") | `scripts/managers/platform_account.gd` `is_apple_cancel()` | iOS only |
| F5 | Sign in with Apple: the player's **name was never read** - the plugin's `full_name` is a `Dictionary` (PLUGIN-SRC `PersonNameComponents.toGodotDictionary`) and the code accepted only an Object | same file `_name_from()` (Dictionary or Object) | iOS only |
| F6 | Stale comment pointing at `third_party/godot_store_kit/` | `scripts/store/store_kit_backend.gd` | none |

Tests added: `test_ad_backend_admob` (missing plugin reported, singleton names match the vendored wrappers, error format), `test_ads` (iOS id table, production ids off behaviour, iOS rules through the shared manager), `test_ui_account` (Apple cancel 1001 and others, Dictionary name, first-authorization-only name kept), `test_managers` (iPhone 15 Pro inset conversion, platform gate), `test_store_backends` (StoreKit plugin contract and real event order), new `test_ci_store_config` (runs `tools/ci/stamp_store_config.sh ios` against a scratch layout).

### Sign in with Apple
- Path: `PlatformAccount` -> `ClassDB.instantiate("ASAuthorizationController")` (GodotApplePlugins build `bfade13...`, AuthenticationServices module plus SwiftGodotRuntime), `signin_with_scopes(["email","full_name"])`, signals `CONNECT_DEFERRED`. PLUGIN-SRC confirms the signal names (`authorization_completed(credential)`, `authorization_failed(message)`), that `identity_token`, `user`, `email`, `full_name` are exported, and that an unknown credential type arrives as `null` (handled as a failure).
- Only a `{apple:true,name}` flag is stored in `user://platform_account.json`; tokens are never read or stored. Not Game Center, no cloud, no Firebase.
- The entitlement `com.apple.developer.applesignin = Default` is in the preset (CI-LOG: the run succeeded with it, so the provisioning profile carried the capability).
- Cancel is silent (F4). Failure shows "Sign in with Apple failed. Please try again." Offline: `InternetBlocker` already gates the whole app. A sign-in failure never blocks play.
- Not done (design): no `getCredentialState` re-check at launch, so a revoked Apple ID stays "connected" locally until Sign out. Identity is display-only, so this is cosmetic. B14 (keep or drop the feature) is still open.
- DEVICE-only: that 1001 really arrives with that text; first-run name capture; sheet presentation under `UIRequiresFullScreen`.
- Apple Developer portal: App ID `com.foursagez.beamshift` must have **Sign in with Apple** enabled and the App Store profile regenerated after enabling it. The CI check verifies team, app id, expiry and certificate but **not** that the profile carries the capability; a missing capability makes `xcodebuild archive` fail loudly, which is acceptable.

### StoreKit and `beamshift_no_forced_ads` (PLUGIN-SRC audit of godot-store-kit v1.5.0)
| Check | Result |
|---|---|
| Product id | `beamshift_no_forced_ads` lives only in `StoreConfig`; it must exist in ASC as **non-consumable** (CONSOLE) |
| Call signatures | `initialize([ids])`, `getProducts([ids])`, `purchase(id, [])` (two args, as the plugin declares), `restorePurchases()` match PLUGIN-SRC |
| Status codes | OK 0, pending 2, cancelled 3, anything else is "failed": match the PLUGIN-SRC enum |
| Event order | the plugin emits `purchased_transactions` (the full `currentEntitlements` set) **before** `purchase_complete(0)`; the backend clears `_purchasing` on the first, so the entitlement is granted once, never twice (TEST) |
| Transaction completion | the plugin calls `transaction.finish()` for purchases and for `Transaction.updates` (Ask-to-Buy approvals): no unfinished-transaction leak |
| Pending (Ask to Buy) | `.pending` becomes `purchase_pending`; the later approval arrives via `Transaction.updates`, the entitlement is granted without UI |
| Restore | `AppStore.sync()`, then the backend re-instantiates the plugin to re-read entitlements; "nothing owned" is concluded after `RESTORE_SETTLE_SECONDS = 3.0` (the plugin emits nothing for an empty set) |
| Persistence | `SaveManager.entitlements`; offline keeps it; only an authoritative answer revokes |
| Android | untouched (`play_billing_backend.gd`) |

Residual risks, none fixed (design trade-offs that need sandbox or device data):
- **Refunds**: `Transaction.currentEntitlements` omits revoked transactions, so a startup query returns *nothing* for a refunded owner and the plugin never emits `revoked_transactions` for it. The local entitlement survives until a Restore finds nothing (the 3 s clock). The matrix row "refund then relaunch" will therefore NOT revoke on iOS by itself.
- **Slow restore**: if `currentEntitlements` takes longer than 3 s after `sync()`, the player sees "No purchases to restore" and the entitlement is revoked locally until the next launch re-grants it. Consider a longer window, or a non-authoritative timeout answer, once sandbox timing is known.
- `getProducts` and the plugin's own `updateProducts` run concurrently; a purchase tapped within milliseconds of launch could hit `noSuchProduct` (shown as "failed"). Very low probability.
- Old plugin instances are not freed after a restore (the Swift listener task captures `self`); handlers are idempotent, so duplicates are harmless.
- DEVICE / SANDBOX: purchase, cancel, Ask-to-Buy, restore after reinstall, offline mid-purchase, Paid Apps Agreement active, product "Ready to Submit" with a review screenshot.

### Save reliability on iOS
- `user://` is the app-sandbox data directory; `rename_absolute` is a POSIX atomic rename; the crash-safe tmp, verify, `.bak`, rename sequence (D131) is platform independent and unit-tested on desktop. Old saves load unchanged (additive fields, `_dict_field()` type checks). Files-app and iTunes sharing are off; the container is included in a normal iOS device backup (an upside; nothing is "synced").
- There is no app-lifecycle save hook, by design: state is saved on events (accepted move, completion, setting change). iOS may terminate a suspended app without notification; the worst case is losing an in-flight tap, not the file. DEVICE rows S1/S2 in DEVICE_TEST_MATRIX.md still apply.
- `platform_account.json` is written non-atomically; a corrupt file parses to null and is ignored (it only holds the identity flag).

### iPhone UI, performance, lifecycle (SOURCE)
- Portrait locked (`handheld/orientation=1`, `UIRequiresFullScreen`), `canvas_items`/`expand` at 1080x1920 logical, touch is emulated mouse (the same path as Android).
- **F3** closes the largest source-level gap: menus use `BASELINE_MARGIN` 96 canvas px (about 35 pt) on top, which is less than a 59 pt Dynamic Island inset, and gameplay used fixed 20 px gaps. The real inset (`UIView.safeAreaInsets` via `DisplayServer.get_display_safe_area()`, scaled by the same stretch factor as Android) now widens every margin. DEVICE: confirm the HUD plates clear the island and home indicator on an island iPhone and on an iPhone SE; the gameplay stack-shift formula (D106) was designed for Android and is unchanged.
- (SUPERSEDED by D133: now iPhone only) iPad was in the device family (`targeted_device_family=2`): portrait-only, full screen, letterboxing handled by `expand`. ASC will require iPad screenshots; consider iPhone-only if iPad is not a goal (owner decision, not changed).
- Back/navigation: iOS has no Back button; the `WM_GO_BACK_REQUEST` handlers are inert and every screen has an on-screen Back.
- App pause/resume: `InternetManager` re-probes strictly on `APPLICATION_RESUMED` / `FOCUS_IN`. System sheets (Sign in with Apple, StoreKit payment) make the app inactive then focus-in, which triggers one strict probe; being offline at that moment shows the blocker (intended). Audio is ducked by `AdManager` while an ad is up and restored afterwards (TEST).
- VFX, hint arrow, tile info: shared code. `VfxSettings` defaults to REDUCED on mobile with 4 or fewer cores (`OS.has_feature("mobile")` covers iOS). Metal through the `mobile` renderer and memory/jetsam limits: untested (DEVICE perf row).

### CI, signing, export (CI-LOG + SOURCE; the workflow was NOT modified)
- Pinned `macos-26`, Xcode 26.6, Godot 4.7.1-stable. Steps: import cert, install and verify the profile (team, app id, not development/ad-hoc, not expired, certificate embedded), stamp version (`CFBundleVersion = CODE.RUN.ATTEMPT`) and AdMob ids, download StoreKit 1.5.0 and GodotApplePlugins `bfade13...`, import, verify both extensions registered, export, validate the IPA (12 PASS checks), `altool` upload. The 2026-10-01 run ended `UPLOAD SUCCEEDED with no errors`; no `ITMS-` warning appears in the log.
- Bundle `com.foursagez.beamshift`; marketing `1.0.2` in the preset; min iOS 17.0 (matches StoreKit 1.5's requirement); arm64; signing "Apple Distribution" with a manual profile; export method App Store; `ITSAppUsesNonExemptEncryption=false`.
- Privacy manifest: Godot's generated `PrivacyInfo.xcprivacy` (tracking false, no tracking domains, no collected-data flags; reasons file-timestamp=3, boot-time=1, disk-space=3, active-keyboard=0, user-defaults=0). The Google Mobile Ads 13.9 and UMP 3.1 packages ship their own manifests. Apple validates required-reason APIs asynchronously by e-mail: **after the next upload read the ASC mail for ITMS-91053 / 91056** (not observable from here).
- Known log noise in the proven run: `Class '_TtC17SwiftGodotRuntime...' is implemented in both ...` (duplicate SwiftGodotRuntime between StoreKit and GodotApplePlugins, editor side), `ASAuthorizationAppleIDCredential already has constant ...`, `WARNING: Property not found: application/boot_splash/fullsize`, and, during the *import* step on the runner, `SCRIPT ERROR ... GodotPlayGameServices/export_plugin.gd:47` plus `Failed to load script platform_account.gd` (the Play Games addon is Android-only and fails to parse on the runner; the later export and IPA were fine). Confirm in the next run that `platform_account.gd` loads at runtime on iOS (DEVICE: the Account screen opens). Two copies of the Swift runtime in one process is a latent risk; flag it if StoreKit or Apple sign-in misbehave on device.
- Secrets (names only): `APPLE_TEAM_ID`, `IOS_DIST_CERT_B64`, `IOS_DIST_CERT_PASSWORD`, `IOS_PROVISIONING_PROFILE_B64`, `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_API_PRIVATE_KEY`, `ADMOB_IOS_APP_ID`, `ADMOB_IOS_REWARDED_ID`, `ADMOB_IOS_INTERSTITIAL_ID`. Values were not inspected.
- **Process blocker B1 still applies**: CI checks out a commit; the VFX, Tile Info, Hint Arrow, `addons/beamshift_export` and today's fixes are uncommitted, so a TestFlight build today would NOT contain them (and `project.godot` already enables the untracked `beamshift_export` plugin).

### TestFlight readiness checklist
- [ ] Owner approves and commits the staged source (B1), including this pass.
- [ ] Re-confirm the ten secrets exist (`gh secret list` shows names only).
- [ ] AdMob console: iOS app plus rewarded and interstitial units exist and match the secrets; "Privacy & messaging" configured for the iOS app; app linked to its App Store listing once it exists.
- [ ] App Store Connect: app record, TestFlight internal group, Paid Apps Agreement, IAP product (non-consumable) with price and screenshot, export compliance answered, App Privacy draft.
- [ ] Apple Developer: App ID has Sign in with Apple; App Store profile regenerated after enabling it; distribution certificate valid.
- [ ] Run Release CD, lane `ios`, `testflight_upload=true`; read the 12 PASS lines; read the ASC e-mail for privacy-manifest warnings.
- [ ] Install on an island iPhone; run the iOS rows of DEVICE_TEST_MATRIX.md (1-3, 6-9, 12, 14-20, 23-25 and the new I-rows); capture the `[Ads]` console lines for the ad rows.


---

## iOS final fixes + iPhone-only configuration (2026-10-09, D133; uncommitted, NO build / export / CI / TestFlight / commit / version change)

**Decision: BeamShift iOS V1 targets iPhone only. Native iPad support is deferred.** Evidence labels as above (SOURCE, PLUGIN-SRC, TEST, DEVICE) plus **CI-CFG** (read from the workflow/scripts, not run).

### Status legend (what each claim rests on)
| Claim | Level |
|---|---|
| Restore no longer revokes on silence/timeout; failure/cancel/interrupt keep the entitlement; late and duplicate callbacks are safe | SOURCE + TEST |
| Refunds cannot be detected with StoreKit plugin v1.5.0 | PLUGIN-SRC (limitation documented, not fixed) |
| `targeted_device_family = 0` (iPhone), so Xcode emits `UIDeviceFamily = [1]` | SOURCE + TEST (config); the final Info.plist value is a CI/IPA fact, NOT yet observed |
| AdMob rules/timeouts/retry/late callbacks behave identically on both platforms | TEST (fake backend through the shared manager) |
| Why iPhone ads failed historically | **UNKNOWN** - no device log; not claimed fixed |
| Safe areas, Dynamic Island, SE layout, Apple sign-in sheet, StoreKit sandbox, ads on iPhone | DEVICE - pending |

### StoreKit restore reliability (`scripts/store/store_kit_backend.gd`, `scripts/managers/store_manager.gd`)
Plugin facts (PLUGIN-SRC, v1.5.0 `GodotStoreKit.swift`):
- `updateProductStatus()` iterates `Transaction.currentEntitlements` and emits `purchased_transactions` **only if at least one verified, non-revoked item exists** (`revoked_transactions` only if one had `revocationDate != nil`). It never emits an empty list and never emits "finished". So *owns nothing*, *still loading*, *refunded*, and *enumeration failed (caught, `pushError`)* are indistinguishable from outside.
- `restorePurchases()` = `AppStore.sync()`; `restore_purchases_complete(0)` means "sync returned without throwing", **not** "entitlements are now enumerated" and **not** "owns nothing". Failure = status -1 (offline, user cancelled the Apple ID prompt, StoreKit error).

Old behaviour (defect): after a successful sync the backend waited a fixed 3 s and, if no entitlement event arrived, emitted an **authoritative empty set**, which `StoreManager` used to **revoke** a verified No Forced Ads entitlement. A slow `currentEntitlements` or a transient StoreKit error would silently take the purchase away until the next launch.

New behaviour:
| Situation | Result |
|---|---|
| Entitlement event with the product (any time, also late) | Granted once (`SaveManager.set_entitlement` is idempotent; `_ours_in` de-duplicates a doubled transaction list); authoritative |
| Empty `purchased_transactions` array | Ignored (nothing learned), nothing emitted |
| Sync OK, nothing arrives within `RESTORE_SETTLE_SECONDS` (3 s -> **8 s**) | `ownership_known([], authoritative=false)`: **never revokes**. UI: locally owned -> "The App Store did not confirm right now. Your purchase stays active on this device." (success); not owned -> "No purchases to restore on this account." |
| Sync fails / cancelled / offline (status != 0) | `purchase_failed("restore_failed")` -> "Purchases could not be restored. Check your connection and try again."; entitlement untouched; busy flag cleared |
| `AppStore.sync()` never returns (interrupted, Apple ID prompt abandoned) | 45 s watchdog (`RESTORE_TIMEOUT_SECONDS`) -> same `restore_failed`; entitlement untouched |
| Late or duplicate `restore_purchases_complete` | Ignored unless a restore is active (`_restore_active`, token) |
| Second Restore tap while one runs | Ignored (backend and `StoreManager._busy`) |
| Plugin instance replaced for the re-read | Old instance's signals are disconnected (`_drop_kit`), so a late callback from it cannot reach the new session |
| Explicit `revoked_transactions` item | Still revokes (the only authoritative revocation path) |

Android (`play_billing_backend.gd`) is untouched; its restore returns a real full query, so its authoritative-empty revocation and "No purchases" message are unchanged (`test_store.test_restore_flows` passes unmodified).

Tests: `test_store_backends` (+6: silence never revokes, slow answer accepted and timer quiet, failure/cancel/stale callbacks, interrupted restore times out, plugin instance replacement, duplicate transactions), `test_store` (+2: unconfirmed keeps entitlement; `restore_failed` keeps entitlement, frees busy, and a delayed grant still applies), contract test updated (an empty set is not evidence of non-ownership).

### Refund / revocation findings (PLUGIN-SRC)
- `Transaction.currentEntitlements` excludes revoked transactions, so `revoked_transactions` is effectively never emitted for a refunded non-consumable. `Transaction.updates` (the live listener) does fire on a refund, but the plugin only re-runs `updateProductStatus()`, which again omits the revoked item and emits nothing.
- Therefore, **with the pinned plugin and no new native code, an iOS refund of No Forced Ads cannot be detected.** The local entitlement persists. (Before this pass a Restore after a refund *would* have revoked it, but only through the same unsafe silence heuristic that could also revoke healthy owners; that path was removed on purpose.)
- Options, none implemented: (a) patch/fork the plugin to emit revocations from `Transaction.updates` / `Transaction.latest(for:)` (native change; needs approval and a new pinned release); (b) App Store Server Notifications V2 (needs a server; contradicts the local-only design); (c) accept. **Recommendation: accept for V1.** The benefit at stake is only the removal of interstitials; the rewarded hint and all gameplay are unaffected. Recorded as B21 (RELEASE_BLOCKERS.md). SANDBOX: refund then relaunch then Restore should show the "stays active" message.

### AdMob reliability review (SOURCE + TEST; DEVICE pending)
Re-verified in code, shared by Android and iOS (`AdManager` over `AdBackendAdMob`):
1. Native plugin detection: `_preflight()` checks `PoingGodotAdMob`; missing -> `push_error` + `initialized(false)`.
2. SDK init + consent: UMP update (child-directed `tag_for_under_age_of_consent`), 8 s consent timeout, REQUIRED+unanswered refuses to start (logged), then `RequestConfiguration` (TFCD/TFUA/rating G) and `MobileAds.initialize`.
3. Ids: `AdConfig.unit_id()`; iOS row separate from Android (tested); production ids from `config/ad_ids.local.json`; incomplete ids switch ads OFF (hints free), never a sample/empty unit.
4. Error diagnostics: `domain/code: message` on both load-failure paths.
5. Load callbacks: one in-flight load per kind (token), stale-failure counter in the backend, late success kept, duplicate success destroyed.
6. 20 s load watchdog, then abandon + back-off 30/60/120/240 s, reset on success; `_on_internet_restored` restarts hung loads and loads skipped offline (pre-existing, covered by `test_ads`).
7. Offline/online recovery; No Forced Ads (preloaded interstitial discarded, in-flight one discarded on arrival; rewarded untouched).
8. Rules untouched: every 4 eligible completions, >= 120 s, shown at NEXT LEVEL, rewarded-on-level suppression, reward only from the reward callback, ads never block progression; `reset_requires_ad()` still exempts owners.

**New (diagnostic only, no rule change):** `AdConfig.INIT_WATCHDOG_SECONDS = 30`. If the SDK has not reported `initialized` by then, `AdManager` raises a warning and sets `init_stalled` (cleared by a late answer). This covers the remaining silent shape "plugin registered but `MobileAds.initialize` never calls back". `AdManager._ready()` also logs one startup line (platform, test-ids flag, whether the rewarded/interstitial unit ids are set; never the ids). Tests: `test_ads` (+2).

**Not claimed:** the historical iPhone failure is *not* resolved or explained. The next device run must still capture the `[Ads]` log (matrix row I1).

### iPhone-only configuration (`export_presets.cfg`, preset "iOS" only)
- Godot 4.7.1 enum (confirmed in the editor binary: `"iPhone,iPad,iPhone & iPad"`): 0 iPhone, 1 iPad, 2 both. Changed `application/targeted_device_family` **2 -> 0**. The iOS export template (`ios.zip`) injects it as the Xcode build setting `TARGETED_DEVICE_FAMILY` (iPhone = `1`); Xcode writes `UIDeviceFamily = <array><integer>1</integer></array>` into the built Info.plist. **Expected final value: `[1]`.** That Info.plist array is produced by Xcode at archive time, so it is expected, not observed.
- Unchanged: bundle id `com.foursagez.beamshift`, min iOS 17.0, arm64, short version 1.0.2 / version 10000, signing (Apple Distribution, manual profile via CI), method App Store, `UIRequiresFullScreen`, `ITSAppUsesNonExemptEncryption=false`, Sign in with Apple entitlement, `game_center=false`; portrait lock stays `display/window/handheld/orientation=1`. Android preset and all CI scripts untouched (neither `.github/` nor `tools/ci/` sets or reads the device family).
- iPad icon slots stay empty (irrelevant for an iPhone-only target); iPad screenshots are no longer needed.
- Test: new `tools/tests/cases/test_ios_config.gd` (4 tests: family 0; identity/signing/min-iOS/entitlement preserved; portrait lock; Android preset free of the key).
- **CI proposal (NOT applied, needs approval):** the "Validate the built IPA" step could add one check that `plutil -extract UIDeviceFamily json -o - Info.plist` equals `[1]`. It is the only way to turn the expected value into an observed one before TestFlight. No workflow file was modified.

### iPhone UI / safe-area audit (SOURCE; no defect found, nothing changed)
- Insets: only `SafeAreaMargin` consumes `DisplayServer.get_display_safe_area()`, and every screen (main menu, level select, tutorial select, settings, account, about, privacy policy, age selection, pause, level complete, tutorial complete, gameplay HUD) instances it. `compute_insets()` derives the canvas scale as `visible_size.x / screen_size.x`, valid for both `expand` cases, so iPhone SE (9:16, canvas 1080x1920) and Dynamic-Island iPhones (canvas ~1080x2338) use the same ratio. Test: iPhone 15 Pro-style insets in `test_managers`.
- Full-screen overlays (Tile Info popup, Hint-ad dialog, Internet blocker) cover the screen with a dim and centre a panel. Tile Info caps itself at 82% of the viewport height (scrolls beyond); the dialogs are 900 px wide on a 1080 canvas and short. Centred with >= 9% of the height free on each side, they clear the island (~160 canvas px vs ~210 px free at 2338) and the SE status area (~58 vs ~172 at 1920) by construction.
- The Persistent Hint Arrow and VFX-1..5 are children of the board (`GridManager`), inside the HUD-bounded gameplay rect; they never extend into the safe areas. Purchase / Restore buttons live in Settings under `SafeAreaMargin`.
- Android arithmetic unchanged. `VfxSettings` defaults to FULL on an iPhone (more than 4 cores): thermal/perf on an SE-class phone is a DEVICE item.
- **Requires a real iPhone**: HUD plates vs Dynamic Island and home indicator (island iPhone and SE), Apple sign-in sheet over the game, StoreKit payment sheet inactive/active cycle with `InternetManager`, VFX frame rate, audio duck/restore around ads.

### Sign in with Apple / App Store configuration review
- Code unchanged since F4/F5 (cancel 1001, Dictionary name). Still DEVICE-unverified.
- Entitlements in the preset: Sign in with Apple only; Game Center off; no iCloud; local save only; no push.
- External work (not done; see STORE_SUBMISSION_CHECKLIST.md "iOS final fixes"): App ID capability + regenerated App Store profile; ASC app record; IAP product; Paid Apps Agreement; App Privacy answers; age-rating questionnaire; iPhone-only screenshots; AdMob iOS app/units/privacy settings.
- Privacy manifest / required-reason APIs: Godot-generated `PrivacyInfo.xcprivacy` (file timestamp 3, boot time 1, disk space 3, active keyboard 0, user defaults 0), tracking false; GoogleMobileAds 13.9 / UMP 3.1 ship their own manifests. Apple reports ITMS-91053/91056 asynchronously by e-mail after upload: **cannot be checked from here**.

### Verdict (iOS V1, iPhone only)
- **Source readiness: ready for a release-candidate commit** (no known source-level iOS defect remains that is fixable without a device, a plugin change or Apple console access).
- **Not store-ready**: DEVICE evidence (ads, StoreKit sandbox, Sign in with Apple, safe areas, perf) and Apple/AdMob console work are open. The historical ad failure remains unexplained.
