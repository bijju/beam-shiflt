# Gem Shop — M2C-S3 staging deployment runbook (2026-10-14) — DOCUMENTATION ONLY

**Nothing in this file has been executed against hosted infrastructure.** It becomes usable only after the owner approves a staging project in
`GEM_SHOP_M2C_S3_DECISION_GATE.md`. Commands are illustrative; **verify every CLI flag against current Supabase CLI docs before use** (CLI used locally: 2.120.0).
Placeholders: `<PROJECT_REF>`, `<DB_PASSWORD>`, `<SECRET>` — real values never go in this repo, chat, CI logs or screenshots.
Roles: **Owner** = Abhilash (billing, dashboard, secrets vault, approvals). **Engineer** = Claude/dev session working under the owner's logged-in CLI. 

## A. Step table
| # | Step | Owner of step | Permissions needed | Expected result | Validation | On failure | Rollback |
|---|---|---|---|---|---|---|---|
| 1 | **Prerequisite approvals** | Owner | — | Written "yes" in the Decision Gate for: staging project, plan/budget ceiling, region, sign-up model attempt, legacy-JWT disable, wallet-only no-cloud exception *for staging only*, privacy counsel engaged | Gate rows marked APPROVED with date | Stop; do not proceed | n/a |
| 2 | **Create project** (`beamshift-gems-staging`) | Owner | New org/project, billing (Pro if backup tests wanted) | Empty project; DB password in vault; region as approved | Dashboard shows healthy; `supabase projects list` shows ref | Retry/choose other region | Delete project (synthetic only) |
| 3 | **Region** | Owner | — | Chosen per Architecture §4 criteria; recorded | Settings page region | — | New project in other region |
| 4 | **Auth configuration** per Security doc §1, then **JWT key migration** per §3 (rehearsed on a throwaway project first) | Owner (dashboard) + Engineer (tests) | Dashboard admin | Public sign-up off, anonymous off (model A), email provider on, no SMTP, asymmetric key active, legacy keys disabled, legacy secret revoked (last, only after rehearsal) | Test S3-SU-1 (bypass) and S3-JWT-1..7 | Re-enable legacy keys (reactivation documented); do not revoke the secret until rehearsal proves recovery | Re-activate legacy `anon`/`service_role`; if secret already revoked and unrecoverable → recreate project |
| 5 | **Secrets** | Owner | Dashboard/CLI | Function secrets set: `ORIGIN_PEPPER`, `RECOVERY_PEPPER`, `BINDING_KEY`, `FAKE_STORE_SECRET` (all fresh random ≥ 32 bytes), Supabase secret key, `GEM_DB_URL` for `gem_edge`. **No store credentials.** | `supabase secrets list` shows names only; repo grep finds no values | Regenerate | `supabase secrets unset <NAME>` and rotate |
| 6 | **Database role + migrations** (see §B for ordering) | Engineer (owner supplies DB password) | Direct DB connection (owner IP allow-listed if network restrictions on) | Schemas `gem/app/api`, tables, functions, triggers, grants, RLS; `gem_edge` login role created by a **separate owner-run SQL snippet** with a generated password (never in a migration) | `supabase db push --dry-run` first; then S3-RLS-1..4, S3-DB-3,7 | Migration is one transaction ⇒ nothing applied; fix and re-run | §B.5 |
| 7 | **Edge Function deployment** (`register-device`, `recovery`, `fulfill-purchase` only) | Engineer | CLI logged in | Three functions listed; each `verify_jwt=false` as configured | `supabase functions list` equals allow-list (S3-EF-9); unauthenticated call → 401/405 | `supabase functions delete <name>` | Delete the function; redeploy previous git revision |
| 8 | **RLS & privilege validation** | Engineer | `postgres` connection | All S3-RLS/S3-DB tests pass | Test run output archived (no secrets) | Block deployment of anything else; fix migration forward | §B.5 |
| 9 | **Synthetic test accounts** | Engineer | via `register-device` only | Test users created through the gate (never dashboard-created, to exercise the gate); marked in a synthetic list | `select count(*) from gem.accounts` equals test count | — | Delete users via admin API; wallets retained rows removed by staging reset |
| 10a | **Header/proxy measurement** (temporary header-echo function) | Engineer, Owner approves | CLI | Table of header behaviour recorded in Security doc §8 | Function deleted; `functions list` re-checked | Delete immediately | Delete function |
| 10b | **Security smoke tests**: bypass, forged JWT + arbitrary session, direct credit attempts, privileged function calls, recovery eligibility, replay | Engineer | publishable key + test users | All S3-SU/JWT/DB/EF smoke tests pass | JUnit report | Stop; file finding; no further steps | Disable functions (`delete`) or close access |
| 11 | **Concurrency tests** (50-way purchase on one token, 10 accounts racing one token, 8-way recovery, crossing redemptions, 40-way gate) through the **pooler** | Engineer | test users | Exactly-one outcomes; `wallet_consistency_violations()` empty | S3-TX-5..7, S3-RL-* | If any count ≠ expected → treat as critical defect | Stop, preserve DB state for analysis |
| 12 | **Monitoring verification** | Owner + Engineer | Dashboard | Alerts from Architecture §13 fire in a forced test (e.g. burst of 429s); usage meters visible; budget alert configured | Screenshots/notes (no secrets) | Add missing alert | — |
| 13 | **Backup/restore rehearsal** (needs Pro) | Owner | Dashboard | Restore of the daily backup into a **new** project reproduces ledger and passes reconciliation | §C checks | Document gap | Delete restore project |
| 14 | **Resource cleanup** | Owner | Dashboard | Test users deleted, throwaway/rehearsal and restore projects deleted, probe functions removed, secrets rotated or unset; project paused/deleted if idle | Dashboard + `functions list` + secrets list | — | — |

