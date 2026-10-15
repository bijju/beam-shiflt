# Gem Shop — M2C-S2.1 hardening report: security and recovery (2026-10-14)

**Findings only. D143–D146 remain proposals; nothing here approves staging, a refund policy, recovery UX or production billing.**
Scope kept: local Supabase only (127.0.0.1, CLI demo keys, throwaway secrets), synthetic users and purchases, no hosted project, no
store/billing API, no game / Godot purchase / ads / IAP change, no build, commit, push, CI or version change.
Everything lives under `experiments/gem_backend_spike/s2/` plus docs. Companion documents: `GEM_SHOP_M2C_S2_1_SECURITY_REVIEW.md`
(per-finding reproduction) and `GEM_SHOP_M2C_S2_1_DECISION_GATE.md` (exit criteria, recommendation).

## 1. Starting state and environment

* Branch `dev_abhilas`, HEAD `2056f64`, 123 uncommitted entries at start; the set of tracked-modified files is **identical** at the end (verified by diff). Only new untracked files were added under `experiments/` and `docs/`, plus doc edits.
* Tools reused, nothing installed: Docker Desktop 4.95.0 / engine 29.8.2, Supabase CLI 2.120.0, GoTrue v2.197.0, PostgREST v16.4, Edge Runtime 1.77.4, Supabase Postgres 17.11, portable PostgreSQL 16.9, Python 3.14.8.
* The Supabase database held only synthetic data (636 anonymous users + S1 test accounts), so it was reset with `supabase db reset` several times (migrations replayed from scratch). One throwaway GoTrue container (`s21_gotrue_ratelimit`, same image, port 9998) was started for the sign-up throttle experiment and removed.
* `config.toml` was swapped for the lockdown phase and restored byte-for-byte (`tools/lockdown_phase.sh` restores on exit; verified `enable_signup = true` afterwards).

## 2. Files modified / added

| Path | Change |
|---|---|
| `s2/supabase/migrations/20260102000000_s21_hardening.sql` | NEW (applied after the unchanged S2 migration): atomic `app.redeem_and_link`, immutable links + guard triggers, `gem.revoked_auth_users`, auth-user-deletion trigger, `app.assert_session_valid` / `app.session_is_live`, hardened `api.spend_gems` / `api.claim_level_reward`, `gem.signup_attempts` + `app.signup_gate`, recovery code expiry; **drops** `app.link_auth_user` |
| `s2/supabase/functions/recovery/index.ts` | redeem is one call to `app.redeem_and_link`; origin key via `originKey()`; 500 `RECOVERY_FAILED` (consumed=false) on any unexpected error; `revoke_others` option |
| `s2/supabase/functions/_shared/common.ts` | `authUser` additionally requires a live session id (finding S21-1); `originKey()`; `resolveAccount()` returns null for a revoked device |
| `s2/supabase/functions/fulfill-purchase/index.ts` | 403 `DEVICE_REVOKED` when the device was revoked |
| `s2/supabase/functions/register-device/index.ts` | NEW: server-enforced sign-up gate prototype (admin-API user creation) |
| `s2/supabase/functions/probe-headers/index.ts` | NEW: echoes gateway-forwarded headers (probe; never deploy) |
| `s2/supabase/config.toml` | `[functions.register-device]`, `[functions.probe-headers]` `verify_jwt = false` |
| `s2/tests/test_s21_{recovery,links,sessions,ratelimits,jwt,zz_lockdown}.py`, `lib21.py` | NEW: **54** tests |
| `s2/tests/conftest.py` | lockdown-aware stack probe; module-scoped real-query readiness gate (see §9) |
| `s2/tests/test_recovery_http.py` | **two existing tests deliberately changed** (see §3.3) — strengthened, none removed |
| `s2/tools/{cold_start_probe.py,lockdown_phase.sh,run_matrix.sh}`, `../env.sh` | NEW tooling |
| `reports/s21_*` | junit, logs, cold-start JSON; `reports/s2_metrics.json` gained the S2.1 measurements |

## 3. Critical fix — atomic recovery-code redemption

