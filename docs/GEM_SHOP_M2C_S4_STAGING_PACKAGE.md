# Gem Shop — M2C-S4 staging-candidate package (2026-10-14) — LOCAL ENGINEERING, NOT DEPLOYED

**Status: a candidate, not an approval.** Everything below ran only on the local Supabase CLI stack with synthetic data. No hosted project exists, nothing was
deployed, no store/billing call was made, no game/save/IAP/ads/CI/version change. D143–D148 remain intact; this pass is **D149**.
Location: `experiments/gem_backend_spike/s4/` (git-untracked like the rest of `experiments/`). The S2/S2.1 experiment in `s2/` is untouched (regression baseline).
Companion docs: `..._AUTH_SECURITY.md`, `..._RECOVERY_AND_RETENTION.md`, `..._CROSS_PLATFORM.md`, `..._LOCAL_TEST_REPORT.md`, `..._DECISION_GATE.md`.

## 0. Baseline captured at the start
Branch `dev_abhilas`, HEAD `2056f64`, **132** uncommitted entries at the start (modified + untracked) — all preserved; this pass added only `experiments/gem_backend_spike/s4/`,
new `reports/s4_*` files, six `docs/GEM_SHOP_M2C_S4_*.md` and edits to five root docs. Source read (paths verified): `s2/supabase/{config.toml, migrations/20260101000000_gem_core.sql (507 lines),
migrations/20260102000000_s21_hardening.sql (231), functions/{_shared/common.ts, fulfill-purchase, recovery, register-device, probe-headers}/index.ts}`, `s2/tests/*.py`, `s2/README.md`, all S2.1 and S3 docs.

## 1. Free-first architecture (target: Supabase Free for staging, no claim that Free suits production)

```
 Godot client (NOT changed in this milestone)
   gameplay, puzzles, levels, movement: 100% offline, no Supabase dependency (local SaveManager wallet stays the gameplay wallet until M-integration)
   gem-shop / server-wallet features only: HTTPS, publishable key + user session JWT
        |
        v   Supabase (staging, Free)
   Auth (GoTrue): public sign-up CLOSED, anonymous sign-ins CLOSED, email provider ON only because register-device signs a throwaway user in
   Edge Functions (verify_jwt=false; code does the auth): register-device | recovery | fulfill-purchase     (3 functions, no diagnostics)
   PostgREST: schema `api` only -> get_wallet / spend_gems / claim_level_reward
   Postgres: gem (tables, RLS on, no policies, no API grants) / app (definer functions) / api (3 RPCs); roles: gem_edge (Edge) - nothing else of ours
```
Server-authoritative: purchased + earned balances, append-only ledger, atomic fulfilment keyed by the store transaction identity, recovery state. Minimal usage by design:
one wallet row per account, ledger rows only on money events, rate limiting as **counters** (one row per dimension+subject, no per-attempt rows), diagnostics purged on a schedule.

