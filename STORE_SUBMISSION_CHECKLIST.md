# Store Submission Checklist (state as of 2026-10-09, derived from source and project docs; console state NOT VISIBLE from here)

Legend: [x] confirmed in source/docs, [ ] open, [?] cannot be established without console access.

## Common
- [x] Bundle/package `com.foursagez.beamshift`; product id `beamshift_no_forced_ads` (docs: ACTIVE in Play)
- [x] Privacy policy text in app and `docs/privacy-policy/index.html`; URL `https://abhilashdeva.github.io/beamshift-privacy/`
- [?] Hosted page equals current in-repo text (PRIVACY_AUDIT says the age-screen update was not yet published) (B10)
- [ ] Commit the intended build (B1)
- [ ] Production flag review: `BUILD_MODE=MODE_PRODUCTION` (done), generator flags (B12)
- [ ] Store listing text, screenshots, feature graphic, short/long description (not in repo; do not claim "remove all ads"; do not claim cloud/sync)
- [ ] Support contact/URL
- [ ] Licenses/attribution: Rajdhani font (OFL), Godot (MIT), AdMob/Billing/PGS plugins and Google SDK notices

## Google Play
- [?] App created; Internal testing track; Play App Signing accepted
- [ ] Upload keystore (CI secrets); `PLAY_GAMES_GAME_ID` secret; SHA-1 from App Signing into Play Games credentials; testers
- [ ] Target audience: mixed (9-12, 13-15, 16-17, 18+ per docs); Families declaration; IARC questionnaire
- [ ] Data safety form: local-only game data; ad SDK data (device/advertising identifiers, approximate location per policy text); purchases via Google
- [ ] Advertising ID declaration and `AD_ID` decision (B3)
- [ ] Ads declaration: contains ads = yes
- [ ] In-app product active, price set, license testers
- [ ] Confirm Billing Library version meets Play minimum (B11)
- [ ] Account/data deletion: no accounts are created by the app (Play Games is Google's); policy explains local deletion
- [ ] Device catalogue check (Vulkan renderer) (B16)

## Apple (TestFlight, then App Store)
- [ ] Apple Developer: App ID with Sign in with Apple, distribution cert, provisioning profile
- [ ] App Store Connect: app record, bundle id, TestFlight internal group
- [ ] Paid Apps Agreement + IAP product `beamshift_no_forced_ads` (non-consumable) + review screenshot
- [ ] App Privacy answers (matches `privacy/*` = nothing collected by the app; ad SDK disclosures per AdMob guidance; no tracking)
- [ ] Age rating; Kids/children positioning decision (child-directed ads, no ATT)
- [ ] Export compliance: `ITSAppUsesNonExemptEncryption=false` set
- [ ] AdMob iOS app + units; secrets `ADMOB_IOS_*`; SKAdNetwork list present (CI checks >=50)
- [ ] Decide on keeping Sign in with Apple (B14); if kept, privacy copy must match
- [ ] Icon (1024 RGB present) and launch screen acceptable
- [ ] Restore Purchases button present in Settings (yes)
- [ ] Review notes: app requires internet (B9)

## AdMob
- [?] Apps linked to store listings; production units; test devices registered; app-ads.txt if a developer site exists
- [x] Child-directed (TFCD, TFUA, G) on every request; no personalised ads

## RC Phase 1 update (2026-10-09)
- [x] AD_ID strip implemented in source (`addons/beamshift_export`, both permissions); [ ] verify on the built AAB's merged manifest BEFORE the first Play upload; answer the Advertising-ID declaration "No" and align Data Safety + `PRIVACY_AUDIT.md`.
- [x] Crash-safe save implemented and unit-tested (device checks S1/S2 still open).
- [ ] Owner approves `RELEASE_SOURCE_STAGING.md`, then commit (nothing is staged).

## iOS pass update (2026-10-09)
- [x] Source: safe-area insets now apply on iOS; Sign in with Apple cancel/name fixed; AdMob preflight/diagnostics added; tests green (see RELEASE_READINESS_IOS.md).
- [ ] Apple Developer: confirm Sign in with Apple is enabled on the App ID and the App Store profile was regenerated afterwards (CI does not check the capability).
- [ ] ASC: IAP `beamshift_no_forced_ads` is **non-consumable**, status Ready to Submit, review screenshot, Paid Apps Agreement Active.
- [ ] ASC: App Privacy answers must match the built IPA (`PrivacyInfo.xcprivacy`: no tracking, nothing collected by the app; AdMob/Google SDK disclosures per Google iOS guidance; child-directed ads, no ATT).
- [x] (D133) iOS V1 is iPhone only (`targeted_device_family=0`); no iPad screenshots needed.
- [ ] AdMob: iOS app + units + "Privacy & messaging" configured; link the app to its App Store listing after approval; expect limited fill before that.
- [ ] After the next TestFlight upload read the ASC e-mail for privacy-manifest (ITMS-91053/91056) notices.
- [ ] Store copy: Android and iOS purchases/progress are separate (local only); "No Forced Ads" removes interstitials only.


## iOS final fixes (2026-10-09, D133) - iPhone-only V1; external work NOT done by this pass
Implemented in source/tests: iPhone-only device family, StoreKit restore reliability, AdMob init watchdog. Everything below is Apple/AdMob console or device work.

**Apple Developer (owner)**
- [ ] App ID `com.foursagez.beamshift`: Sign in with Apple enabled; regenerate the App Store provisioning profile afterwards and refresh `IOS_PROVISIONING_PROFILE_B64`.
- [ ] Apple Distribution certificate valid (CI imports `IOS_DIST_CERT_B64`), team id secret `APPLE_TEAM_ID`.
- [ ] App Store Connect API key (`ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_API_PRIVATE_KEY`) for upload.

**App Store Connect (owner)**
- [ ] App record; platform iOS only; **iPhone** build only (no iPad) - verify after upload that no iPad device support is listed.
- [ ] Screenshots: iPhone only (current largest required size class - 6.9" / 6.5" per ASC at submission time; check ASC for the exact pixel sizes). No iPad screenshots.
- [ ] IAP `beamshift_no_forced_ads`: **non-consumable**, price, localisation, review screenshot, status Ready to Submit; Paid Apps Agreement Active; sandbox tester account.
- [ ] Age rating questionnaire (ASC shows the current questions); positioning decision: general audience with child-directed ads, **not** the Kids Category (Kids Category restricts third-party advertising).
- [ ] App Privacy ("nutrition label"): must match the built IPA. The app itself collects nothing and has no tracking (`PrivacyInfo.xcprivacy`: tracking false). Declare what the Google Mobile Ads / UMP SDKs collect per Google's current "Apple App Privacy details" guidance for child-directed, non-personalised ads (do not guess; copy from that guide). No ATT prompt by design.
- [ ] Privacy Policy URL: `StoreConfig.PRIVACY_POLICY_URL`; the public GitHub Pages copy must be published and match `PrivacyPolicyText`.
- [ ] Export compliance: `ITSAppUsesNonExemptEncryption=false` is in the plist (no questionnaire expected).
- [ ] Review notes: requires internet; Sign in with Apple is optional; Restore Purchases is in Settings.
- [ ] After the first upload read the ASC e-mail for ITMS-91053/91056 (required-reason API) notices.

**AdMob (owner)**
- [ ] iOS app + rewarded + interstitial units exist and match `ADMOB_IOS_APP_ID/REWARDED_ID/INTERSTITIAL_ID`; "Privacy & messaging" configured for the iOS app; link to the App Store listing after approval; expect limited fill before that.
- [ ] Optionally register the tester iPhone as an AdMob test device (a debug-only path does not exist for TestFlight builds; release presets exclude `ad_test_devices.local.json`).

**Physical iPhone (owner)** - DEVICE_TEST_MATRIX.md rows I1-I7, I9-I20.

**Needs approval before it is done**: a `UIDeviceFamily == [1]` check in the release workflow's IPA validation step (B22); any StoreKit plugin fork/upgrade for refund detection (B21).