### 3.1 Design (`app.redeem_and_link`, one PL/pgSQL call = one transaction)
1. Caller authenticated by the Edge Function (verified token **and** live session; `p_uid` can only come from the verified token — body fields naming a uid/account are ignored, tested).
2. Per-origin advisory lock, then three rate limits (origin, global, per-auth-user) counted from persisted failures.
3. Format check; code looked up **without** a lock to learn the source account.
4. Lock **source and destination wallets in ascending account-id order**, then the code row `FOR UPDATE`, then re-validate (redeemed / revoked / expired). Same order as `create_recovery_code` (wallet → code), so issue ‖ redeem and crossing redemptions cannot deadlock.
5. Destination eligibility, all **before** anything is consumed: wallet exists; device not already linked (`ALREADY_LINKED` / `AUTH_USER_ALREADY_LINKED`); not the source account itself; **no** ledger row, store purchase, reward claim, non-zero balance/debt, and no other device linked to it (`ACCOUNT_NOT_EMPTY`); per-account daily cap.
6. Consume + rotate + link + retire the destination's own codes + optional `revoke_others` + success attempt row — one commit.

Expected rejections **return** `{ok:false, error, consumed:false}` (so rate-limit rows persist and the caller gets a precise result); an unexpected failure **raises**, rolling back code, rotation, link and attempt row together. Codes now carry `expires_at` (default 365 days; expired ⇒ the same uniform `INVALID_CODE`).

### 3.2 Mandatory tests (all pass, `test_s21_recovery.py`, 20 tests)
Eligible empty account · destination with gems · destination with only spent history (balance 0, ledger > 0) · destination with a purchase · destination that other devices already share · invalid/malformed/unknown · expired (then un-expired: not burnt) · replay · 8-way same code ×3 rounds (exactly one 200, one link, ledger consistent) · same code twice from one device · two different codes onto one device (loser's code stays valid and then works elsewhere) · 8 crossing-redemption rounds (no 500, never both directions) · issue ‖ redeem race · **link insert failure** · **rotation insert failure** · **backend killed mid-transaction** (`pg_terminate_backend` while a sleeping trigger holds the transaction open) — each leaves code unconsumed, no link, no rotation, no success row, and the *same* code works afterwards · repeated recovery after a database restart (consumed code stays dead) · cross-account takeover attempts (guessing uids/account ids as codes, spoofed `uid`/`account_id`/`p_uid` body fields, re-pointing a linked device) · privileged functions unreachable by clients · links cannot be updated/deleted/truncated by `gem_edge`, `spike_service`, `spike_client` (permission denied) or even the owner (guard trigger).

### 3.3 Existing tests that changed (disclosed)
* `test_wrong_and_malformed_codes_return_uniform_error`: body now includes `"consumed": false` (the old equality assertion failed on the extra key).
* `test_redeem_refuses_to_orphan_a_device_with_gems`: it asserted the F6 hazard (`consumed: true`). It now asserts the fix (`consumed: false`, same code then works on an empty device). The metric `redeem_on_nonempty_device_consumes_code` is now recorded `false`.

## 4. Account-link security (item 4)
Results (`test_s21_links.py`, 7 tests): one auth identity → one account (PK), many devices → one wallet allowed; links must reference a real account (FK) and cannot be self links (check); links are immutable (guard trigger) and removable only by the auth-user-deletion trigger; wallet creation is idempotent (40 concurrent sign-ups → 40 accounts/wallets; 20 concurrent `create_account` for one id → 1 row; zero `auth.users` rows without an account); deleting a linked device removes only its link; deleting the *root* device while another is linked keeps the wallet for the survivor, who can still issue codes; deleting the last device retires its recovery code but retains the money records; a deleted user's token is refused; ownership after recovery (spends and purchases hit the shared account, the recovering device's own empty wallet stays at 0).
**Device revocation** (new, optional): `redeem` with `revoke_others=true` marks every previously known device of the account revoked; they lose spend/claim/issue/purchase (403 `DEVICE_REVOKED`) and read `null`. Default recovery keeps both devices working (multi-device). Whether to default to revoke is an **owner decision** (lost-device vs shared-family-tablet).
Future Play Games / Sign in with Apple: see Security Review §A (design note only, nothing implemented).

## 5. Refresh-token behaviour (item 5) — measured, GoTrue v2.197.0, rotation on, reuse interval 10 s

