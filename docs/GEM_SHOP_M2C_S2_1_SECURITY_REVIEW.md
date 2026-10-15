# Gem Shop — M2C-S2.1 security review (2026-10-14)

Local Supabase only; every statement below is **LOCAL** unless marked. "Hosted" behaviour is UNVERIFIED throughout.
Reproduction assumes: `cd experiments/gem_backend_spike/s2`, stack started (`supabase start`, `supabase functions serve --env-file supabase/functions/.env`),
Python venv `../.venv`, and helper names from `tests/lib.py` / `tests/lib21.py`. Every finding names the test that encodes the reproduction;
run one with `../.venv/Scripts/python.exe -m pytest -q tests/<file>::<test>`.

## A. Findings

| ID | Sev | Finding | Status | Reproduce |
|---|---|---|---|---|
| F6 (S2) | High (UX/trust) | A recovery code was consumed *before* the empty-destination check | **FIXED** (`app.redeem_and_link`) | `test_s21_recovery.py::test_destination_with_gems_is_rejected_and_code_survives` — redeem on a device that earned gems: before = `consumed:true`, now `consumed:false` and the same code still works on an empty device |
| **S21-1** | **High** | Edge `authUser` trusted `/auth/v1/user`, which accepts a token forged with the legacy shared secret **without a session** → `recovery issue` returned 200 for a forged victim `sub` (recovery-code issuance ⇒ takeover) | **FIXED** (token must carry a live `session_id` of the same user) | `test_s21_jwt.py::test_legacy_secret_forgery_reads_but_can_no_longer_mutate`: `forge_hs256({"sub": victim, "role":"authenticated", ...})` → `fn("recovery", {"action":"issue"}, token=forged)`: before 200, now 401 |
| S21-2 | Med | Logged-out access tokens kept working for mutations at PostgREST until expiry (S2 F2) | **FIXED for mutations**; reads remain (residual R3) | `test_s21_sessions.py::test_logout_revokes_mutations_immediately_and_reads_only_until_expiry` |
| S21-3 | Med | Legacy-secret forgery can still **read** a wallet and, with the victim's live `session_id`, mutate (local; the secret is public here) | **OPEN – hosted config** (revoke legacy secret) | `test_s21_jwt.py::test_residual_forgery_needs_secret_AND_the_victims_live_session_id` |
| S21-4 | Med | Anonymous sign-up farming: Auth's per-IP limit is inert unless `GOTRUE_RATE_LIMIT_HEADER` is set, and is only as strong as the gateway header | **CONDITIONAL** (gate prototype tested; attestation absent) | second GoTrue container, see §C; `test_s21_ratelimits.py::test_register_device_*` |
| S21-5 | Low | Refresh tokens: parent reuse returns the active token with no time limit (documented); grandparent reuse is rejected but does **not** end the session (differs from docs) | **OPEN – measure on staging** | `test_s21_sessions.py::test_refresh_token_reuse_matrix_is_measured_not_assumed` (writes `refresh_matrix` to `reports/s2_metrics.json`) |
| S21-6 | Low | Per-origin recovery limit can lock out a legitimate owner behind a shared IP; the global limit can be tripped by a distributed attacker (DoS, never a takeover) | **ACCEPTED/DOCUMENTED**, thresholds are parameters | `test_s21_ratelimits.py::test_legitimate_users_behind_one_ip…`, `…global_limit_trips…` |
| S21-7 | Low | After a DB restart PostgREST answers `/rest/v1/` before its pool reconnects (`PGRST001`) | **MITIGATED in harness**; clients must retry | run any module right after `docker restart supabase_db_s2` without the readiness gate |
| S21-8 | Info | `app.redeem_recovery_code` (S1, non-atomic w.r.t. linking) is still in the schema for the S1 suite and is executable by `service_role` | **OPEN** – drop in M2C; nothing in the Edge code calls it | `grep -rn redeem_recovery_code s2/supabase/functions` (no hit) |

Design hazards found and **prevented by construction** (not observed as failures): issue ‖ redeem lock-order inversion (wallet→code on both paths), crossing redemptions (wallets locked in ascending id), concurrent attempts overshooting a count-based limit (per-origin advisory lock — the unlocked version was never measured), a code that survives its owner's account deletion (revoked when the last device goes).

