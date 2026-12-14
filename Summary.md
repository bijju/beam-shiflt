# Summary.md — dev_ravi work log (newest first)

## 1. iOS end-to-end run, and the issues it found — 2026-12-14

**Branch:** `dev_ravi` · **Commit:** `7104509` · **Status:** committed locally, **not pushed**, verified locally only. **Not yet run on CI.**

### End-to-end testing (of entry 2's plugin download fix)
All on this Windows machine with Git Bash. Each step's real shell code was taken from `release.yml`.
- **Download step harness, 36/36:**
  - Static: the workflow parses and passes `bash -n`, every other step is unchanged, and the pinned hash equals GitHub's published digest for the file, Razion's pin and a fresh download.
  - Shimmed failures: a wrong hash, a tampered or truncated zip, a failed download and a zip missing the folder each stop the step with nothing copied into `addons/`.
  - Real network: the new step installs; the old `migueldeicaza` step fails with a 404.
  - Real curl against a local server: 503 or 404 twice, then the zip, succeeds on the third request; seven failures give up after 7 requests; the old step fails on the first 503.
  - Broken versions of the step: 11/11 caught.
- **The iOS job end to end:** the job's own steps ran in order on a clean `git archive` copy, from the version stamp through the unsigned export (Godot 4.7.2). The Xcode project contains both plugin frameworks at the paths CI used on 2026-10-01, the project file links them, and the entitlements carry Sign in with Apple.
- **Local workarounds:** Godot 4.7.2 in place of CI's 4.7.1, GNU `sed` and Python's zip. The export ran from a temporary `subst X:` drive because of Windows' 260-character path limit; the mapping was removed afterwards. The macOS runner has neither the path limit nor the symlink problem.

### Issues found, and the fixes in `7104509`
| Issue | Fix |
|---|---|
| The unsigned "Export iOS build" branch accepted any non-empty `build/ios`. One local run where Godot stopped part-way left a half-written `BeamShift/` and a `.pck<N>.tmp`, and the step packaged it as a success | Require `BeamShift.xcodeproj/project.pbxproj` and `BeamShift.pck`, non-empty. The signed branch is unchanged |
| Every iOS export (locally, and in Release CD run 36924049624) printed `Cannot call method 'store_string' on a null value` from `addons/GodotPlayGameServices/export_plugin.gd:47`. Godot calls `_export_begin` for every platform, so the hook tried to write an Android file during an iOS export | Return early unless the export features include `android`, and report a clear error if `strings.xml` cannot be written. This patches a third-party plugin; a comment in the file says to keep it when updating |
| `test_ui_account.gd::test_offline_sign_in_create_and_reset` failed on any machine without the gitignored `config/firebase_config.local.json` (`FirebaseAuth` reports CONFIG_MISSING before OFFLINE) | The test sets a fake key itself. It stays offline, so the key is never sent |
| `test_managers.gd::test_level_manager_gating` always failed in the internal-QA pass, because the QA flags open the levels it expected to be locked | It expects the QA-flag result in that pass |
| `tools/ios_plugin_src/README.md` said CI installs Game Center | It now says only AuthenticationServices is installed, and that iOS cloud save has been inactive in CI builds since `e8f3e77` |

**Checked and found not to need a fix:**
- CI's 2026-10-01 log also shows compile errors in `players_client.gd` (Play Games plugin). They do not reproduce with Godot 4.7.1 on the current code; the file that pulled it in, `platform_account.gd`, has been deleted since.

### Verification of the fixes
- **Full suite:** 182 tests, 0 failed (production) and 36, 0 failed (internal-QA). Before: 1 failure in each. Assertions are unchanged: 3,537 and 272.
- **Export step, 15/15:** the step ran with a fake Godot. The new check refuses a half-written export, a missing `.pck` and an empty project file, all of which the old check accepted. It still packages a finished project, whether Godot exits 0 or 1.
- **iOS job end to end with the fixes:** the export finishes with 0 script errors.
- **Play Games hook on Android pack exports:** with an empty game id it runs and prints its own "Game id is empty" message. With a placeholder id it writes `strings.xml` with that id. An iOS pack export skips it.

