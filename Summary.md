# Summary.md — Gameplay enhancement pass (Tiers 1-3) + premium Undo (gems)

**Branch:** `dev_ravi` · **Date:** 2026-11-21 · **Status:** implemented and committed locally on `dev_ravi` (not pushed), no APK/AAB built, desktop-verified only (Android/iOS device test pending).
Full rationale: `DECISIONS.md` D118 (Tiers 1-3) and D119 (gems). Standing rules: `CLAUDE.md` → "Gameplay enhancement rules (D118)".

## What was added

### Tier 1 — feel and accessibility
| Feature | Where the player sees it | Key code |
|---|---|---|
| **Undo (premium, 1 gem)** | HUD right plate (mirrored reset icon) with a gem-balance badge | `GridManager.undo_last_move()` / `can_undo()`; pricing in `game.gd` + `GemEconomy` |
| **Counter-clockwise rotation** | Long press (0.45 s) on Fusion / Selector tiles | `TapGesture` |
| **Colour Assist** | Settings toggle; R/G/B/Y/M/C letters on tiles and beams | `ColorGlyph`, `BeamGlyphLayer` |
| **Target inspection** | Tap a target: flashes the nearest beam and the gap | `GridManager.inspect_target()`, `BeamInspectFX` |
| **Haptics** | Settings "Vibration" (mobile only): 18 / 40 / 70 ms | `Haptics` |

### Tier 2 — retention
| Feature | Where the player sees it | Key code |
|---|---|---|
| **Daily puzzle** | Main Menu DAILY button; streaks | `DailyPuzzle`, `GameManager.start_daily()`, `SaveManager.daily_*` |
| **Perfect solves** | "PERFECT!" on Level Complete | `StarScoring.is_perfect()` / `verified_optimal()` |
| **Hint ladder** | Hint presses: target nudge → tile → orientation ghost | `HintManager.progressive`, `HintGhost` |
| **Achievements** | 17 achievements + RECORDS screen from the Main Menu | `Achievements`, `AchievementConfig`, `achievements_screen` |

### Gems (premium Undo, D119)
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

### Tier 3 — new mechanics (opt-in, handcrafted tutorials only)
| Mechanic | Visual cue | Tutorials |
|---|---|---|
| **Linked mirrors** — one tap turns every mirror in the group, one move | Violet letter badge | T35 Linked Pair, T36 Shared Turn |
| **Multi-beam target** — needs N beams from different sides | Pips on the target | T37 Twin Beams, T38 Converge |
| **Chain Fusion** — also mixes YELLOW/MAGENTA/CYAN by colour channel | Double ring | T39 Chain Fusion, T40 Chain Mix |

The Lab pack (T35-T40) opens at procedural Level 200 or after T34.

## Decisions taken (owner did not object)
- Undo never refunds a move and never counts as one.
- Undo is premium (1 gem); gems are earned from first clears and the daily puzzle, with no real-money packs yet (D119).
- iOS achievements are in-game only (Game Center entitlements were dropped earlier, `e8f3e77`).
- Tier 3 mechanics appear only in the T35-T40 tutorials. No generator places them; V1-V5 stay frozen.
- Star optima still count clockwise taps, so a long-press player can beat the optimum (no star loss for anyone else).
- Perfect requires a *proven* optimum (handcrafted or solver-verified), never `intended_moves`.
- The daily puzzle is a separate mode: it never touches procedural progression, best stars, ad cadence or QA +50.

## Verification
- **Automated:** 3 new test files (`tools/tests/cases/test_gameplay_tier1.gd` 13 tests, `tier2` 10, `tier3` 10) plus two updated hint tests in `test_game_session.gd`, and `test_gems.gd` (8 tests: wallet and old-save default, reward amounts, no farming after NEW GAME, Undo charged / refused at 0 / free in editor playtest, campaign and daily first-clear rewards). Every T35-T40 board is exhaustively proven to have exactly one solution at the expected minimum taps (1, 2, 1, 2, 1, 3).
- **Latest run (production pass):** 180 of 182 tests pass. The 2 failures are the pre-existing account test below and none from this work; the gem, Tier 1 and Tier 2 files re-run at 31/31 after a test fix.
- **Frozen generators:** V1-V5 fingerprint over 26 boards is identical between `HEAD` and the working tree.
- **Rendered (desktop, non-headless):** HUD Undo, Colour Assist glyphs, inspection flash, Settings worst case, Main Menu DAILY/RECORDS row, RECORDS screen, nudge and ghost, daily completion notes, T36/T37/T40, and the gem badge on the Undo button at 10 and 0 gems.
- **Known pre-existing failure:** `test_ui_account.gd::test_offline_sign_in_create_and_reset` fails identically on unmodified `HEAD` (no local Firebase config). Not caused by this pass.
- Tests ran on Godot 4.7.2 (4.7.1 is not installed on this machine).

## Demo video
`builds/demo/beamshift_new_features_demo.mp4` — 1:31, 1080×1920 portrait, 30 fps, with in-game sound. A scripted recording of the real game covering every feature above, with captions and tap markers. `builds/` is git-ignored, so the video is not in the repo. Long presses are shown as a filling ring, vibration cannot be shown, and a throwaway save pre-loads a 6-day streak so the streak and achievement moments appear.

## Still to do
- **Device testing** (checklist in `TEST_PLAN.md`): long-press feel, haptic strength, glyph legibility at the smallest cell size, daily rollover at local midnight, hint ladder with real rewarded ads, RECORDS scroll and Android back, T35-T40 readability, gem badge legibility and the 0-gem shake.
- **Owner/console work:** create Play Games achievement ids and fill `AchievementConfig.PLAY_GAMES_IDS` (all empty, so nothing is reported yet).
- **Optional follow-ups (only when asked):** gem packs as in-app purchases (new consumable products, console setup, Families-policy review), gems from achievements or rewarded ads, a dedicated Undo icon, a generator version that places Tier 3 mechanics (new version + fingerprint check), a daily leaderboard (needs a backend decision).
- **Push:** committed locally only. `tools/android_plugin_src/google_signin/.gradle/` is untracked build output and is deliberately left out of the commits.

## Files touched
Tracked files modified across both passes, and these new files:
- `scripts/gameplay/`: `tap_gesture.gd`, `haptics.gd`, `color_glyph.gd`, `beam_glyph_layer.gd`, `beam_inspect_fx.gd`, `daily_puzzle.gd`, `hint_ghost.gd`
- `scripts/achievements/`: `achievements.gd`, `achievement_config.gd`, `play_games_achievement_reporter.gd`
- `scripts/ui/achievements_screen.gd`, `scenes/ui/achievements_screen.tscn`
- Gems: `scripts/managers/gem_economy.gd`, `scripts/ui/gem_badge.gd` (badge node in `scenes/gameplay/game.tscn`)
- `levels/tutorial/t35.gd` – `t40.gd`
- `tools/tests/cases/test_gameplay_tier1.gd`, `test_gameplay_tier2.gd`, `test_gameplay_tier3.gd`, `test_gems.gd`

Docs updated: `DECISIONS.md` (D118, D119), `CLAUDE.md`, `CURRENT_STATUS.md`, `ARCHITECTURE.md`, `TUTORIAL_SYSTEM.md` (section 16), `TEST_PLAN.md`, `ROADMAP.md`.
