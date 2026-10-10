# Release Source Staging Plan (RC Phase 1, revised in Phase 2, 2026-10-09)

**Nothing is staged or committed.** This is the explicit plan for the owner to approve. Branch `dev_abhilas` @ `024e189`.
Inventory (Phase 2, `git status -uall`): 99 entries = 34 modified tracked files + 65 untracked files (incl. `.uid` / `.import` sidecars). Of these, 7 untracked files (3 `amcient_amber` PNG + 3 `.import` + `run.bat`) are NOT to be staged.

## Integrity checks performed (SOURCE + script)
- Every `res://` path referenced from a changed/untracked file exists on disk (0 missing).
- Every referenced file that is not tracked is in the untracked list below (9), i.e. a modified-only commit WOULD break the build: `game.gd`/`grid_manager.gd` use `BoardCelebrationFX`, `RotationFeedbackFX` (class_name references), `hint_arrow.gd`, `TileInfoPopup`, the new PNGs.
- Every untracked `.gd` has its `.uid`; every untracked `.png` has its `.import`.
- Only reference to an ignored file: `config/ad_ids.local.json`, in documentation (intentional; read at runtime, injected by CI).
- Feature completeness: VFX-1 (`tile_impact_fx`), VFX-2/3 (`beam_flow_fx`), VFX-4 (`board_celebration_fx`), VFX-5 (`rotation_feedback_fx`), `vfx_settings`, persistent `hint_arrow` + `bs_hint_arrow_down.png`, Tile Information (`tile_info_popup`, `tile_info_registry`, 2 PNGs), their tests (`test_vfx_*` x4, `test_tile_info`, `test_ui_improvements`), assets, docs (ARCHITECTURE/CURRENT_STATUS/DECISIONS/TEST_PLAN/CLAUDE) are all present in the working tree.

## Commit group A (recommended: ONE commit, or A1 then A2 only if A1 builds on its own)
**A1 - gameplay/VFX/Hint/Tile Info/UI (must be atomic with its new files)**
- Modified: `scenes/gameplay/game.tscn`, `scenes/ui/level_complete_popup.tscn`, `scenes/ui/settings_menu.tscn`, `scenes/ui/tutorial_complete_popup.tscn`, `scripts/gameplay/game.gd`, `scripts/gameplay/grid_manager.gd`, `scripts/gameplay/hint_manager.gd`, `scripts/ui/about_screen.gd`, `scripts/ui/hint_ad_dialog.gd`, `scripts/ui/level_complete_popup.gd`, `scripts/ui/privacy_policy_screen.gd`, `scripts/ui/settings_menu.gd`, `scripts/ui/tutorial_complete_popup.gd`
- New scripts (+ `.uid`): `scripts/gameplay/{beam_flow_fx,board_celebration_fx,hint_arrow,rotation_feedback_fx,tile_impact_fx,vfx_settings}.gd`, `scripts/ui/{tile_info_popup,tile_info_registry}.gd`
- New assets (+ `.import`): `assets/ui/ad_confirmation/*`, `assets/ui/hints/bs_hint_arrow_down.png`, `assets/ui/level_complete/bs_star_gold_hd.png`, `assets/ui/tile_info/*`, `assets/ui/tutorial_complete/*`
- Tests (+ `.uid`): `tools/tests/cases/{test_tile_info,test_ui_improvements,test_vfx_beam_flow,test_vfx_celebration,test_vfx_impacts,test_vfx_rotation}.gd`; modified `test_families,test_game_session,test_level_complete,test_reset_ads,test_settings_redesign`; `tools/ui_shots/{shoot.sh,ui_shots.gd}`

**A2 - save reliability (this pass, independent of A1)**
- `scripts/managers/save_manager.gd`, `tools/tests/cases/test_save_manager.gd`

**A3 - version**
- `export_presets.cfg` (versionCode 10006 -> 10007, both Android presets). Confirm 10007 was never uploaded to Play; the existing 10007 AAB is stale (B2) so it likely was not.

**A4 - documentation**
- `ARCHITECTURE.md`, `CLAUDE.md`, `CURRENT_STATUS.md`, `DECISIONS.md`, `TEST_PLAN.md` (modified); `DEVICE_TEST_MATRIX.md`, `RELEASE_AUDIT_SUMMARY.md`, `RELEASE_BLOCKERS.md`, `RELEASE_READINESS_ANDROID.md`, `RELEASE_READINESS_IOS.md`, `STORE_SUBMISSION_CHECKLIST.md`, `RELEASE_SOURCE_STAGING.md` (new)


## Phase 2 additions (2026-10-09)
**A5 - Android AD_ID strip (independent of A1; must ship with the policy text)**
- New: `addons/beamshift_export/plugin.cfg`, `addons/beamshift_export/plugin.gd`, `addons/beamshift_export/plugin.gd.uid` (the `.uid` is required: other scripts reference the plugin by path only, but Godot regenerates uids and an untracked one churns every checkout)
- Modified: `project.godot` (enables the plugin; the ONLY change in that file)
- New test: `tools/tests/cases/test_android_manifest.gd` + `.uid`
- Privacy: `scripts/ui/privacy_policy_text.gd`, `docs/privacy-policy/index.html` (generated; both modified), `PRIVACY_AUDIT.md`, `STORE_RELEASE.md` (modified docs)
- Process: `.gitignore` (adds `tools/tests/coverage_report.html`)
- Do NOT publish the public privacy policy copy before the built AAB's merged manifest is confirmed free of both AD_ID permissions.