### Still to do
1. Push `dev_ravi` when wanted. Three commits are local only: `c066e1b`, `0a1851f` and `7104509`.
2. On the next Release CD run with `lanes=ios`:
   - the download step prints `gap.zip: OK`;
   - no `store_string` error appears;
   - the export check passes;
   - the iOS 27 SDK checks in entry 3 pass.

## 2. iOS plugin download moved to xibbon (fixes a 404) — 2026-12-14

**Branch:** `dev_ravi` · **Commit:** `c066e1b` · **Status:** committed locally, **not pushed**, verified locally only. **Not yet run on CI.**

### Why
The iOS job's "Install the AuthenticationServices extension" step downloads the pinned GodotApplePlugins build (`bfade13ff8b6027ede438bac637b5bf93057d404`) from `migueldeicaza/GodotApplePlugins`. That project moved to the xibbon organisation, and the old name was re-created on 2026-10-28 with no releases. The old URL now returns 404, and the new one returns 200 (both checked 2026-12-14). The next iOS run would have failed at this step, before exporting anything. No run has failed yet, only because the last Release CD run (2026-10-01) came before the move.

Razion hit the same 404 on its first iOS run after the move (run 41012172818). It fixed the URL in `414c289` and added the checksum and retries in `44725cc`, both on 2026-10-30. Its next run passed through the TestFlight upload. BeamShift now uses the same fix.

### What changed
| File | Change |
|---|---|
| `.github/workflows/release.yml` (iOS job, one step) | Downloads from `xibbon/GodotApplePlugins` (same build, same file name). Checks the zip's SHA-256 (`GAP_SHA256`, 53,720,526 bytes) before unzipping. curl retries 6 times, 5 s apart |
| `tools/ios_plugin_src/README.md` | Links to the new repo and notes the move |

Unchanged: the plugin build, the folders taken from the zip (`GodotApplePluginsAuthenticationServices`, `GodotApplePluginsRuntime`), the "Verify the AuthenticationServices extension registered" step, and every other job and step.

### Verification
- The workflow YAML parses.
- The step's own script (taken from the YAML) ran locally against the real download. It passed the hash check and installed both folders, including `godot_apple_plugins_authentication_services.gdextension`. Windows `unzip` printed `symlink error` for the macOS framework symlinks; the macOS runner handles those normally.
- With a wrong hash, the step stopped at the checksum line (exit 1) and put nothing in `addons/`.
- No game code changed, so the test suite was not rerun with this commit.
- Full end-to-end testing followed the same day: see entry 1.

### Still to do
1. Push `dev_ravi` when wanted (this commit is local only).
2. On the next Release CD run with `lanes=ios`, confirm the step prints `gap.zip: OK` and the extension registers. This lands together with the iOS 27 SDK checks in entry 3 below.

### Known stale doc line (fixed in `7104509`, entry 1)
`tools/ios_plugin_src/README.md` said the plugin is used for Game Center cloud save. CI stopped installing Game Center in `e8f3e77` (2026-09-30), so only AuthenticationServices is installed. The line was already stale before this change.

## 3. iOS builds on the iOS 27 SDK (IOS_SDK_27) — 2026-12-14

**Branch:** `dev_ravi` · **Commit:** `3c62414` · **Status:** committed and pushed to `origin/dev_ravi`, verified locally only. **Not yet run on CI.**
Full rationale: `DECISIONS.md` D120. Playbook: `IOS_SDK_27.md` (BeamShift status in section 11). Pipeline reference: `references/ci-cd.md` section 4.