### 1.1 Required behaviour when things are unavailable (design contract for the later client work; nothing is implemented in the game)
| Situation | Contract |
|---|---|
| Device offline / Supabase down | **Puzzle play is unaffected** (levels, moves, solving, hints, tutorials never call Supabase). Shop/wallet screens show the last known server balance read-only with "can't reach the server"; **no gem spend or purchase starts**. (The game's existing `InternetBlocker` stance is a separate, app-level decision; this package does not require changing it.) |
| User has no server account | Nothing requires one for play. First wallet/shop use calls `register-device` (gated); failure (429/5xx) → shop unavailable, game unaffected. |
| Purchase verification pending | State `PENDING`/`202` is stored as a `purchase_verification_attempts` diagnostic only; **no credit, no consume/finish**; the client re-submits the same evidence later (idempotent by store transaction identity). |
| Wallet sync fails | Server wallet is the truth; the client treats a failed read as "unknown", never as zero; spends carry an idempotency key so a retry after an ambiguous failure cannot double-charge. |
| Recovery cannot complete | Refusals are `consumed:false` — the code is never burned by a refusal; unexpected failures roll the whole transaction back (`RECOVERY_FAILED`, `consumed:false`); retry after the stated `Retry-After`. |
| Limiter/JWKS/DB unreachable | Sensitive operations **fail closed** (503): sign-up creates nothing, recovery consumes nothing, purchases credit nothing. |
Local gem balance `SaveManager.gems` is never trusted as paid currency (D143) — unchanged.

## 2. Package contents
| Path | What |
|---|---|
| `supabase/config.toml` | `[auth] enable_signup=false`, `enable_anonymous_sign_ins=false`, `[api] schemas=["api"]` (no `public`/`graphql_public`), realtime/storage/studio off; three functions, `verify_jwt=false` |
| `supabase/migrations/20260201000000_s4_core.sql` | schemas, `gem_edge` **NOLOGIN**, all tables, RLS enabled on all 15 (no policies), ledger append-only triggers, retention policy table |
| `…000100_s4_money_sessions_ratelimit.sql` | wallet/purchase/spend/reward/refund functions (unchanged logic), session validity, `resolve_account`, keyed rate-limit primitives |
| `…000200_s4_recovery_signup_cleanup.sql` | link guard, auth triggers, `signup_gate`, `issue_recovery_code`, `redeem_recovery` + `redeem_lost_device`/`redeem_add_device`, `cleanup_expired` |
| `…000300_s4_api_and_privileges.sql` | the three `api.*` RPCs; the complete deny-by-default privilege model |
| `supabase/functions/` | `register-device`, `recovery`, `fulfill-purchase`, `_shared/common.ts` |
| `rollback/s4_down.sql` | **rehearsal-only**, destructive; deliberately outside `migrations/` |
| `tools/provision_local.py` | generates fresh secrets, enables `gem_edge` login, writes git-ignored `functions/.env` |
| `diagnostics/` | controlled temporary hosted header-probe template — **not** in the package |
| `tests/` | 101 tests (see the test report) |

## 3. What was removed from the experiment (and the test that proves it)
| Removed | Why | Proof |
|---|---|---|
| `create role spike_service/spike_client/gem_edge … password '…'` (fixed public passwords) | G1 | `test_migrations_contain_no_password_fixed_role_or_emulation`; the role is created NOLOGIN, login+password are a separate owner step |
| `emu_auth` schema, `app_owner`, S1 emulation | G2 | same test |
| `svc_read_*` RLS policies, every `grant select/insert/update` | G3 — the Edge role had read access to every table | `…no_api_or_edge_role_has_any_table_or_sequence_privilege` (zero privileges for anon/authenticated/service_role/gem_edge); `…rls_is_enabled…no_policies` |
| `gem_edge` as a *member of `service_role`* | inherited Supabase's broad `service_role` defaults | `…nothing_in_…_extra_power` (no memberships, no bypass/super/createrole, connection cap) |
| `probe-headers` | G5 echo endpoint | `…function_allow_list_has_no_diagnostic_endpoint`, `…no_function_echoes_headers…` |
| `functions/.env` throwaway values committed-by-convention | G6 | secrets generated per run; `.gitignore` guard test |
| `SUPABASE_SERVICE_ROLE_KEY` (legacy HS256 JWT) in `register-device` | G4 | `…never_use_the_legacy_service_role_key…`; `register-device` reads `GEM_SECRET_KEY` (new `sb_secret_…` model) |
| `SUPABASE_ANON_KEY`, `/auth/v1/user` hop, `SUPABASE_DB_URL` superuser string | legacy/over-privileged | same test |
| unsalted `sha256(ip)[:16]` | G8 | HMAC test in the Auth doc |
| `app.redeem_recovery_code`, `app.redeem_and_link`, `app.link_auth_user` | G10 non-atomic/legacy | migration scan |
| `public.s21_fault_*`-style leftovers | — | tests put faults in `gem.s4_fault_*` and remove them; `…public_schema_holds_nothing_of_ours` |
| `api.current_account()` / `own_*` policies / client table reads | no table is client-reachable at all | `test_privileged_rpc_surface_is_unreachable_through_rest` (REST + GraphQL) |

## 4. Function ownership / SECURITY DEFINER / search_path / EXECUTE review
* All 30+ functions in `gem/app/api` are owned by the migration role (`postgres`) — verified by catalog test. A dedicated non-login owner role was **considered and not adopted**: the definer functions must read `auth.sessions` and
  attach triggers to `auth.users`, and whether a hosted `postgres` role can grant those to a custom owner is **UNVERIFIED**. The documented Supabase pattern (definer functions owned by `postgres`) is kept; the compensating controls are the pinned `search_path` and the exact EXECUTE list.
* Every function: `set search_path = pg_catalog, pg_temp` (pg_temp explicit and last) and fully schema-qualified object references — catalog test `…pins_search_path…`.
* `SECURITY DEFINER` only where the caller lacks the rights the function needs; every `app.*` and `api.*` function is definer; the two guard-trigger functions (`gem.forbid_mutation`, `app.account_links_guard`) are invoker.
* EXECUTE: `PUBLIC` revoked everywhere (`aclexplode` test: zero PUBLIC grants); `anon` and `service_role` have **none**; `authenticated` has exactly `api.get_wallet`, `api.spend_gems`, `api.claim_level_reward`;
  `gem_edge` has exactly 11 reviewed `app.*` functions (set equality test). Never granted to any API/Edge role: `spend_gems`, `claim_reward`, `apply_refund`, `create_account`, `redeem_recovery`, `rec_fail`, `rl_add`, `rl_lock`, `cleanup_expired`, `wallet_consistency_violations`, `assert_session_valid`, `wallet_json`.
* Client reads go through `api.get_wallet`, which now also calls `app.assert_session_valid()` — closing the S2.1 residual that a forged/logged-out token could *read* a wallet (decision-gate row 7 effectively resolved for reads).
* `gem_edge` limits: `statement_timeout 8s`, `lock_timeout 5s`, `idle_in_transaction_session_timeout 10s`, connection limit 30.

## 5. Local deployment rehearsal (disposable data)
Executed (details and numbers in the test report): clean `supabase db reset`/`start` → 4 migrations applied cleanly → provisioning → candidate Edge Functions served locally → Auth config validated (closed sign-up paths) →
RLS/grant audit → recovery, concurrency and purchase-idempotency suites → DB container restart + killed-backend interruption → **rollback (`s4_down.sql`) and re-application** of the four migrations from files (objects gone → recreated; role back to NOLOGIN → re-provisioned → purchase+spend smoke passes) →
re-application to an already-migrated DB fails cleanly with `already exists` and changes nothing (forward-only by design). A logical dump (`pg_dump -n gem -n app -n api`, 187 KB) restored into a scratch database matched the source row counts with 0 `wallet_consistency_violations`.
No deployment command was ever run against a hosted project.

## 6. Cost-first hosted plan (facts from supabase.com/pricing, fetched 2026-10-14; everything else UNVERIFIED)
| Item | Free (staging) | Pro (production floor) | Assessment |
|---|---|---|---|
| MAU | 50,000 | 100,000, then $0.00325 each | Staging: a few dozen synthetic users |
| DB size | 500 MB | 8 GB, then $0.125/GB | Staging: < 50 MB (estimate, unmeasured: a few KB per account incl. its Auth row). Counters are bounded by cleanup |
| Egress | 5 GB | 250 GB | Fine |
| Edge Function invocations | 500,000 | 2,000,000, then $2/M | Per player: 1 register + ~3 per recovery/purchase. Staging: negligible |
| Log retention | 1 day (Auth audit logs 1 h) | 7 days | Evidence must be exported by the test runner, not read later |
| Inactivity | Pauses after 1 week | never paused | Staging will pause when idle — acceptable; do **not** build keep-alive automation without approval |
| Backups | **None** | daily, 7 days (PITR paid add-on) | **Backup/restore test on hosted Free: BLOCKED.** Alternative (needs approval): manual `supabase db dump`/`pg_dump` of the synthetic staging DB and restore into a **local** database — rehearsed locally in this pass (above) |
| Projects | 2 active | — | One staging project is enough |
**Free staging feasibility: FEASIBLE at $0** for everything except hosted backup/restore proof, 7-day log retention and always-on availability. **Production needs Pro or higher** (daily backups at minimum, PITR before real money, no pausing, logs, support) — *the Free plan does not meet production recovery requirements.*
Usage-based costs to expect on Pro: MAU beyond 100k, DB > 8 GB, egress > 250 GB, invocations > 2 M, compute add-ons (Micro credit $10 included), PITR. Legal/security prerequisites (not price): counsel review (Families/COPPA/DPDP), privacy policy + Data Safety + App Privacy updates, account-deletion path, hosted JWT/gateway proofs, refund policy.
**Keeping staging at $0:** one Free project, synthetic data only, no PITR/compute add-ons, spend cap on, no scheduled jobs, export evidence after each test run, accept pausing, tear the project down after the proof (staging data is disposable).

## 7. Hosted mapping & what cannot be validated locally
Every S4 setting has a hosted equivalent in `GEM_SHOP_M2C_S4_AUTH_SECURITY.md` §6. The runbook of `GEM_SHOP_M2C_S3_DEPLOYMENT_RUNBOOK.md` still governs; this package changes its step 3 ("migrations") to *this* migration set and removes steps that existed only for the experiment's gaps (role passwords in SQL, probe function). Not deployed; needs owner approval.