| Probe | Observed |
|---|---|
| Reuse of the **parent** (R0) of the active token at +0 s | 200, returns the **existing active child** R1 (no new token) |
| Same, at +12 s (beyond the 10 s interval) | 200, again returns the active child R1 |
| Child R1 usable after those reuses | yes (rotated to R2) |
| Reuse of a **grandparent** R0 (two generations behind) at +23 s | **400**; the active R2 **still works** (session not terminated) |
| 8 concurrent refreshes of one token | 8× 200, **one** distinct refresh token (idempotent) |
| After logout | refresh token → 400/401 |

Interpretation, distinguishing the four classes the task asks for:
* **Documented** (Supabase Auth docs, fetched today): tokens are single-use; parent-of-active reuse returns the active token (no time limit stated); reuse otherwise terminates the whole session unless disabled in settings.
* **Configured**: rotation enabled, `refresh_token_reuse_interval = 10`.
* **Observed locally**: the parent exception matches the docs and is **not** time-limited (so the S2 finding F1, "accepted again after 35 s", was the documented parent exception, not a missing reuse check). The grandparent case is rejected but **did not terminate the session** — this *differs* from the documented behaviour; cause unknown (version, a local setting, or doc drift).
* **Hosted: UNVERIFIED.**
Consequence: do **not** rely on family revocation as theft detection; treat an anonymous refresh token as a long-lived bearer secret for the account. Supported mitigations: recovery with `revoke_others`, short JWT expiry for the read path, session-validity checks for mutations (§6). No Auth internals were modified.
A recovered account does **not** invalidate old sessions by default (both devices keep working); `revoke_others` is the explicit opt-in.

## 6. Logout and access-token revocation (item 6)
Cause: PostgREST verifies only signature/expiry (stateless); Supabase documents that blocking a signed-out access token requires checking its `session_id` against `auth.sessions`. The Edge path already asked `/auth/v1/user`.
Fix: `app.assert_session_valid()` — a **local** `auth.sessions` lookup (no HTTP hop) — runs first in `api.spend_gems` and `api.claim_level_reward`; a token **without** `session_id` is refused (this also blocks legacy-secret forgeries, §8). It is skipped only when `request.jwt.claims` is unset, i.e. a direct SQL connection (the S1 harness), which a PostgREST client cannot produce.
Tests (`test_s21_sessions.py`): after global **and** local logout, spend and claim fail with `SESSION_REVOKED`, `recovery issue` and `fulfill-purchase` fail 401, the refresh token is dead, and no ledger/claim row was written; a refreshed session keeps one `session_id` and both access tokens die together; cross-account tokens cannot act on another wallet.
**Residual (documented):** plain reads (`get_wallet`, RLS `select`) are still served until the JWT expires (≤ 3600 s; recorded `post_logout_read_still_served_until_jwt_expiry = true`). A wallet *balance* leaking to a logged-out token is the accepted trade-off; shorten `jwt_expiry` if unacceptable. Real 3600 s expiry was not waited out (forged-expired tokens are rejected, tested).
Latency (25 samples, local): `get_wallet` p50 44.0 ms · `claim_level_reward` replay with session check p50 47.9 ms (≈ +4 ms) · Edge call with its `/auth/v1/user` hop p50 73.3 ms. Availability: the session check adds a read of `auth.sessions` to each mutation; the Edge path still depends on Auth being up.