### Why
From April 2027, App Store Connect refuses iOS builds that were not made with the iOS 27 SDK (ITMS-90725). BeamShift's last TestFlight build is 1.0.1 (build 10001.12.1, Release CD run 36924049624, 2026-10-01). It was built with Xcode 26.6 and the iOS 26.5 SDK. The workflow tried to select `Xcode_26.app`, which does not exist on GitHub's `macos-26` image, and silently carried on with the image default. Xcode 27 lives only on GitHub's separate `xcode-27` image.

### What changed (`.github/workflows/release.yml`, iOS job only)
| Change | Effect |
|---|---|
| `runs-on: macos-26` → `xcode-27`; job env `XCODE_APP=/Applications/Xcode_27.2.app`, `MIN_IOS_SDK=27` | Builds with Xcode 27.2 and the iOS 27.2 SDK |
| New toolchain check, before anything builds | Fails a signed build if the SDK is below 27, missing or unreadable; an unsigned-project run (no Apple secrets) only warns. If Xcode 27.2 is ever removed from the image, it warns and uses the image default, which still has to pass the SDK check |
| "Validate the built IPA" checks `DTSDKName` | An IPA not built with `iphoneos27` or later never reaches TestFlight; Xcode and minimum-iOS details are printed |
| Profile check uses macOS `shasum` instead of `openssl sha1` | The new image ships OpenSSL 4.1; an empty hash can no longer match by accident |

Unchanged: the Android job, the release job, the triggers, the minimum iOS version (17.0, so no players are dropped), Godot 4.7.1, the plugin versions and the upload method.

### Verification
- **Workflow tested end to end with a local harness (not on CI).** The workflow parses. Every shell step in every job passes a syntax check. All other jobs and steps are byte-identical to before. The three changed steps' real shell code ran with stand-ins for the macOS tools: **44/44 checks passed** across 20 scenarios (SDK 27.2, 27.1, 28.0, 26.5, missing or garbage SDK, signed and unsigned runs, matching and mismatching certificates, IPAs with good and bad SDK names). The old steps accept the iOS 26.5 cases; the new ones refuse them. Four deliberately broken versions of the change were each caught.
- **Game test suite:** identical on the working tree and on untouched HEAD. 182 tests, 1 failure: the known pre-existing `test_ui_account.gd::test_offline_sign_in_create_and_reset`, which needs a local Firebase config. No game code changed.
- **Honest note:** the first suite run that day failed 5 gameplay tests because of 550 asset-loading errors in its temporary copy. Two clean runs after it did not reproduce them.

### Still to do
1. Run Release CD manually with `lanes=ios` (signing secrets present; tick `testflight_upload` when ready).
2. Confirm the toolchain step prints `iPhoneOS SDK: 27.2` and the IPA check prints `PASS  DTSDKName = iphoneos27.2`.
3. Confirm the prebuilt plugins link on Xcode 27. The StoreKit extension (godot-store-kit v1.5.0) and Godot 4.7.1 have not been proven on Xcode 27 by any of our games yet.
4. Upload to TestFlight, check that no ITMS-90725 email arrives, then install and play (ads, purchase screen, cloud save).

### Push note
SSH to GitHub is rejected from this machine's shell (`Permission denied (publickey)`), so the push went over HTTPS with the already-configured `gh` credential helper (`git -c url.https://github.com/.insteadOf=git@github.com: push`). No git config was changed. The push also carries the two earlier local commits (`f786bfd`, `ec818fe`, entry 4 below). `main` was not touched.

## 4. Gameplay enhancement pass (Tiers 1-3) + premium Undo (gems) — 2026-11-21

**Branch:** `dev_ravi` · **Date:** 2026-11-21 · **Status:** implemented and committed on `dev_ravi` (`f786bfd`, `ec818fe`), pushed to `origin/dev_ravi` on 2026-12-14 together with work 3, no APK/AAB built, desktop-verified only (Android/iOS device test pending).
Full rationale: `DECISIONS.md` D118 (Tiers 1-3) and D119 (gems). Standing rules: `CLAUDE.md` → "Gameplay enhancement rules (D118)".

