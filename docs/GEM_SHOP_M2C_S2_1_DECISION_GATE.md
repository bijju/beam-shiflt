# Gem Shop â€” M2C-S2.1 Decision Gate (2026-10-14)

D143â€“D146 remain **proposals**. This gate records *hardening findings*, not owner approvals. A local run does not prove hosted
Supabase behaviour and does not authorize staging, production billing, a refund policy or a recovery UX.

## 1. Verdict: **CONDITIONAL GO** to a *separately approved, staging-only* M2C foundation. iOS gem purchases: **BLOCKED** (unchanged). Production billing: **NOT authorized**.

The S2 blockers are resolved or reduced to hosted-configuration items: recovery is atomic and never burns a code on a refused
destination; the account-link model has enforced invariants; a real takeover primitive found during this pass (S21-1) is closed; privileged
operations enforce a live session; sign-up and recovery limits have independent, tested controls. What remains cannot be answered
locally (hosted proxy/header chain, hosted key and rate-limit configuration, device attestation, real store behaviour).

## 2. Exit criteria

| # | Criterion | Class | Evidence / condition |
|---|---|---|---|
| 1 | Recovery redemption is atomic | **PASS** (local) | `app.redeem_and_link`: eligibility, consume, rotate, link in one transaction; link-failure, rotation-failure and killed-backend tests leave zero partial state |
| 2 | Failed recovery does not burn valid codes | **PASS** | non-empty / purchased / spent-history / shared-root / expired / already-linked / rate-limited all return `consumed:false`; the same code then works on an eligible device |
| 3 | Concurrent redemption cannot duplicate recovery | **PASS** | 8-way Ã—3 rounds, same-device Ã—4, two codes â†’ one device, 8 crossing rounds: exactly one link each, no deadlock, ledger consistent |
| 4 | Account-link ownership is secure | **PASS** (local); provider linking **UNVERIFIED** | PK/FK/no-self-link, immutable (guard trigger + no write grants), only the verified token's uid can be linked, deletion handling tested. Play Games/Apple linking is a design note only |
| 5 | Wallet creation is idempotent | **PASS** | 40 concurrent sign-ups; 20 concurrent `create_account` for one id; no auth user without an account |
| 6 | Refresh-token behaviour documented and tested | **CONDITIONAL** | measured and documented against Supabase's docs; grandparent reuse does not end the session (differs from docs); hosted **UNVERIFIED** |
| 7 | Sensitive operations enforce session validity | **PASS** for mutations, recovery issue/redeem and purchases; reads **CONDITIONAL** | local `auth.sessions` check; logged-out token cannot spend/claim/issue/purchase; reads served until JWT expiry (accepted residual R3) |
| 8 | Anonymous sign-up limits have a tested mitigation | **CONDITIONAL** | root cause of the inert limit found; `register-device` gate exact under concurrency and ignores forged headers; lockdown phase proves it is the only door. No attestation â‡’ distributed farming not stopped; hosted lockdown/header forwarding **UNVERIFIED** |
| 9 | Recovery rate limits resist header spoofing | **PASS** (local); hosted **UNVERIFIED** | one key across 7 forged-header variants; exact under 20 concurrent guesses; per-user, global and per-account caps tested. Shared-IP lockout is a documented, parameterised trade-off |
| 10 | Legacy JWT exposure understood | **CONDITIONAL** | forgery reads but cannot mutate without a live session id; Edge hole S21-1 fixed; staging must migrate to asymmetric keys and revoke the legacy secret (steps in the hardening report Â§8) |
| 11 | Cold-start reliability characterised | **PASS** | not reproducible in 13 cold restarts + a CPU-contention run; mechanism (Windows connection setup 3.4 s/50, 8.2 s under load vs 10 s timeout) documented; PostgREST post-restart lag found and gated |
| 12 | All critical security tests pass | **PASS** | 556 passed, 2 skipped-and-run-separately (passed), 0 failed, 0 security failures; every Security Review finding has a reproducing test |
| 13 | No fulfilment guarantee regressed | **PASS** | 202+202 S1 tests and the 26 Edge-purchase, 11 economy and 6 resilience S2 tests unchanged and green; atomic fulfilment, replay, race and crash guarantees held |

