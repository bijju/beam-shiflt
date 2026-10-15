# Gem Shop — M2C-S3 staging architecture (2026-10-14) — PLANNING ONLY

**Status: PROPOSAL. Nothing here is approved, provisioned or deployed.** No hosted project exists. D143–D147 remain proposals; D148 (this
pass) records the S3 proposals. A later session must not treat any item as decided until the owner says so in `GEM_SHOP_M2C_S3_DECISION_GATE.md`.
Companion docs: `..._SECURITY_CONFIGURATION.md`, `..._DEPLOYMENT_RUNBOOK.md`, `..._TEST_PLAN.md`, `..._COST_AND_PRIVACY.md`, `..._DECISION_GATE.md`.

## 0. Baseline captured at the start of this pass
* Branch `dev_abhilas`, HEAD `2056f64` ("feat: prepare BeamShift Android and iPhone release candidate"), 126 uncommitted entries (modified + untracked) — all preserved; this pass added only new files under `docs/` and edited five root docs.
* Source inspected (paths verified): `experiments/gem_backend_spike/s2/supabase/{config.toml, migrations/20260101000000_gem_core.sql (507 lines), migrations/20260102000000_s21_hardening.sql (231), functions/{fulfill-purchase,recovery,register-device,probe-headers}/index.ts, functions/_shared/common.ts}`, `s2/tests/*.py`, `s2/README.md`, reports in `experiments/gem_backend_spike/reports/`.
* Facts re-fetched today from official Supabase pages: pricing (Free/Pro table, §Cost doc) and JWT signing-key migration/revocation (§Security doc). Everything else about hosted behaviour is **UNVERIFIED**.

## 1. What the spike is, and what it is NOT (gaps between the local experiment and a hosted environment)
The S2/S2.1 migration set and functions are an **experiment**. They must not be applied to a hosted project as they stand. Concrete gaps found while reading the source:

| ID | Gap | Why it matters hosted | Proposed handling |
|---|---|---|---|
| G1 | `20260101000000_gem_core.sql` ends with `create role spike_service / spike_client / gem_edge … password '<fixed>'` | Fixed, public passwords on login roles | Hosted migration set contains **no `create role … password`**. The Edge DB role is created once by a separate, un-versioned, owner-run step with a generated secret (runbook step 6) |
| G2 | Schema `emu_auth` and S1 emulation objects are in the migration | Dead emulation of Auth | Excluded from the staging migration set (rebuilt from `build_migration.py` without emulation) |
| G3 | `svc_read_*` RLS policies exist because the local `gem_edge` role is **not** `BYPASSRLS` | Hosted `service_role` bypasses RLS; `gem_edge` (a member) does **not** inherit `BYPASSRLS` (role attribute, not inherited — **UNVERIFIED hosted**) | Keep policies for the dedicated least-privilege role; test that `gem_edge` reads work and that it cannot write any table |
| G4 | `register-device` uses `SUPABASE_SERVICE_ROLE_KEY` (a **legacy HS256 JWT**) to call the Auth admin API | Disabling legacy keys (recommended) breaks it | Use the new secret API key via a function secret; behaviour of the auto-injected env vars after legacy-key disable is **UNVERIFIED** |
| G5 | `probe-headers` echoes request headers | Information disclosure if left deployed | Never in the migration/deploy list; a temporary measurement function is a separately approved runbook step with an auto-removal check |
| G6 | `functions/.env` holds throwaway secrets (git-ignored) | Must not be reused | Staging secrets generated fresh, stored only in Supabase function secrets + owner password manager |
| G7 | `config.toml` has local values (`site_url=127.0.0.1`, `enable_signup=true`, `enable_anonymous_sign_ins=true`, mail on Inbucket) | Local config is not hosted config; hosted settings are dashboard/Management-API driven | Checklist in the Security doc; do not `supabase config push` blindly (**UNVERIFIED** what it overwrites) |
| G8 | Origin key = first 16 hex of SHA-256(IP) (`originKey()`) | An IPv4 space is 2^32; a 64-bit unsalted truncated hash is trivially reversible ⇒ **personal data**, not anonymised | HMAC with a secret pepper; treat as personal data in the privacy inventory |
| G9 | `signup_attempts` purge runs only when the gate is called; `recovery_attempts` retention is undefined | Unbounded retention of origin keys | Scheduled purge (pg_cron, **availability UNVERIFIED**) or purge-on-write for both |
| G10 | Two recovery entry points exist (`app.redeem_recovery_code` legacy, `app.redeem_and_link`) | Legacy path is non-atomic w.r.t. linking | Drop `redeem_recovery_code` in the staging set (needs the S1 suite adjusted; destructive-migration rule §11 of the runbook) |
| G11 | `register-device` has no replay/nonce defence; only the origin/global limiter | Replays create more accounts, each counted | Acceptable only with value-side limits; see Security doc §3 |
| G12 | One recovery-code type | Lost-device and add-device have different risk | Add `purpose` to codes (design, Security doc §4) |
| G13 | Edge→DB connection string built from `SUPABASE_DB_URL` host + fixed password | Hosted pooler/direct choice and secret handling differ | Connection through the pooler in transaction mode with `prepare:false` (already set); advisory *xact* locks are transaction-scoped and work there — **UNVERIFIED hosted**, tested in the acceptance plan |