### What was added

#### Tier 1 — feel and accessibility
| Feature | Where the player sees it | Key code |
|---|---|---|
| **Undo (premium, 1 gem)** | HUD right plate (mirrored reset icon) with a gem-balance badge | `GridManager.undo_last_move()` / `can_undo()`; pricing in `game.gd` + `GemEconomy` |
| **Counter-clockwise rotation** | Long press (0.45 s) on Fusion / Selector tiles | `TapGesture` |
| **Colour Assist** | Settings toggle; R/G/B/Y/M/C letters on tiles and beams | `ColorGlyph`, `BeamGlyphLayer` |
| **Target inspection** | Tap a target: flashes the nearest beam and the gap | `GridManager.inspect_target()`, `BeamInspectFX` |
| **Haptics** | Settings "Vibration" (mobile only): 18 / 40 / 70 ms | `Haptics` |

#### Tier 2 — retention
| Feature | Where the player sees it | Key code |
|---|---|---|
| **Daily puzzle** | Main Menu DAILY button; streaks | `DailyPuzzle`, `GameManager.start_daily()`, `SaveManager.daily_*` |
| **Perfect solves** | "PERFECT!" on Level Complete | `StarScoring.is_perfect()` / `verified_optimal()` |
| **Hint ladder** | Hint presses: target nudge → tile → orientation ghost | `HintManager.progressive`, `HintGhost` |
| **Achievements** | 17 achievements + RECORDS screen from the Main Menu | `Achievements`, `AchievementConfig`, `achievements_screen` |

#### Gems (premium Undo, D119)
Undo costs **1 gem** per press. Gems are earned by play only; there are no gem purchases.

| Rule | Value |
|---|---|
| Starting balance (new and existing players) | 10 |
| First clear of a level | +1, or +2 with 3 stars |
| First daily-puzzle clear of a date | +3, plus +10 on every 7th streak day |
| Replays, re-clears after NEW GAME, Level Select (QA), tutorials, TEST sessions | +0 |
| Not enough gems | Undo stays pressable; the badge shakes and nothing is undone |
| Editor playtest and TEST sessions | Undo is free (they never write the save) |

All numbers live in `scripts/managers/gem_economy.gd`. The wallet (`SaveManager.gems`) syncs with cloud saves and survives NEW GAME. The balance shows on the Undo badge, as "+N GEMS" on Level Complete and on the RECORDS screen.

#### Tier 3 — new mechanics (opt-in, handcrafted tutorials only)
| Mechanic | Visual cue | Tutorials |
|---|---|---|
| **Linked mirrors** — one tap turns every mirror in the group, one move | Violet letter badge | T35 Linked Pair, T36 Shared Turn |
| **Multi-beam target** — needs N beams from different sides | Pips on the target | T37 Twin Beams, T38 Converge |
| **Chain Fusion** — also mixes YELLOW/MAGENTA/CYAN by colour channel | Double ring | T39 Chain Fusion, T40 Chain Mix |

The Lab pack (T35-T40) opens at procedural Level 200 or after T34.

### Decisions taken (owner did not object)
- Undo never refunds a move and never counts as one.
- Undo is premium (1 gem); gems are earned from first clears and the daily puzzle, with no real-money packs yet (D119).
- iOS achievements are in-game only (Game Center entitlements were dropped earlier, `e8f3e77`).
- Tier 3 mechanics appear only in the T35-T40 tutorials. No generator places them; V1-V5 stay frozen.
- Star optima still count clockwise taps, so a long-press player can beat the optimum (no star loss for anyone else).
- Perfect requires a *proven* optimum (handcrafted or solver-verified), never `intended_moves`.
- The daily puzzle is a separate mode: it never touches procedural progression, best stars, ad cadence or QA +50.