**Note on A3 (versionCode 10007)**: that bump pre-dates Phase 2 and was NOT touched or re-decided here (instruction: do not change version numbers). Owner must confirm 10007 was never uploaded before it is committed.

**Integrity re-check (Phase 2)**: every `res://` path referenced from a changed/untracked `.gd/.tscn/.tres/.cfg/.godot` file exists (0 missing); every untracked `.gd` has a `.uid` and every untracked PNG has an `.import` (0 missing); the only references to `amcient_amber` are its own `.import` files and these reports (so excluding it cannot break the build); no tracked file matches a secret/keystore pattern.

## DO NOT stage
| Path | Reason |
|---|---|
| `assets/ui/amcient_amber/**` (3 PNG + `.import`) | Unreferenced anywhere (0 hits in `.gd/.tscn/.tres/.cfg/.md`), misspelled folder, looks like stray art-pack samples (names "Boss Status Bar", "Objective Banner" match nothing in the game). Ships in the AAB if committed. **Owner decision (Phase 2): excluded from staging, NOT deleted.** Caveat: a build made from this working tree (not from a clean checkout/CI) would still package these three PNGs; build from the committed tree or add them to `exclude_filter` if that matters |
| `run.bat` | Local dev launcher with a hard-coded engine path. **Owner decision (Phase 2): excluded.** Left on disk, untouched |
| `tools/tests/coverage_report.html` | Generated by the test runner. **Now gitignored (Phase 2).** |

## Intentionally local, already git-ignored (verified with `git status --ignored`; none are tracked)
| Path | Contents |
|---|---|
| `config/ad_ids.local.json` | Production AdMob unit ids (CI normally writes it) |
| `config/ad_test_devices.local.json` | Owner test-device hashes; excluded from release presets, kept in `Android Debug` |
| `builds/` | All APK/AAB artifacts |
| `android/` | Generated Gradle build template + merged manifests |
| `addons/admob/android/bin/`, `addons/admob/downloads/`, translations | Plugin binaries downloaded by the plugin |
| `.godot/` | Editor cache |
| `tools/tests/coverage_report.txt` | Generated |
| Pattern coverage (`.gitignore`) | `*.keystore *.jks *.p12 *.p8 *.mobileprovision *.cer play-service-account*.json /signing/ .env* *credentials*.json AuthKey_*.p8` |

No tracked file matches keystore / credential / local-config patterns (`git ls-files` check, 0 hits).

## Suggested commands for the owner to run AFTER approval (not run here)
```
git add addons/beamshift_export project.godot .gitignore docs/privacy-policy scenes scripts assets/ui/ad_confirmation assets/ui/hints assets/ui/level_complete assets/ui/tile_info assets/ui/tutorial_complete tools/tests/cases tools/ui_shots export_presets.cfg *.md   # *.md also picks up PRIVACY_AUDIT.md / STORE_RELEASE.md
git status            # confirm assets/ui/amcient_amber and run.bat are NOT staged (they stay untracked)
git diff --cached --name-only | grep -E 'amcient|run.bat|coverage_report|local.json|keystore' && echo STOP
git diff --cached --stat
```
(`git add scripts` also picks up the untracked `.uid` files; verify with `git status` that no `A`-less new `.gd` is left behind.)

## Phase 3 review (2026-10-09, nothing staged/committed)
- Inventory unchanged: 99 entries (34 modified + 65 untracked). Plan complete: every untracked `.gd` has its `.uid`, every untracked PNG its `.import`, the export plugin (`plugin.cfg`, `plugin.gd`, `plugin.gd.uid`) and the `project.godot` enablement are in group A5, and `test_android_manifest.gd(.uid)` is covered by `tools/tests/cases`.
- No keystore/credential/local-config path is modified or untracked; `config/ad_ids.local.json`, `config/ad_test_devices.local.json`, `android/`, `builds/` are gitignored (`git check-ignore`). `amcient_amber` (6 files) and `run.bat` stay excluded; the staging commands never name them.
- CRLF warnings: `.gitattributes` is `* text=auto eol=lf` with `core.autocrlf=true`; the 23 warned working-tree files are CRLF and git normalizes them to LF on add. The diff is 34 files / +877 / -138 whether or not CR is ignored, so there is no line-ending churn in the commit. Do NOT run a manual dos2unix pass or `git add --renormalize`.
- `export_presets.cfg` diff is exactly the two `version/code` lines (10006 -> 10007); owner may use 10008 instead (RELEASE_READINESS_ANDROID.md, Phase 3 versionCode findings).
- Reconstruction: the "Suggested commands" stage every required file; gitignored items (production ad ids, game id) are injected by CI, so a clean checkout builds with ads OFF / hints free unless the CI secrets are present.