Commands (illustrative, **do not run until approved**): `supabase login` · `supabase link --project-ref <PROJECT_REF>` · `supabase db push --dry-run` / `supabase db push` · `supabase functions deploy register-device --no-verify-jwt` (and the others) · `supabase secrets set --env-file <path-outside-repo>` · `supabase functions list` · `supabase functions delete <name>`.

## B. Migration strategy
### B.1 Versioning and layout
* A **new, reviewed staging migration set** is derived from the experiment (not copied): timestamped files `YYYYMMDDHHMMSS_<name>.sql` in a new `supabase/` folder of the future backend repository (location is decision row 13; the experiment folder is never the deployment source). Proposed order: `0001_schemas_roles_grants`, `0002_core_tables_ledger_triggers`, `0003_functions_money`, `0004_auth_links_sessions`, `0005_recovery`, `0006_signup_gate`, `0007_rls_policies`, `0008_privilege_lockdown`, `0009_catalog_config_seed` (**catalog seed = placeholders only; gem pack ids/prices are not approved**).
* Excluded from staging: `emu_auth`, `spike_*` roles, fixed-password role creation, `app.redeem_recovery_code`, `app.link_auth_user` (already dropped), probe tooling.
* Each file wrapped in `begin; … commit;`; no statement that cannot run in a transaction (`create index concurrently`, etc.) without a note.
### B.2 Backward compatibility (expand → migrate → contract)
Clients in the field may be older than the DB. Add columns/functions first, ship the client, remove later. Never rename in place; never change a function's return shape without a new versioned function (`api.get_wallet_v2`).
### B.3 Validation after every migration
Schema diff against an expected snapshot; `pg_proc.proconfig` fixed search paths; RLS flags; privilege matrix (`has_table_privilege`/`has_function_privilege` for `anon`, `authenticated`, `service_role`, `gem_edge`); run S3-RLS/DB tests. Block the next step if anything differs.
### B.4 Failed migration
Transactional ⇒ rolled back automatically; fix forward with a new file. If Supabase's migration history table disagrees with reality (partial manual edits), **stop**; staging is synthetic ⇒ reset to a clean project rather than hand-repair.
### B.5 Rollback reality
* Not every change is reversible. Automated "down" scripts are **not** promised.
* Reversible: new tables/functions/policies (drop them), new nullable columns.
* **Destructive — separate written approval + fresh backup + recovery procedure before running:** dropping or altering `wallet_ledger`, `store_purchases`, `account_links`, `revoked_auth_users`; disabling/dropping append-only or link-guard triggers; `truncate`; changing unique constraints on token hash / Apple txn id; column type changes on money columns; dropping `app.redeem_recovery_code` (client-visible only to tests, but still logged as destructive); any `DELETE`/`UPDATE` of ledger rows (refunds are **new** rows, never edits); pepper rotation (invalidates hashes).
* Recovery from a bad destructive change on staging: restore from backup (Pro) into a new project and re-point, or recreate from migrations (synthetic data only).

## C. Backup and disaster recovery (staging plan)
| Item | Plan (proposal) | Basis |
|---|---|---|
| Backups | Daily backups, 7-day retention on Pro; **Free has none** | Official pricing table 2026-10-14 |
| PITR | Optional add-on, $100/month per 7 days of retention; **not needed for staging**; recommended to evaluate for production before real money | Official pricing |
| Restore testing | Once on staging before approval to proceed: restore to a new project, run `wallet_consistency_violations()`, compare ledger sums to wallets, confirm triggers/policies/grants survive | UNVERIFIED how restore treats custom roles/passwords — check `gem_edge` |
| Wallet-ledger reconciliation | Nightly (staging: on demand) query: wallet balance = Σ ledger deltas per bucket; every `FULFILLED` purchase has exactly one credit row; no ledger row without a purchase/reward/refund/spend key | existing `app.wallet_consistency_violations()` |
| Lost-transaction recovery | A purchase VERIFIED but not FULFILLED (crash) is retried by the client with the same evidence → converges to one credit (LOCAL: 12 purchasers through DB restart/kill -9 converged to exactly one credit). Store-side (future): unconsumed purchases are re-presented by the store on next launch | LOCAL |
| RPO / RTO targets | Staging: RPO ≤ 24 h (daily backup), RTO ≤ 4 h (recreate from migrations + restore). Production (not decided): RPO minutes, which implies PITR | PROPOSAL |
| Retention | Staging backups follow the plan's 7 days; delete restore projects after test | PROPOSAL |
| Access | Backups reachable only by the owner dashboard role; no export to personal storage; no cloud storage created in S3 | PROPOSAL |