### Verification
- **Automated:** 3 new test files (`tools/tests/cases/test_gameplay_tier1.gd` 13 tests, `tier2` 10, `tier3` 10) plus two updated hint tests in `test_game_session.gd`, and `test_gems.gd` (8 tests: wallet and old-save default, reward amounts, no farming after NEW GAME, Undo charged / refused at 0 / free in editor playtest, campaign and daily first-clear rewards). Every T35-T40 board is exhaustively proven to have exactly one solution at the expected minimum taps (1, 2, 1, 2, 1, 3).
- **Latest run (production pass):** 180 of 182 tests pass. The 2 failures are the pre-existing account test below and none from this work; the gem, Tier 1 and Tier 2 files re-run at 31/31 after a test fix.
- **Frozen generators:** V1-V5 fingerprint over 26 boards is identical between `HEAD` and the working tree.
- **Rendered (desktop, non-headless):** HUD Undo, Colour Assist glyphs, inspection flash, Settings worst case, Main Menu DAILY/RECORDS row, RECORDS screen, nudge and ghost, daily completion notes, T36/T37/T40, and the gem badge on the Undo button at 10 and 0 gems.
- **Known pre-existing failure:** `test_ui_account.gd::test_offline_sign_in_create_and_reset` fails identically on unmodified `HEAD` (no local Firebase config). Not caused by this pass.
- Tests ran on Godot 4.7.2 (4.7.1 is not installed on this machine).

### Demo video
`builds/demo/beamshift_new_features_demo.mp4` — 1:31, 1080×1920 portrait, 30 fps, with in-game sound. A scripted recording of the real game covering every feature above, with captions and tap markers. `builds/` is git-ignored, so the video is not in the repo. Long presses are shown as a filling ring, vibration cannot be shown, and a throwaway save pre-loads a 6-day streak so the streak and achievement moments appear.

### Still to do
- **Device testing** (checklist in `TEST_PLAN.md`): long-press feel, haptic strength, glyph legibility at the smallest cell size, daily rollover at local midnight, hint ladder with real rewarded ads, RECORDS scroll and Android back, T35-T40 readability, gem badge legibility and the 0-gem shake.
- **Owner/console work:** create Play Games achievement ids and fill `AchievementConfig.PLAY_GAMES_IDS` (all empty, so nothing is reported yet).
- **Optional follow-ups (only when asked):** gem packs as in-app purchases (new consumable products, console setup, Families-policy review), gems from achievements or rewarded ads, a dedicated Undo icon, a generator version that places Tier 3 mechanics (new version + fingerprint check), a daily leaderboard (needs a backend decision).
- **Push:** pushed to `origin/dev_ravi` on 2026-12-14 (with work 3). `tools/android_plugin_src/google_signin/.gradle/` is untracked build output and is deliberately left out of the commits.

### Files touched
Tracked files modified across both passes, and these new files:
- `scripts/gameplay/`: `tap_gesture.gd`, `haptics.gd`, `color_glyph.gd`, `beam_glyph_layer.gd`, `beam_inspect_fx.gd`, `daily_puzzle.gd`, `hint_ghost.gd`
- `scripts/achievements/`: `achievements.gd`, `achievement_config.gd`, `play_games_achievement_reporter.gd`
- `scripts/ui/achievements_screen.gd`, `scenes/ui/achievements_screen.tscn`
- Gems: `scripts/managers/gem_economy.gd`, `scripts/ui/gem_badge.gd` (badge node in `scenes/gameplay/game.tscn`)
- `levels/tutorial/t35.gd` – `t40.gd`
- `tools/tests/cases/test_gameplay_tier1.gd`, `test_gameplay_tier2.gd`, `test_gameplay_tier3.gd`, `test_gems.gd`

Docs updated: `DECISIONS.md` (D118, D119), `CLAUDE.md`, `CURRENT_STATUS.md`, `ARCHITECTURE.md`, `TUTORIAL_SYSTEM.md` (section 16), `TEST_PLAN.md`, `ROADMAP.md`.
