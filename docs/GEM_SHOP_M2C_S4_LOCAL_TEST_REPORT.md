# Gem Shop — M2C-S4 local test report (2026-10-14)

Local Supabase CLI 2.120.0 stack (Docker Desktop 4.95.0), synthetic data, `127.0.0.1` only. Raw artefacts: `experiments/gem_backend_spike/reports/s4_*` (junit xml + logs + `s4_metrics.json`).
**Local passing is not hosted evidence.** Nothing here was run against a hosted project.

## 1. Original baseline (re-run unchanged against the untouched `s2` stack) — 556 / 556
| Suite | Result | Artefact |
|---|---|---|
| S2 + S2.1 HTTP/Edge (real Supabase stack) | **150 passed**, 2 skipped (lockdown-phase-only) | `s4_baseline_s2.{log,xml}` |
| Lockdown phase (the 2 skipped; public sign-up + anonymous closed, via the unchanged `tools/lockdown_phase.sh`) | **2 passed**, `config.toml` restored byte-identical (diffed) | `s4_baseline_lockdown.log` |
| S1 spike suite on **Supabase PostgreSQL 17** | **202 passed** | `s4_baseline_s1_supabase.{log,xml}` |
| S1 spike suite on the original **PostgreSQL 16.9** | **202 passed** | `s4_baseline_s1_pg16.{log,xml}` |
| **Total** | **556 passed, 0 failed, 0 skipped** | matches the S2.1 figure |
Each baseline stage began with `supabase db reset` on `s2` (that suite's own convention; its data is test-generated and synthetic). The S2.1 report files (`s21_*`) and `s2_metrics.json` were not overwritten (backed up before the run). `s2/` source is unchanged. No S1/S2/S2.1 test was edited or deleted.

## 2. New S4 candidate suite — 101 / 101 on a clean database
Run: `supabase db reset` → `provision_local.py` → `functions serve` → `pytest tests` → **101 passed in 72 s** (`s4_candidate.{log,xml}`). Also green on repeated runs without reset (after fixing test-data collisions found along the way: fixed refund event ids, fixed code hashes, a global-count assertion, one comment-matching scan — all test bugs, no product bug).
| File | Tests | Covers |
|---|---|---|
| `test_s4_package.py` | 17 | function allow-list, no echo/diagnostic endpoint, no legacy keys, secret key read only by `register-device`, no passwords/roles/emulation/table grants in migrations, no raw-IP column, no secret material, config closes sign-up and exposes only `api`, **catalog audits**: search_path pinned + ownership, exact EXECUTE sets (anon/service_role none; authenticated 3; gem_edge 11; PUBLIC none), zero table privileges for all API/Edge roles, RLS on all 15 tables & no policies, `gem_edge` role attributes, `gem_edge` denied on tables/auth/set role/operator functions, trigger presence, diagnostic template outside the package |
| `test_s4_auth.py` | 17 | JWT config facts, forged HS256 (no/random/real session), Edge immunity to HS256, `alg:none`, foreign ES256 (+real `kid`), wrong audience, tampered `sub`, anon/secret key as bearer, expiry, logout, deleted session, cross-account, privileged RPC & table unreachable (REST, GraphQL), publishable key alone, input hygiene, refresh-after-logout |
| `test_s4_signup.py` | 12 | 13 direct Auth entry points closed + 0 users created, `/recover`, admin endpoints, `register-device` output/inputs, rejected requests don't consume limits, 30-way forged-header concurrency (exactly 10), no window extension, replays, install-id weakness, fail-closed, global limit, gate atomicity (25 of 40) |
| `test_s4_recovery.py` | 22 | both flows end to end (see Recovery doc), atomicity (3 rollback injections), killed-backend interruption, takeover attempts, purpose binding, consent, issue rules |
| `test_s4_ratelimit.py` | 11 | HMAC reproduction, no raw IP, origin audit, brute-force exactness (5/15), no-extension + window expiry, uid/global dims, success cap, issue/purchase limits, fail-closed, `rl_hit` concurrency |
| `test_s4_retention.py` | 6 | cleanup precision, idempotence, boundedness, credentials retention, policy constraint, no API/Edge access, ancient financial rows survive |
| `test_s4_economy.py` | 10 | fulfilment & replay, 20-way identical receipt, cross-account token, tamper matrix, earned-first spend + concurrency, reward validation + cap, refund policies, append-only ledger, link immutability, concurrent wallet provisioning |
| `test_s4_resilience.py` | 3 | mid-purchase kill (no partial credit, retry credits once), DB container restart (recovered in **1.7 s** locally, state intact), terminated Edge connections replaced |
| `test_s4_zz_rehearsal.py` | 3 | rollback → reapply → re-provision → purchase/spend smoke; double-apply fails cleanly; grants audit after reapply |

## 3. Original tests vs the new architecture — nothing silently dropped
The S2/S2.1 tests exercise `api.current_account`, `app.redeem_and_link`, `probe-headers`, `register-device` with the legacy key, and the emulated roles; those objects **do not exist in S4 by design**, so those tests cannot run against it. They were **not edited or deleted**: they continue to run against the untouched `s2` stack (556 above). Their coverage is re-expressed as separate S4 candidate tests (recovery atomicity/concurrency/rollback, forged JWTs, session revocation, sign-up gate, purchase idempotency, wallet consistency). S1-level money-core semantics (the purchase/spend/refund SQL bodies) are unchanged text; the S4 economy tests re-prove them on the new privilege model but are **not** a full port of the 202 S1 tests (those remain on `s2`).

## 4. Skipped / not run / requires hosted infrastructure
* **Not run (hosted only):** S3-SU-1..6 (hosted sign-up bypass), S3-JWT-1..7 (legacy-key disable, rotation, revoke), S3-RL header measurements, pooler/transaction-mode lock behaviour, hosted Auth rate limits, Data API/GraphQL exposure settings, hosted backup/PITR restore (Free has none), log retention, project pause/resume, secret-key acceptance by the hosted admin API, concurrency through the hosted gateway, real Google/Apple verification, device purchases.
* **Skipped:** none in S4. Baseline: the 2 lockdown tests are skipped in the normal S2 run by design and were executed in their own phase (above).
* **Not covered locally on purpose:** load/soak, WAF/DDoS, real-store latency, iOS consumable flow (BLOCKED), UI.

## 5. Security regressions
**None found vs S2.1** — and two S2.1 residuals were closed: (a) forged/logged-out tokens could read a wallet (`get_wallet` now checks the session), (b) the Edge accepted legacy-secret tokens that carried a session via `/auth/v1/user` (now JWKS ES256/RS256 only).
Open/unchanged: **R1** (PostgREST accepts legacy HS256 locally when the forger also knows a victim's live `session_id`; hosted legacy-key disable required), no attestation (account farming bounded not prevented), shared-NAT buckets.
Test-harness issues found and fixed (not product bugs): host name for the Edge→DB URL (`db`, not the container name; the 503 fail-closed path behaved correctly), a scan that matched comments, shared fixed test data.

## 6. Performance observations (local, indicative only)
Full S4 suite 72 s for 101 tests; slowest single tests 2–4 s (catalog loop, 60-way concurrency). 60 concurrent `rl_hit` + 40-way gate + 30-way `register-device` + 8-way redemption + 20-way brute force: no deadlock, no errors, exact admission counts. DB container restart → service answering real queries in 0.9 s (wait) / 1.7 s total. JWKS verification removes one HTTP hop per Edge call (no timing claim made: unmeasured). No hosted/pooler timing exists.

## 7. Reproduce
`s4/README.md` (stop `s2` first — same ports). Rehearsal file runs last and re-creates the schema (earlier test users lose their wallets by design).
