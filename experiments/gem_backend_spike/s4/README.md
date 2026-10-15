# M2C-S4 — free-first staging-candidate package (EXPERIMENTAL, local only)

**Not production. Not deployed. Not wired to the game.** Nothing under `scripts/`, `scenes/` or autoloads references this folder. No hosted project exists.
Results: `docs/GEM_SHOP_M2C_S4_*.md`. The S2/S2.1 experiment (`../s2/`) is untouched and remains the regression baseline.

```
s4/supabase/config.toml                 sign-up + anonymous sign-ins CLOSED, only schema `api` exposed, realtime/storage/studio off
s4/supabase/migrations/                 4 forward-only migrations (core / money+sessions+ratelimit / recovery+signup+cleanup / api+privileges)
s4/supabase/functions/                  register-device, recovery, fulfill-purchase (+ _shared). NO probe/debug function.
s4/rollback/s4_down.sql                 REHEARSAL-only destructive rollback (never in supabase/migrations)
s4/tools/provision_local.py             generates fresh secrets, enables the gem_edge login, writes the git-ignored functions/.env
s4/tools/run_baseline.sh                re-runs the original 556-test matrix against the UNCHANGED s2 stack (reports/s4_baseline_*)
s4/diagnostics/                         controlled, temporary hosted header-measurement template (NOT in the deployable package)
s4/tests/                               S4 candidate suite (pytest, real stack)
```

## Run (needs Docker Desktop + the git-ignored Supabase CLI; stop the s2 stack first - same ports)
```bash
. ../env.sh
cd experiments/gem_backend_spike/s2 && supabase stop           # keeps its data volume
cd ../s4 && supabase start                                      # applies the 4 migrations
../.venv/Scripts/python.exe -I tools/provision_local.py         # secrets + gem_edge login + functions/.env (git-ignored)
(nohup supabase functions serve --env-file supabase/functions/.env > ../.data_fn_serve_s4.log 2>&1 &)
../.venv/Scripts/python.exe -m pytest -q tests -p no:cacheprovider
supabase stop --no-backup                                       # S4 data is disposable
```
`test_s4_zz_rehearsal.py` drops and re-creates every gem object (rollback + reapply rehearsal) and runs last.

## Differences from S2.1 (summary; details in `docs/GEM_SHOP_M2C_S4_STAGING_PACKAGE.md`)
No fixed passwords / `spike_*` roles / `emu_auth` / `svc_read_*` policies / table grants / `probe-headers` / legacy `redeem_*` paths / `SUPABASE_SERVICE_ROLE_KEY`.
`gem_edge` is NOLOGIN in the migration, has **zero table privileges** and an explicit EXECUTE list. Edge auth verifies ES256/RS256 against the JWKS (no `/auth/v1/user` hop,
HS256/none refused) and checks a live session. Rate limiting is HMAC-keyed counters (no raw IP, no per-attempt flood rows). Recovery is split into `lost_device` and `add_device`.
