# Gem Shop — M2C-S2 report: local Supabase stack parity run (2026-10-14)

**Findings only. D143/D144/D145 remain proposals; nothing here is an approval and nothing authorizes production billing.**
Scope kept: local Supabase only, no hosted project/cloud provisioning, no store or billing API, no game change, no APK/AAB/IPA, no commit/push/CI/version change.
Everything lives under `experiments/gem_backend_spike/s2/` (+ small, default-preserving edits to the S1 harness). Setup/deltas/run: `experiments/gem_backend_spike/s2/README.md`.

## 1. Verdict

| Question | Answer |
|---|---|
| Did the S1 design survive a **real** Supabase stack (Postgres 17, GoTrue, PostgREST, Edge Functions)? | **Yes**, with six concrete design deltas (section 5) and four security/ops findings that S1's emulation hid (section 4). |
| Gate condition 1 ("run the same migration + suite on a real local Supabase stack") | **MET** for the local stack. Hosted behaviour is still UNVERIFIED. |
| Overall gate verdict | **Unchanged: CONDITIONAL GO to a staging-only M2C foundation. iOS gem purchases BLOCKED. Production billing NOT authorized.** |

## 2. Installation (steps 1-4)

| Item | Result |
|---|---|
| Machine | Windows 11 Home 10.0.26200, WSL 3.0.3 (Docker needs >= 2.1.5), kernel 6.18.54.1, 32 GB RAM, hypervisor present, `LanmanServer` running/automatic |
| Docker Desktop | **4.95.0** (released 2026-10-12, the current release per Docker's release notes). Downloaded from `desktop.docker.com`; **Authenticode signature VALID, signer Docker Inc**. Docker publishes **no SHA256** for the installer, so the vendor signature is the authenticity evidence (the file's hash is recorded in the session only). Installed `--quiet --accept-license --backend=wsl-2 --user` (per-user, **no admin prompt, no reboot**). Engine 29.8.2, **Linux containers**. |
| Supabase CLI | **2.120.0**, GitHub release asset `supabase_2.120.0_windows_amd64.tar.gz`; **SHA256 matched the release's `checksums.txt`** (`53920013…57ee`). **Deviation, disclosed:** Supabase's docs list **Scoop and npm** as the Windows methods; neither Scoop nor Node was installed, and adding one would be another system change, so I used the official GitHub release binary extracted into the git-ignored `.tools/supabase-cli/`. The checksum comes from the same release page, so it proves integrity, not independent provenance. |
| Footprint | 8 images, 5.2 GB; 8 containers about 1.1 GB RAM idle; volumes 89 MB. Tear-down in `s2/README.md`. |
| Needed admin / reboot? | **No.** Nothing outside the user profile was changed (WSL2 was already enabled). |

## 3. Results (steps 5-6)

| Suite | What | Result |
|---|---|---|
| **S2 HTTP** (`s2/tests`, 98 tests, ~100 s) | Real GoTrue + PostgREST + Kong + Edge Functions + RLS + recovery + resilience | **98 / 98 pass** |
| **S1 SQL suite on real Supabase Postgres 17** (`SPIKE_TARGET=supabase`, 202 tests, ~60 s) | Atomicity, concurrency (50-way x rounds, cross-account races), failure/crash, RLS/grants, refunds, recovery, performance, Apple library | **202 / 202 pass** (re-run after clean reset) |
| S1 original target re-check (plain PG 16.9, 202 tests, ~5.6 min) | Proves the harness edits did not regress S1 | **202 / 202 pass** on the final run. An earlier run had 1 failure (`test_repeated_rounds_of_50_identical_requests…`, `BrokenBarrierError` = 50 connections failed to set up inside the barrier window right after a cold `pg_ctl start` while the Docker VM was busy); it passed 3/3 in isolation and in the final run. **Disclosed as an unreproduced load flake, not a logic failure (no wrong credit occurred).** |

Test composition (S2 HTTP): auth/RLS/REST exposure 42, Edge purchase 26, economy over PostgREST 11, recovery 13, resilience 6.
Raw numbers: `experiments/gem_backend_spike/reports/s2_metrics.json`, `s2_junit.xml`, `s2_sql_parity_junit.xml`.