## 7. Sign-up rate limiting (item 7)
**Root cause of F3 found.** GoTrue's per-IP anonymous throttle (30/h) is keyed by the header named in `GOTRUE_RATE_LIMIT_HEADER`; the local CLI stack leaves it **unset**, so nothing is limited (`anonymous_users = 30` in `config.toml` is inert). On a second GoTrue v2.197.0 container with `GOTRUE_RATE_LIMIT_HEADER=X-Forwarded-For`: 40 sign-ups with one header value → **30× 200, 10× 429**; 40 distinct forged header values → **40× 200**; no header → 40× 200. So the throttle works but is only as trustworthy as the header the gateway sets. Supabase's docs describe an `Sb-Forwarded-For` mechanism (secret key required, must be enabled) for server-side callers.
**Independent control prototype** (state in Postgres, enforced by an Edge Function; the only door when Auth's own public sign-up is closed):
* `app.signup_gate(client_key, client_max=10, global_max=300, window=1h)` under one advisory lock → exact under concurrency (40 parallel same-key → exactly 10 allowed; 40 distinct keys vs global 25 → exactly 25), persistent in `gem.signup_attempts`, `retry_after_s` returned, refused attempts do not extend the ban, rows older than a day are purged, fails **closed** (503) if the gate is unreachable.
* `register-device` creates a throwaway password user (`<uuid>@device.invalid`, random password never returned) with the admin API, signs it in and returns the session; `429 {error:"SIGNUP_LIMITED", reason, retry_after_s}` + `Retry-After` when limited. 10 sign-ups OK, the 11th refused despite forged `x-forwarded-for` / `x-real-ip` / `cf-connecting-ip`; 30 concurrent → exactly 10 × 200.
* **Lockdown phase** (`tools/lockdown_phase.sh`, `enable_signup=false`, `enable_anonymous_sign_ins=false`; the `[auth.email]` provider must stay enabled or the password grant fails): direct anonymous **and** email sign-up return 4xx; `register-device` still works and its accounts have wallets and full function. Config restored afterwards.
**Not solved:** a per-origin gate does not stop a distributed farm or one person on several networks; legitimate users behind one carrier IP share a bucket (10/h default; tunable). Real account-farming resistance needs device attestation (Play Integrity / App Attest) — out of scope here and platform-dependent. Value-side limits (reward cap, new-account reward delay) remain the second line and are a design item. Trade-off to decide: the gate trades Auth's *anonymous* users for pseudo-password users (`is_anonymous=false`, no PII). Whether hosted Auth lets the same lockdown be configured per project is **UNVERIFIED**.

## 8. Recovery rate-limit security (item 8) and legacy JWT (item 9)
**Header trust matrix** (Kong 2.8.1, `probe-headers`): `x-real-ip` is overwritten by the gateway; `x-forwarded-for` has the gateway-observed peer **appended** as the **last** hop (earlier hops are client text); `forwarded`, `cf-connecting-ip`, `true-client-ip` pass through untouched. The key therefore uses the **last** XFF hop only. Tested: 7 header variants (none, single, multi-hop, empty, `x-real-ip`, `forwarded`+`cf-*`, IPv6) produce **one** key; the limit holds (5 failures then 429); 20 concurrent wrong guesses → exactly 5×400 and 15×429; per-user limit (10/h) binds when the origin rotates; global limit trips under a 40-origin distributed run (and then refuses even a valid code from a clean origin — **documented DoS trade-off**, the code is never consumed by being refused); per-account daily cap (default 10 successes/24 h) refuses without consuming; with `p_max_fail=30` an owner behind a noisy shared IP succeeds while the default 5 refuses (160-bit codes make the higher ceiling safe; threshold is a parameter). **Hosted proxy chain: UNVERIFIED** — extra trusted hops (CDN) would make "last hop" the proxy for everyone (one shared bucket) and must be re-measured on staging.
**Legacy JWT** (`test_s21_jwt.py`): GoTrue issues ES256 with a `kid`; `/.well-known/jwks.json` exposes only the public EC key; GoTrue `JWT_VALID_METHODS=HS256,RS256,ES256` and PostgREST's `PGRST_JWT_SECRET` JWKS contains the ES256 key **plus a symmetric `oct` key** (the legacy secret) — expected for a CLI stack whose `anon`/`service_role` JWTs are HS256. Findings:
* **S21-1 (new, real, fixed):** GoTrue's `/auth/v1/user` accepted a token forged with the legacy secret that carries **no session**, so the Edge `recovery issue` returned **200** for the forged victim `sub` — an account-takeover primitive for anyone holding the legacy secret. Fix: Edge `authUser` also requires the token's `session_id` to be a live session of that same user (`app.session_is_live`); now 401.
* A forged token can still **read** the victim wallet (RLS + `get_wallet`) locally, but cannot spend or claim (`SESSION_REQUIRED`).
* **Residual (local-only):** secret **and** the victim's live `session_id` together can still mutate (recorded `true`); revocation still bites after logout. A hosted project keeps the legacy secret private; revoking it needs `anon`/`service_role` JWTs disabled first (Supabase signing-keys docs: previously used → revoked; wait ≥ 1 h 15 min for a 1 h expiry; Edge "Verify JWT" must be off and verified in code). **Staging recommendation:** migrate to asymmetric signing keys, disable the legacy `anon`/`service_role` keys, revoke the legacy secret, keep service credentials server-side only, verify in functions with `getClaims`-style JWKS verification, rehearse rotation before launch. Hosted UI/behaviour **UNVERIFIED**.
* `anon`/`service_role` HS256 keys, publishable/secret keys as bearers, wrong-secret, `alg: none` and expired forgeries never reach the wallet (tested).

## 9. Cold-start reliability (item 10)
| Probe | Result |
|---|---|
| Supabase DB container restart ×5, 50-connection barrier immediately after | 0 failures; first `select 1` 0.21–0.24 s; 50 connections in 0.09 s |
| Portable PostgreSQL 16.9 (the S1 target) restart ×8, same barrier | 0 failures; first `select 1` 0.08–0.09 s; **50 connections take 3.4 s even warm** (≈ 70 ms each: Windows spawns a process per connection) |
| Same, with 64 CPU-bound processes on 32 cores | 0 failures but max single connect **8.2 s** vs the S1 harness `connect_timeout=10` |
| `supabase start` (full stack) | ≈ 27–28 s; DB/Auth/PostgREST/Edge all answer immediately after (the CLI waits for health) |
Conclusion: **not reproduced**; the flake is explained, not hidden. It was a Windows-only connection-setup latency (not cold start, not Postgres, not the Docker VM) that a busy machine can stretch past the harness's 10 s `connect_timeout`, which `run_parallel` turns into `BrokenBarrierError`. The concurrency tests were **not** weakened. Recommended (not applied, S1 harness untouched): raise that `connect_timeout` for the Windows PG16 target or pre-open the 50 connections before the barrier.
**New real finding:** after a DB restart PostgREST answered `GET /rest/v1/` before its pool had reconnected, so the first real query returned `PGRST001 no connection to the server` (hit once, in the first full S2.1 run). The harness now has explicit readiness phases (db → auth → rest → edge → **real query**), bounded at 60–180 s, instead of sleeps. Production clients must retry PGRST001/5xx with backoff (the fulfilment path already converges under retry, §S2 resilience).

## 10. Full test matrix
| Suite | Baseline | Now: total | Passed | Failed | Skipped | Time |
|---|---|---|---|---|---|---|
| S2 HTTP + S2.1 (`s2/tests`, real Supabase stack) | 98 | 152 (98 existing + 54 new) | **150** | 0 | 2 (lockdown-only tests) | 169 s |
| S2.1 lockdown phase (`tools/lockdown_phase.sh`, the 2 skipped tests, run with sign-up closed) | - | 2 | **2** | 0 | 0 | <1 s |
| S1 suite on Supabase PostgreSQL 17 (`SPIKE_TARGET=supabase`, after `supabase db reset`) | 202 | 202 | **202** | 0 | 0 | 57 s |
| S1 suite on the original PostgreSQL 16.9 | 202 | 202 | **202** | 0 | 0 | 339 s |
| **Total** | **502** | **558 collected** | **556** | **0** | **2 (run separately: passed)** | |

* Assertions are not counted by pytest; counts are test functions (parametrized cases counted as pytest counts them). Security failures: **0**. Errors: 0. Known flaky tests: none observed in the final matrix; the one flake seen earlier in S2.1 development (PGRST001 after a DB restart) is gated, and the S1 `BrokenBarrierError` flake did not reproduce (hardening report �9).
* Concurrency results: 8-way same-code �3, crossing �8, 20-way wrong guesses, 40-way sign-up gate, 30-way `register-device`, 40 concurrent sign-ups � all exact.
* Honest sequencing notes: a first S2.1 run failed one test (PGRST001 after the preceding module restarted the DB), a second exposed a test-data collision (fixed hash reused across runs), and the first S1-on-Supabase run failed `test_client_rpc_without_identity_is_rejected` because the new session check raised `UNAUTHENTICATED` with errcode 28000 instead of the S1 contract's P0001 � fixed in the migration (not by editing the S1 test) and the whole matrix re-run from clean resets. The lockdown phase was executed before that one-line errcode change; it does not touch that path.
* Not run: Godot production and internal-QA suites (no game code changed).

## 11. Remaining risks
See the Security Review §B (open risks and owners) — headline items: hosted proxy/header behaviour, hosted rate-limit/key configuration, anonymous farming without attestation, read-after-logout window, grandparent refresh behaviour, deprecated `app.redeem_recovery_code` still present for S1 compatibility (drop it in M2C), account-recovery UX for children, deletion/retention policy.

## 12. Decisions needing approval
Listed in `GEM_SHOP_M2C_S2_1_DECISION_GATE.md` §3 and `DECISIONS.md` D147.