## 2. Architecture (proposed)

```
 Game client (Godot, Android first; iOS BLOCKED for gem IAP)
   |  HTTPS only, publishable key, user JWT (ES256, asymmetric)
   v
 +----------------------- Supabase STAGING project (dedicated, synthetic data only) -----------------------+
 |  API gateway (Kong/edge; header behaviour MEASURED, not assumed)                                        |
 |    |-- /auth/v1/*      GoTrue: public sign-up CLOSED; email provider ON (needed by register-device)     |
 |    |-- /functions/v1/* Edge Functions (verify_jwt=false; code verifies user + live session)             |
 |    |       register-device | recovery | fulfill-purchase   (no probe, no dev tools)                    |
 |    |-- /rest/v1/rpc/*  PostgREST: only schema `api` exposed (get_wallet, spend_gems, claim_level_reward)|
 |                                                                                                         |
 |  Postgres: schemas gem (tables, RLS on, no client write grants) / app (privileged fns, service_role only)|
 |            / api (client RPC, authenticated only).  Roles: anon, authenticated, service_role, gem_edge    |
 |  Backups (Pro: daily; PITR optional)   Logs (7 d on Pro)   Secrets (function secrets / Vault)          |
 +----------------------------------------------------------------------------------------------------------+
   ^ later, separately approved, NEVER in this pass: store verification (Google Play Developer API,
     Apple App Store Server API) called ONLY from fulfill-purchase with server-held credentials.
```

### 2.1 Component responsibility matrix
| Component | Responsible for | Must NOT do | Credential it holds |
|---|---|---|---|
| Godot client | UI, calls Edge/RPC with its session, retries with idempotency keys | Decide prices, gem counts, trust local wallet as paid currency | Publishable key, user session (refresh token = bearer secret) |
| API gateway | TLS, routing, key check, rate-limit headers | Be trusted for identity beyond what is measured | n/a |
| GoTrue (Auth) | Issue/refresh/revoke sessions, sign JWTs (asymmetric) | Open public sign-up | JWT signing keys (managed) |
| `register-device` | The ONLY account-creation door: gate → admin create → sign-in | Return the throwaway password; run when the gate is unreachable | Secret API key (admin) |
| `recovery` | Issue/redeem recovery codes via `app.redeem_and_link` | Consume a code before eligibility passes | `gem_edge` DB role, `RECOVERY_PEPPER` |
| `fulfill-purchase` | Verify evidence (synthetic now), then `app.fulfill_purchase` | Accept client gem counts; call store APIs in staging | `gem_edge`, binding/store secrets (synthetic) |
| PostgREST `api.*` | Spend/claim/read for the caller's own account | Expose `gem`/`app`; accept price/account parameters | none (user JWT) |
| `app.*` functions | Atomic money logic, locking, limits | Be reachable by `anon`/`authenticated` | `security definer`, fixed `search_path` |
| `service_role` | Server-side ops (**bypasses RLS**) | Appear in any client, repo, log or CI output | Secret API key / legacy JWT (to be disabled) |
| Owner (human) | Approvals, secrets, billing, legal | — | Dashboard, password manager |

## 3. Project isolation
* Dedicated project **`beamshift-gems-staging`** (name proposal), in its own organisation or at minimum its own project; **no** shared database with any other BeamShift or personal project; never the production project.
* Synthetic data only: accounts via `register-device`/test harness, wallets seeded by tests, purchase evidence from the HMAC store double. No real player, store, billing or child data enters staging.
* Separate secrets from the future production project; a staging secret leak must not imply production exposure.
* Owner-only org access; any collaborator is read-only on the dashboard (**role granularity UNVERIFIED**).

## 4. Region selection criteria (proposal; region NOT chosen)
Choose by, in order: (1) legal data-residency advice for the eventual production player base (India DPDP, EU/UK if distributed there, US COPPA) — **needs counsel**; (2) latency from the main player region (target round-trip < 150 ms); (3) availability of Edge Functions, Pro features and backups in that region (**UNVERIFIED per region**); (4) staying in one region for DB+functions to avoid cross-region hops. Staging should use the same region as the intended production so latency/limits are representative; changing region later means a new project (no in-place move, **UNVERIFIED**).