Classification key: PASS = demonstrated locally; CONDITIONAL = demonstrated with a stated open condition; BLOCKED = cannot proceed;
UNVERIFIED = not testable here.

## 3. Decisions requiring owner approval (none is assumed)
1. Approve (or not) a **staging-only** Supabase project for M2C; D143 (Supabase vs alternative) and the wallet-only exception to "no cloud/sync" stay open.
2. **Sign-up model:** keep Auth anonymous sign-ins (rate limit depends on the hosted header setup) vs the `register-device` gate (pseudo-password users, no PII) vs add device attestation first.
3. **Recovery default:** multi-device (both devices keep working) vs `revoke_others` by default; code lifetime (365 days prototype); who may see/issue a code for a child account.
4. **Read-after-logout window:** accept â‰¤ `jwt_expiry` for reads, or shorten the expiry / gate reads too.
5. **Rate-limit thresholds:** origin 5 vs a higher shared-IP-friendly value (30 shown safe for 160-bit codes), global 200/h, per-user 10/h, per-account 10/day, sign-up 10/h per origin + 300/h global.
6. **Legacy JWT secret:** require asymmetric signing keys + revocation of the legacy secret before any staging traffic.
7. Drop the deprecated `app.redeem_recovery_code`; make `app.redeem_and_link` the only recovery entry point.
8. Unchanged open items: refund policy, catalog, migration of existing local gems, privacy policy / `PRIVACY_AUDIT.md` / Data safety / App Privacy / Families review, deletion & retention.

## 4. Test matrix
| Suite | Baseline | Now: total | Passed | Failed | Skipped | Time |
|---|---|---|---|---|---|---|
| S2 HTTP + S2.1 (`s2/tests`, real Supabase stack) | 98 | 152 (98 existing + 54 new) | **150** | 0 | 2 (lockdown-only tests) | 169 s |
| S2.1 lockdown phase (`tools/lockdown_phase.sh`, the 2 skipped tests, run with sign-up closed) | - | 2 | **2** | 0 | 0 | <1 s |
| S1 suite on Supabase PostgreSQL 17 (`SPIKE_TARGET=supabase`, after `supabase db reset`) | 202 | 202 | **202** | 0 | 0 | 57 s |
| S1 suite on the original PostgreSQL 16.9 | 202 | 202 | **202** | 0 | 0 | 339 s |
| **Total** | **502** | **558 collected** | **556** | **0** | **2 (run separately: passed)** | |

* Assertions are not counted by pytest; counts are test functions (parametrized cases counted as pytest counts them). Security failures: **0**. Errors: 0. Known flaky tests: none observed in the final matrix; the one flake seen earlier in S2.1 development (PGRST001 after a DB restart) is gated, and the S1 `BrokenBarrierError` flake did not reproduce (hardening report §9).
* Concurrency results: 8-way same-code ×3, crossing ×8, 20-way wrong guesses, 40-way sign-up gate, 30-way `register-device`, 40 concurrent sign-ups — all exact.
* Honest sequencing notes: a first S2.1 run failed one test (PGRST001 after the preceding module restarted the DB), a second exposed a test-data collision (fixed hash reused across runs), and the first S1-on-Supabase run failed `test_client_rpc_without_identity_is_rejected` because the new session check raised `UNAUTHENTICATED` with errcode 28000 instead of the S1 contract's P0001 — fixed in the migration (not by editing the S1 test) and the whole matrix re-run from clean resets. The lockdown phase was executed before that one-line errcode change; it does not touch that path.
* Not run: Godot production and internal-QA suites (no game code changed).

## 5. Not done / out of scope (kept)
No hosted deployment, no real store API, no billing, no game or Godot purchase-system change, no StoreKit plugin change, no Firebase, no ads/IAP change, no privacy-policy publication, no builds, no commit/push, no CI, no version change. Godot production and internal-QA suites were **not run** (no game code changed).

**STOP:** wait for explicit approval before creating hosted staging infrastructure or starting production backend implementation.
