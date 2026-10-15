# Gem Shop — M2C-S3 staging acceptance test plan (2026-10-14) — PLAN, NOTHING RUN

**No test in the "HOSTED" column has been executed. Nothing here is reported as passed except rows explicitly marked LOCAL-PASS with their source.**
Class legend: **LOCAL-PASS** = already passed on the local stack (S2/S2.1; 556 passed, 2 lockdown tests passed separately, 0 failed — `GEM_SHOP_M2C_S2_1_HARDENING_REPORT.md` §10). **HOSTED** = needs the approved staging project. **STORE** = needs live store sandboxes (not in staging scope). **DEVICE** = needs a physical phone. **LEGAL** = needs legal approval first.
Local passing is *not* a hosted result; every LOCAL-PASS row still has a HOSTED row because Auth, gateway, pooler and platform limits differ.

| ID | Area | Test | Local | Hosted | Store/Device/Legal |
|---|---|---|---|---|---|
| S3-AU-1 | Hosted Auth | Config matches checklist (sign-up off, anon off/on per model, email provider on, no SMTP, rotation on) by reading settings + probing endpoints | n/a | HOSTED | — |
| S3-AU-2 | Hosted Auth | Refresh matrix (parent, grandparent, concurrent, post-logout) recorded; compare to local | LOCAL-PASS (measured) | HOSTED | — |
| S3-AU-3 | Hosted Auth | Access-token lifetime and read-after-logout window measured | LOCAL-PASS (≤ jwt_expiry) | HOSTED | — |
| S3-SU-1 | Signup bypass | Direct Auth sign-up/OTP/magic-link/token/admin calls with publishable key: all 4xx, zero users created | LOCAL-PASS (lockdown phase, 2 tests) | HOSTED (**gate for the sign-up model**) | — |
| S3-SU-2 | Anonymous registration | `register-device` happy path: wallet exists, session valid, password never returned | LOCAL-PASS | HOSTED | — |
| S3-SU-3 | Registration limiter | 11th call → 429 with `Retry-After`; forged `x-forwarded-for/x-real-ip/forwarded/cf-*` don't help; 30 concurrent → exactly 10 OK | LOCAL-PASS | HOSTED | — |
| S3-SU-4 | Registration | Fail-closed when limiter DB unreachable (503) | LOCAL-PASS | HOSTED | — |
| S3-SU-5 | Registration | Failure after user creation leaves no orphan user (admin delete path) | LOCAL-PASS | HOSTED | — |
| S3-SU-6 | Registration | Secret/admin key works after legacy keys disabled (gap G4) | n/a | HOSTED | — |
| S3-JWT-1 | JWT | Token forged with old legacy secret (HS256) rejected by Auth, PostgREST, Edge, after revocation | LOCAL: accepted for reads (secret public) | HOSTED | — |
| S3-JWT-2 | JWT | `alg:none`, wrong secret, expired, swapped `sub` rejected | LOCAL-PASS | HOSTED | — |
| S3-JWT-3 | JWT | Legacy `anon`/`service_role` keys as bearer for users or wallet reach nothing | LOCAL-PASS | HOSTED | — |
| S3-JWT-4 | JWT | Publishable/secret keys as user bearers rejected | LOCAL-PASS | HOSTED | — |
| S3-JWT-5 | JWT | Token without `session_id` cannot mutate (`SESSION_REQUIRED`) | LOCAL-PASS | HOSTED | — |
| S3-JWT-6 | JWT | JWKS exposes only public keys | LOCAL-PASS | HOSTED | — |
| S3-JWT-7 | JWT | **Forged JWT + arbitrary session id**: (a) random sid, (b) another user's live sid for a different `sub`, (c) victim's real sid (only possible while legacy secret still valid) → (a)(b) always rejected; (c) rejected after revocation | LOCAL-PASS for (a)(b); (c) recorded as residual (true locally) | HOSTED (must be rejected) | — |
| S3-SE-1 | Session revocation | After global and local logout, spend/claim/issue/purchase fail; refresh dead | LOCAL-PASS | HOSTED | — |
| S3-SE-2 | Session | Refreshed session keeps one `session_id`; old access token dies with logout | LOCAL-PASS | HOSTED | — |
| S3-RLS-1..4 | RLS | RLS on all tables; no default grants to anon/authenticated; own-rows-only reads; `app.*` unreachable via REST; extra params rejected | LOCAL-PASS (42 tests) | HOSTED | — |
| S3-DB-1 | Privileged functions | Client cannot insert/update wallet or ledger by REST or any RPC | LOCAL-PASS | HOSTED | — |
| S3-DB-2 | Privileged functions | Client cannot call `fulfill_purchase/apply_refund/create_account/redeem_and_link` | LOCAL-PASS | HOSTED | — |
| S3-DB-3..7 | DB | fixed search_path; 40 concurrent sign-ups → 40 wallets; link immutability; append-only ledger; `gem_edge` limits | LOCAL-PASS | HOSTED | — |
| S3-EF-1..9 | Edge Functions | 401 on missing/garbage/publishable-only bearer; body-size cap; method check; uniform errors; no secret/stack in responses; no `console.log` of bodies; only allow-listed functions deployed (`probe-headers` absent) | LOCAL-PASS for auth/errors; size cap & allow-list new | HOSTED | — |
| S3-EF-10 | Edge | Cold start latency and timeout behaviour of the purchase path (p50/p95/max, first call after idle) | LOCAL: warm p50 70 ms/p95 82 ms; cold NOT measured | HOSTED | — |
| S3-RC-1 | Recovery | `redeem_and_link` eligibility matrix (empty / gems / spent history / purchase / shared / expired / rate-limited) never burns code | LOCAL-PASS (20 tests) | HOSTED | — |
| S3-RC-2 | Recovery | 8-way same-code ×3, crossing ×8, issue‖redeem: exactly one link, no deadlock — **through the pooler** | LOCAL-PASS (direct) | HOSTED | — |
| S3-RC-3 | Recovery | Interruption: `pg_terminate_backend` mid-transaction, then same code works | LOCAL-PASS | HOSTED (restart via dashboard) | — |
| S3-RC-4 | Recovery | `revoke_others` default flow (lost device) revokes old devices; add-device flow preserves | revoke option LOCAL-PASS; separate purposes **not built** | HOSTED after build | — |
| S3-RC-5 | Recovery | Reinstall: fresh `register-device` user redeems onto old wallet | LOCAL-PASS | HOSTED | DEVICE (real reinstall later) |
| S3-RL-1..9 | Rate limiting | Forged headers (single, multi-hop, empty, real-ip, forwarded, cf-*, IPv6); shared-NAT tolerance; distributed sign-up; recovery brute force; concurrent limiter; global trip; persistence across cold starts; refused attempts don't extend ban | LOCAL-PASS (13 tests, Kong behaviour) | HOSTED + header measurement (runbook 10a) | — |
| S3-TX-1 | Transactions | Valid synthetic evidence credits **catalog** amount once | LOCAL-PASS | HOSTED | — |
| S3-TX-2 | Transactions | Unique token-hash; same token from two accounts → owned-by-other (409), owner unchanged | LOCAL-PASS | HOSTED | — |
| S3-TX-3 | Transactions | Apple transaction-id uniqueness (synthetic JWS chain) | LOCAL-PASS (S1 PG) | HOSTED | STORE (real JWS later; iOS BLOCKED) |
| S3-TX-4 | Transactions | Client-sent gem quantity never used; mismatch rejected | LOCAL-PASS | HOSTED | — |
| S3-TX-5 | Concurrency | 30–50 concurrent identical fulfilments → exactly one credit | LOCAL-PASS | HOSTED (pooler) | — |
| S3-TX-6 | Concurrency | 10 accounts racing one token → one winner | LOCAL-PASS | HOSTED | — |
| S3-TX-7 | Wallet locking / earned-first | 12 parallel spends on 50 gems → exactly 2; earned bucket spent before purchased | LOCAL-PASS | HOSTED | — |
| S3-TX-8 | Reconciliation | `wallet_consistency_violations()` empty after mixed parallel activity; every FULFILLED has one credit row | LOCAL-PASS | HOSTED | — |
| S3-TX-9 | Rollback | Injected failure after credit insert / before status update leaves nothing partial | LOCAL-PASS (S1 PG fault triggers) | HOSTED (trigger function in staging only, removed afterwards) | — |
| S3-TX-10 | Interruption | DB restart / connection kill under 12 purchasers → converge to one credit | LOCAL-PASS (105 failed requests, converged 11.9 s) | HOSTED | — |
| S3-TX-11 | Refunds | `apply_refund` appends adjustment rows, never edits; refund of spent gems follows approved debt policy | LOCAL-PASS (S1) mechanics; **policy not approved** | HOSTED after policy | STORE (real refund events) |
| S3-MG-1 | Migration rollback | Fresh project: apply set, validate, apply a deliberately failing migration → fully rolled back; schema snapshot unchanged | n/a | HOSTED | — |
| S3-BK-1 | Backup/restore | Restore daily backup to new project; reconciliation passes; grants/policies/`gem_edge` survive | n/a | HOSTED (Pro) | — |
| S3-MON-1 | Monitoring | Forced alerts fire; usage and budget meters visible; log hygiene (no tokens/codes/IPs) | n/a | HOSTED | — |
| S3-PV-1 | Privacy | Data-inventory fields verified against real tables/logs (what is actually stored) | n/a | HOSTED | LEGAL |
| S3-ST-* | Store sandbox | Real Google/Apple verification, consume/finish, RTDN/ASSN | not applicable | not in staging scope | STORE (M3/M4; iOS BLOCKED by godot-store-kit v1.5.0) |
| S3-DV-* | Device | Android UX of register/recover/purchase on a physical phone | — | — | DEVICE |
| S3-LG-* | Legal | Privacy policy, Data safety, App Privacy, Families/COPPA, DPDP sign-off | — | — | LEGAL |

## Exit criteria for "staging accepted"
All HOSTED rows pass; S3-SU-1 and S3-JWT-* pass (otherwise sign-up model stays BLOCKED); zero security failures; reconciliation empty; header behaviour documented with date; budget alerts verified; owner signs the Decision Gate. This milestone only *plans* these.