### What the real stack actually proved
* **Auth**: anonymous sign-in returns a real ES256 JWT (`kid`, `is_anonymous`, 3600 s). A trigger on `auth.users` provisions exactly one zero wallet per user, also under 25 concurrent sign-ups; no `auth.users` row without an account.
* **PostgREST**: tampered signature, `alg: none`, valid header with swapped `sub`, wrong HS256 secret and expired token are all rejected (401). `gem`, `app`, `emu_auth`, `auth`, `storage` are **not exposed** to anon, user or the secret key (15 combinations); the OpenAPI root lists no gem object; `app.*` is not callable through REST; extra parameters (`p_cost`, `p_account`) are rejected, so the client cannot choose a price or an account.
* **RLS/grants (gate item R2, resolved for local)**: Supabase's default privileges only touch schema `public`, so nothing leaked into `gem`/`app`. The real `service_role` **has `BYPASSRLS`** (S1's stand-in did not) yet still cannot `UPDATE/INSERT/DELETE/TRUNCATE` any gem table, because it only holds `SELECT` + function `EXECUTE`. `authenticated` reads only its own wallet/ledger/purchase rows (RLS), hash columns excluded by column grants, and cannot execute any `app.*` function. `anon` reaches nothing. Every gem table has RLS enabled; `public` contains no gem objects.
* **Edge Function (Deno) purchase path**: unauthenticated / garbage / publishable-key-only / secret-key-as-user calls are 401; valid receipt credits the **catalog** amount once; replay is idempotent; forged or tampered receipts, wrong account binding, stolen token with a re-bound receipt (409, owner unchanged), client-sent gem amounts (never used; mismatch rejected), product/account substitution, pending/cancelled/refunded states, unknown product, quantity 2 and SQL-injection-shaped input never credit. 30 concurrent identical requests -> exactly one credit; 10 accounts racing one token -> exactly one winner; 20 parallel users each credited once; a client that aborts mid-flight then retries -> one credit. The function connects as `gem_edge` (not superuser, no bypass, no `auth.users` access). No raw purchase token is stored anywhere (checked in 4 tables).
* **Economy over PostgREST**: first-clear reward once even under 20 parallel claims, hourly cap 60, server-side prices (hint 20 / reset 30), idempotent spend replay, 12 parallel spends on 50 gems -> exactly 2 succeed (no overdraw), earned-before-purchased, ledger == wallet after mixed parallel activity.
* **Recovery**: 160-bit codes (30 unique, format verified), only a 64-hex peppered hash stored, single use with rotation, one active code per account, a fresh anonymous user redeems and sees the old balance, spends hit the shared wallet, later purchases credit the recovered account, 8-way concurrent redeem -> one winner, uniform `INVALID_CODE` for wrong/malformed codes, rate limit after 5 failures per origin.
* **Resilience (real containers)**: all three fault types converge to **exactly one credit, ledger == wallet** after client retries.

| Fault under load (12 purchasers) | DB back | Requests that failed during the fault | Total to convergence |
|---|---|---|---|
| terminate Edge DB sessions x6 | n/a | 13 | 4.1 s |
| `docker restart` DB | 1.0 s | 105 | 11.9 s |
| `kill -9` DB then start | 2.0 s | 55 | 12.4 s |

PostgREST usable again 2.2 s after a DB restart; Auth sign-up 0.1 s. A committed purchase survived `kill -9`.
Latency of the whole Edge purchase path (warm, 40 sequential): **p50 70 ms, p95 82 ms, max 102 ms**. Cold start was **not** separately measured.

## 4. Findings that S1's emulation could not show (action needed before M2C)

