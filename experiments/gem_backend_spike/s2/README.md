# M2C-S2 — local Supabase stack parity run (EXPERIMENTAL)

**Not production. Not wired to the game.** Same rules as the S1 spike: local only, synthetic data, no hosted project, no store/billing call,
nothing under `scripts/`, `scenes/` or autoloads references this folder. Results: `docs/GEM_SHOP_M2C_S2_REPORT.md`.

## What runs here (all on 127.0.0.1)

| Component | Version | Status |
|---|---|---|
| Docker Desktop (WSL2 backend, Linux containers, per-user install) | 4.95.0 / engine 29.8.2 | installed 2026-10-14 |
| Supabase CLI | 2.120.0 (GitHub release, sha256 verified) | `../.tools/supabase-cli/` (git-ignored) |
| Postgres (Supabase image) | 17.11.0.004 | RAN |
| GoTrue (Auth) | v2.197.0 | RAN — real anonymous sign-in, ES256 JWTs |
| PostgREST | v16.4 | RAN — only schema `api` exposed |
| Edge Runtime (Deno) | 1.77.4 (Deno 2.1.4) | RAN — `fulfill-purchase`, `recovery` |
| Kong gateway | 2.8.1 | RAN |
| Studio, analytics/Logflare, Vault UI, hosted infrastructure | — | NOT used (disabled / not applicable) |
| Google Play / Apple verification | **synthetic HMAC-signed double** inside the Edge Function | no store API was called |

## Layout

```
s2/supabase/config.toml                              anonymous sign-ins on; `api` exposed; analytics + studio off
s2/supabase/migrations/20260101000000_gem_core.sql   GENERATED from ../supabase/migrations/0001_core.sql by tools/build_migration.py
s2/supabase/functions/_shared/common.ts              auth check (/auth/v1/user), least-privilege DB pool, HMAC helpers
s2/supabase/functions/fulfill-purchase/index.ts      claim -> verify (synthetic) -> app.fulfill_purchase
s2/supabase/functions/recovery/index.ts              issue / redeem recovery codes (+ account link)
s2/supabase/functions/.env                           THROWAWAY local secrets (fake-store key, binding key, recovery pepper)
s2/tests/                                            98 HTTP-level tests against the real stack (pytest)
s2/tools/build_migration.py                          the S1 -> Supabase migration transform (every delta is code)
```

## Deltas from S1 (what real Supabase forced)

1. **`auth` schema/`auth.uid()` are Supabase's.** S1's emulated copies and the S1 `app_owner` role were removed; objects are owned by `postgres`.
2. **`sub` is `auth.users.id` and cannot be chosen.** S1's recovery returned "a session for the old account". Real Auth cannot do that, so a
   `gem.account_links(auth_uid -> account_id)` table + `api.current_account()` / `app.resolve_account()` were added and every client-facing
   function and RLS policy resolves identity through them (a fresh install = a new anonymous user that gets linked on redemption).
3. **Account provisioning** is a trigger on `auth.users` (`app.on_auth_user_created`) inside GoTrue's sign-up transaction.
4. `revoke ... from public` now also covers schema `gem` (the append-only trigger function was PUBLIC-executable; unreachable, but tightened).
5. `service_role` really has `BYPASSRLS` here; the S1 stand-in logins (`spike_service`, `spike_client`) do **not** (role attributes are not inherited).
   The extra `gem_edge` login (member of `service_role`, no bypass, no superuser) is what the Edge Function connects as.
6. `config.toml`: `[api] schemas` gains `api` only. `gem`, `app`, `emu_auth` are never exposed.

## Run

```bash
# one-time (done): Docker Desktop + Supabase CLI; then
cd experiments/gem_backend_spike/s2
supabase start                                     # pulls images the first time
supabase functions serve --env-file supabase/functions/.env &      # Edge Functions (keep running)
../.venv/Scripts/python.exe -m pytest -q tests     # 98 HTTP-level tests (~100 s); test_resilience.py restarts the DB container
# the original 202-test S1 suite against the REAL Supabase Postgres (`supabase db reset` first for a clean database):
cd .. && SPIKE_TARGET=supabase .venv/Scripts/python.exe -m pytest -q
supabase stop                                      # stop all containers (data volume is kept; `supabase stop --no-backup` drops it)
```

Keys in `tests/lib.py` are the Supabase CLI's **public local-development defaults** (the same on every machine), not secrets.

## Tear down

`supabase stop --no-backup` removes the stack's containers and volume. Docker Desktop itself: Settings → quit, or uninstall from Windows
"Installed apps" (per-user install, no admin needed). Downloaded images can be removed with `docker system prune -a`.

## M2C-S2.1 additions (hardening; see `docs/GEM_SHOP_M2C_S2_1_*.md`, D147)

* `supabase/migrations/20260102000000_s21_hardening.sql` is applied after the (unchanged) generated S2 migration. `supabase migration up` applies it without a reset; `supabase db reset` replays both.
* New Edge Functions: `register-device` (sign-up gate prototype), `probe-headers` (header-trust probe; never deploy). `recovery` now makes one call to `app.redeem_and_link`.
* New tests `tests/test_s21_*.py` (54) + `tests/lib21.py`. The two lockdown tests only run with `S21_LOCKDOWN=1` via `bash tools/lockdown_phase.sh` (closes Auth sign-up, runs them, restores `config.toml`, restarts).
* `bash tools/run_matrix.sh` runs the whole matrix (S2+S2.1, S1 on Supabase PG17, S1 on PG16.9) and writes `../reports/s21_final_*.{log,xml}`.
* `python -I tools/cold_start_probe.py supabase 5` / `pg16 8`: cold-restart + 50-connection burst probe.
* `. ../env.sh` puts the git-ignored Supabase CLI and Docker Desktop's `docker.exe` on PATH (bash).
* The old `app.link_auth_user` is dropped; `app.redeem_recovery_code` remains only for the S1 suite and must not be used by any client path.