## B. Remaining risks (owner / next step)
| # | Risk | Where decided |
|---|---|---|
| R1 | Hosted proxy/CDN chain: which header is the true client? A wrong "last hop" puts everyone in one bucket | staging measurement with `probe-headers`-style function |
| R2 | Hosted Auth: can public sign-up be closed while admin creation works? Is rate-limit header forwarding available? Signing-key configuration | staging |
| R3 | Reads served to a logged-out token for ≤ `jwt_expiry` | owner: accept or shorten expiry |
| R4 | No device attestation ⇒ cannot bind a free account to a real device | design (Play Integrity / App Attest) |
| R5 | Recovery code is a 160-bit bearer secret typed/pasted by a child: UX, parental, privacy and Families review | owner + legal |
| R6 | Pseudo-password users from `register-device` change the "anonymous" data-model statement in privacy docs | owner + legal |
| R7 | Refund policy, retention/deletion of retained wallets after auth-user deletion, backup/PITR | owner |
| R8 | The synthetic receipt is not a store format; real Google/Apple binding fields untested; iOS consumables BLOCKED | unchanged from D144 |

## C. How to reproduce the investigations that are not plain tests
* **Header matrix:** `curl -X POST http://127.0.0.1:54321/functions/v1/probe-headers -H "apikey: <publishable>" -H "x-forwarded-for: 1.2.3.4, 5.6.7.8" -H "x-real-ip: 9.9.9.9" -H "forwarded: for=8.8.8.8"` → `x-forwarded-for` ends with the gateway peer (`172.18.0.1`), `x-real-ip` is overwritten, `forwarded` is echoed unchanged.
* **Sign-up throttle root cause:** `docker inspect supabase_auth_s2` → no `GOTRUE_RATE_LIMIT_HEADER`. Copy its environment (plus `API_EXTERNAL_URL`) into a file, add `GOTRUE_RATE_LIMIT_HEADER=X-Forwarded-For`, `docker run -d --name s21_gotrue_ratelimit --network supabase_network_s2 -p 127.0.0.1:9998:9999 --env-file <file> public.ecr.aws/supabase/gotrue:v2.197.0 auth`, then POST `{}` 40× to `http://127.0.0.1:9998/signup` with a fixed / varying `X-Forwarded-For`. Remove the container afterwards.
* **Lockdown phase:** `bash tools/lockdown_phase.sh` (stops the stack, sets `enable_signup`/`enable_anonymous_sign_ins` false, starts, runs `S21_LOCKDOWN=1 pytest tests/test_s21_zz_lockdown.py`, restores the config, restarts).
* **Cold start:** `python -I tools/cold_start_probe.py supabase 5` and `… pg16 8`.

## D. Future optional Play Games / Sign in with Apple linking (design note — NOT implemented)
* **Wallet identity is `auth.users.id`** (the `gem.accounts.id` of a never-recovered device) or the account a device was recovered into via `gem.account_links`. Supabase's anonymous-sign-in docs state that converting an anonymous user (`updateUser` / `linkIdentity`) keeps the same `user.id` (from memory, not re-fetched or exercised this session: UNVERIFIED), so a provider-linked device **keeps its wallet account with no schema change**; the trigger-provisioned account kind stays `anonymous` unless a later step records it.
* **Sign in with Apple** is a built-in Supabase provider (ID-token sign-in). **Google Play Games has no built-in Supabase provider**; it would need a server-side auth-code exchange or a custom OIDC bridge — UNVERIFIED and a separate design.
* **Reinstall with the provider:** the new device starts as a fresh anonymous user; signing in with the provider that is already linked to an old user yields a *session for the old user* (same wallet). The fresh anonymous user is empty by construction, so no merge is needed. If the fresh user already has ledger activity, **never auto-merge** — surface a choice (this is the same eligibility rule `redeem_and_link` enforces).
* **Interaction with recovery codes:** a provider-linked user can still issue codes (same wallet). A device reached through `account_links` is *not* a provider identity; linking a provider to such a device must be rejected or must first resolve to the account's root user — decide before building. Revoked devices (`gem.revoked_auth_users`) must never be re-linkable by a provider sign-in alone.
* Provider linking must go through the same rules: one auth identity → one account, links immutable, no merge of two non-empty wallets, privacy policy / Data Safety / App Privacy / Families review in the same change. Child-audience builds must treat provider sign-in as strictly optional (already the project rule for Play Games, `AgeGroup`).