| # | Finding | Evidence | Implication / recommendation |
|---|---|---|---|
| F1 | **Refresh-token reuse detection did not fire.** A rotated-out refresh token was accepted again at +0 s, +12 s and +35 s, and the newer chain kept working. S1's emulation (family revocation on reuse) does not describe this stack. | `refresh_token_reuse_after_12s_accepted=true`, `refresh_reuse_revokes_descendants=false` (config: rotation on, reuse interval 10 s) | Treat an anonymous refresh token as a long-lived bearer credential for the account. Do not claim theft detection. Re-check on a hosted project (UNVERIFIED there). |
| F2 | **Logout does not revoke the access token at PostgREST.** `get_wallet` still worked after `logout?scope=global` until JWT expiry (<= 1 h). The Edge Function (which asks `/auth/v1/user`) rejects it immediately. | `postgrest_accepts_access_token_after_logout=true`; Edge 401 | Money-moving paths already go through the Edge Function (revocation-aware). Spends/claims via PostgREST inherit the <= 1 h window. Decide whether that is acceptable or route spends through the function. |
| F3 | **Anonymous sign-up throttle was not observed.** Docs/config say 30 per hour per IP; 80 then 40 rapid sign-ups from one origin all succeeded. | `anonymous_signups_allowed_in_40_request_burst=40` | Account-farming / reward-farming protection cannot be assumed. Hosted rate limits + CAPTCHA/attestation must be verified and designed; the reward cap (60/h/account) is per account, not per person. |
| F4 | **Legacy HS256 secret is still trusted locally** (a token signed with the CLI's public demo secret is accepted). Expected locally (the secret is public); it means a hosted project must have its legacy secret kept private or disabled and asymmetric signing keys on. | `legacy_hs256_secret_token_accepted_by_postgrest=true`; wrong secret rejected | Add to the hosted-project checklist. UNVERIFIED hosted. |
| F5 | **Client-controlled `X-Forwarded-For` rotated the recovery rate-limit key** (my first port took the first entry). Fixed: use the last, gateway-appended hop; regression test asserts it. | metric flipped `true -> false` | Which header is trustworthy on hosted Supabase is UNVERIFIED and must be re-checked. Behind shared IPs (CGNAT, school Wi-Fi) the per-origin limit also locks out the real owner (documented DoS trade-off, tested). |
| F6 | **Redeeming on a device that already earned gems burns the code before refusing** (`ACCOUNT_NOT_EMPTY`, `consumed:true`). Wallet unchanged and the owner can issue a new code, but it is a bad UX/support trap. | `redeem_on_nonempty_device_consumes_code=true` | Not fixed in the spike. For M2C do the emptiness check and the link in the same transaction as consuming the code (a single `app.redeem_and_link`). |

Other observations: the sign-up trigger couples gem provisioning to GoTrue's transaction (a bug in it fails sign-up, an availability risk); `sb_publishable_*` keys are not JWTs, so Edge Functions must authenticate users themselves (done via `/auth/v1/user`, one extra hop per call); the Edge runtime logs "Legacy token type detected, attempting HS256 verification" for the publishable key and still returned 401 to every unauthenticated call.

## 5. Design deltas S1 -> Supabase (all in `s2/tools/build_migration.py`)
1. Supabase owns `auth`/`auth.uid()`; S1's emulated copies and `app_owner` are gone (objects owned by `postgres`).
2. **`sub` = `auth.users.id` and cannot be chosen**, so S1's "recovery returns a session for the old account" is impossible. Added `gem.account_links`, `app.resolve_account`, `api.current_account`; all client RPCs and RLS policies resolve identity through them; a fresh install links its new anonymous user on redemption (refused when that user already has ledger activity).
3. Wallet provisioning moved to a trigger on `auth.users`.
4. `revoke from public` extended to schema `gem`.
5. Edge Function connects through a dedicated `gem_edge` login (member of `service_role`).
6. Only schema `api` is added to PostgREST's exposed schemas.

## 6. Still UNVERIFIED (not covered by this run)
Hosted Supabase (default grants, pooler/Supavisor in transaction mode, Vault, rate limits, signing-key config, Edge cold start/timeouts/CPU/memory limits/regions, backups/PITR/failover); real Google Play / Apple APIs and their binding fields; any device or the iOS plugin blocker; upgrading an anonymous user to a linked identity; account deletion/retention; the synthetic receipt format is **my double**, not a store format; Realtime/Storage were running but unused; one-run timings on one machine are indicative, not capacity numbers.

## 7. Open owner decisions (unchanged)
Supabase vs alternative; wallet-only exception to "no cloud/sync"; migration of existing local gems (recommend none); refund policy; catalog; child-audience recovery-code UX; privacy policy, `PRIVACY_AUDIT.md`, Play Data safety, App Privacy and Families/COPPA review in the same change as any server wallet. Plus new: accept or fix F1-F3 (items the owner/engineering must consciously choose), and F6 before any recovery UI.

## 8. Repository changes (uncommitted, nothing outside `experiments/` and docs)
* New: `experiments/gem_backend_spike/s2/` (README, config, generated migration, 2 Edge Functions, 98 tests, builder), `reports/s2_*`.
* Edited, default behaviour preserved (`SPIKE_TARGET` unset = S1 as before): `src/common.py` (+target switch, `pg_dump_data`, `pg_ctl`), `tests/conftest.py`, and four S1 tests made re-runnable/portable (unique ids instead of `shared-id`/`55555`, fault-trigger function dropped in cleanup, no hard-coded DB name).
* Docs: this report, decision-gate addendum, `DECISIONS.md` D146, `CLAUDE.md` one-paragraph rule, `CURRENT_STATUS.md` entry.
* System: Docker Desktop 4.95.0 (per-user) and its `docker-desktop` WSL distro. The stack is currently **running** (`supabase stop` to stop it).
* Not touched: game code, scenes, autoloads, saves, store/ads code, export presets, versions, git history. Godot suites were not re-run (no game code changed).