## 5. Database configuration
Postgres major version = whatever hosted offers (local tests ran 17.11). Migrations are the only schema path (no dashboard SQL edits). Extensions: only what is needed (`pgcrypto` if used; `pg_cron` only if approved for purges). Statement/idle timeouts for `gem_edge` set explicitly (e.g. `statement_timeout=5s`, `idle_in_transaction_session_timeout=10s`; values proposals, tune in staging). Connection mode: pooler transaction mode with `prepare:false`; direct connection only for migrations. PostgREST exposed schemas: **`api` only** (plus Supabase defaults that hold nothing of ours); `gem`, `app` never exposed. `max_rows` kept low (1000 default).

## 6. Authentication configuration — see `..._SECURITY_CONFIGURATION.md` §1–§4.
## 7. Edge Functions — see `..._SECURITY_CONFIGURATION.md` §6. Deployed names: `register-device`, `recovery`, `fulfill-purchase` only.

## 8. Secrets management
| Secret | Where it lives | Rotation | Never |
|---|---|---|---|
| Supabase secret API key | Function secret + owner vault | On suspicion / quarterly (proposal) | In client, repo, CI logs, chat |
| `gem_edge` DB password | Function secret | Quarterly, with a staged role-password change (runbook) | Embedded in a migration |
| `RECOVERY_PEPPER`, `ORIGIN_PEPPER` | Function secret | **Rotation invalidates stored code hashes / origin keys** — design a versioned pepper (`pepper_id` column) before first real use | Logged |
| `BINDING_KEY`, `FAKE_STORE_SECRET` | Function secret (staging only) | Free | Reused in production |
| Store API credentials | **Not created in S3** (future M3/M4) | — | In staging until separately approved |
Use Supabase function secrets (`supabase secrets set`, **verify current CLI syntax**) and, if wanted for in-DB use, Vault (**availability/limits UNVERIFIED**). Keep a written secrets inventory (names, owner, rotation date), never values.

## 9. Network exposure and API gateway behaviour
Public surface = Auth, three Edge Functions, `api` RPC. Optional DB network restrictions (`allowed_cidrs`) apply to direct connections only — set to the owner's IP for the migration window (**UNVERIFIED** how it interacts with the pooler). No Realtime, Storage, GraphQL use: disable or leave unused and confirm no gem object appears in their schemas (local test did this for OpenAPI/GraphQL). Forwarding-header behaviour is **measured on staging before any limit depends on it** (Security doc §8).

## 10. Row-level security — see `..._SECURITY_CONFIGURATION.md` §5 (matrix of tables × roles and the tests that prove it).

## 11. Database migrations — see `..._DEPLOYMENT_RUNBOOK.md` §B.
## 12. Backups — see runbook §C. Free plan has **no** backups; Pro has daily 7-day backups; PITR is a paid add-on (official table, 2026-10-14).

## 13. Logging and monitoring
* Log sources: Edge Function logs, Auth logs, Postgres logs, API gateway logs (retention 1 day Free / 7 days Pro).
* **Never log**: tokens, refresh tokens, recovery codes, raw purchase tokens, peppers, full IPs (log the keyed origin hash only), request bodies of recovery/purchase calls. Functions currently `console.error(pgMessage(e))` only — keep that rule; add a lint/test that function sources contain no `console.log(req`/body dumps.
* Audit trail = database tables (`wallet_ledger`, `store_purchases`, `purchase_verification_attempts`, `recovery_attempts`, `signup_attempts`, `refund_records`), not logs.
* Alerts (owner email, proposal): spike in 4xx/429 on register-device or recovery; any 5xx rate > 2% over 5 min; DB size > 70% of plan; Edge invocations > 50% of plan within 10 days; any non-empty result of `app.wallet_consistency_violations()` (scheduled check, runbook step 12); any `anon`/`authenticated` privilege drift (nightly `has_*_privilege` assertion script).

## 14. Resource limits and cost controls
Function request body cap 8 KB (enforced in code, also **UNVERIFIED** platform cap), per-function timeout well under platform limit (platform limits **UNVERIFIED**; look up before deploy), DB pool ≤ 8 per function instance as in `common.ts`. Cost controls, budget ceiling and cleanup: Cost doc §3–§4.

## 15. Explicit non-goals of S3
No project creation, no deployment, no store API call, no billing, no wallet credit, no gameplay/Godot/save/IAP/ads change, no policy publication, no build/commit/push.
