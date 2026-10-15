# Gem Shop — M2C-S4 recovery flows and data retention (2026-10-14) — LOCAL EVIDENCE, DESIGN PROPOSAL

**Status: proposals + local test results; no UI, no client code, nothing approved.** Tests: `s4/tests/test_s4_recovery.py` (22), `test_s4_retention.py` (6), `test_s4_ratelimit.py`.
The S2.1 implementation (`app.redeem_and_link`, 20 recovery tests) is **kept unchanged in `s2/`** as the regression baseline and still passes (see the test report).

## 1. Two separate backend flows
| | Lost-device recovery (`purpose='lost_device'`) | Add-device linking (`purpose='add_device'`) |
|---|---|---|
| Credential | Issued **before** the loss by a working, authorised device; 160-bit code, HMAC-peppered hash stored, plaintext returned once | Issued **now** by a working, authorised, non-revoked device of the account |
| Lifetime | 365 days default (DB range 30–400 d); owner decision pending (gate row 17) | **900 s** (DB range 60–3600 s). The client cannot choose the lifetime (test: `ttl_s`, `expires_in_s`, `purpose` in the body are ignored) |
| Explicit authorisation | Redeemer must send `acknowledge:true` ("other devices will be signed out"); otherwise `ACK_REQUIRED`, **no attempt recorded, nothing burned** | The authorising device chooses at issue time whether to allow the other sessions to survive (`allow_keep_sessions`) |
| Other sessions | **Revoked by default.** `keep_other_sessions:true` is an explicit redeemer opt-out | **Revoked by default (transfer semantics).** Survive only if the authorised device consented at issue time **and** the redeemer asks (`CONSENT_REQUIRED`, code not burned, otherwise) |
| Code after use | Consumed; a **new** lost-device code is returned (rotation) — all within the same transaction; any pending `add_device` code of the account is revoked (it may have been issued by the lost device) | Consumed; the account's lost-device code is untouched |
| Wallet / history | Preserved (balance, ledger, purchases unchanged — tested) | Preserved; both devices share the wallet when sessions are kept |
Shared rules: the destination must be a **pristine device account** (no ledger, purchases, rewards, balances, links) → *no wallet merging* (`ACCOUNT_NOT_EMPTY`, code not burned); a code only works at the endpoint of its own purpose (`INVALID_CODE`, uniform, not burned); a revoked device can never be re-linked (`DEVICE_REVOKED`); already-linked devices are refused (`ALREADY_LINKED` / `AUTH_USER_ALREADY_LINKED`); only one active code per (account, purpose) — re-issue supersedes; issuance is limited to 10/day/account.

## 2. Atomicity and failure behaviour (tests PASS)
One database transaction: rate-limit checks → unlocked lookup → wallets locked in ascending id → code row locked → re-validate → eligibility → consume → rotate → link → retire destination's own codes → revoke → success row. Expected refusals **return** (so counters/audit persist); unexpected failures **raise** (everything rolls back, HTTP 500 `RECOVERY_FAILED`, `consumed:false`).
| Scenario | Result |
|---|---|
| Duplicate redemption / replay by another device / replay by the winner | 400, `consumed:false`; exactly one link |
| 8 concurrent redemptions by 8 fresh devices | **1 × 200**, 5 × 400, 2 × 429 (limits), exactly 1 link, 1 consumed + 1 active code |
| Failed eligibility (funded destination, own account, linked elsewhere, revoked) | refused, code **not** consumed; the same code then works for a legitimate fresh device |
| Rollback — rotation insert fails / link insert fails / revocation insert fails | HTTP 500, snapshot of codes + links + revocations **identical**, old device still alive, code usable afterwards |
| Interrupted — gem_edge backends terminated mid-transaction (slow trigger + `pg_terminate_backend`, 16 backends killed) | 500/503, no partial state, same code succeeds afterwards |
| Account takeover — guessed/foreign ids as code, spoofed `account_id`, expired code, funded attacker with a real stolen code | all refused; victim wallet/state unchanged; attacker's own wallet unchanged |
| Session revocation | revoked device fails every wallet/purchase/issue surface; cannot redeem; DB refuses it even if the Edge is bypassed |
| Limiter unavailable during redemption | whole redemption rolled back (`consumed:false`), code works after recovery |
Not tested / UNVERIFIED: hosted pooler behaviour of advisory locks; real child-friendly UX (not built); parent-gate requirement (counsel).

## 3. Honest limitations (carry into product decisions)
* A lost-device code only helps if it was saved **before** the loss; children rarely do. Without a provider identity recovery will often be unavailable. A provider-identity (Play Games / Apple, 13+) recovery factor is a possible third flow — **not designed here**.
* The code is a **bearer secret**: anyone holding it while the account's devices are alive can take over a funded wallet *if they present a pristine device*; mitigations are the 160-bit entropy, single use, rotation, per-origin/uid/global/account limits and (lost-device) revoke-by-default — not a guarantee against shoulder-surfing.
* A shared tablet that redeems a transfer code signs out the original device by design; the UI must say so (acknowledgement is enforced server-side for lost-device only).
* Local limiter values are prototype numbers (gate row 8).

## 4. Retention and cleanup (`app.cleanup_expired(p_limit)`; policy in `gem.retention_policy`)
| Data | Table | Keep | Rule | Legal approval needed? |
|---|---|---|---|---|
| Rate-limit counters (HMAC subjects, uid, account id, `*`) | `rate_limit_counters` | window end + **2 days** | delete rows whose window ended > keep ago | Low; HMAC-keyed, but an origin HMAC is still pseudonymous personal data under strict readings → **confirm** |
| Recovery attempts (audit, `origin_hmac`, uid, reason) | `recovery_attempts` | **30 days** | delete older | **YES** — retention period of an origin-linked security log (counsel; DPDP/COPPA) |
| Purchase verification diagnostics (evidence *hash*, result) | `purchase_verification_attempts` | **30 days** | delete older | confirm |
| Expired / redeemed / revoked recovery credentials (hash only) | `recovery_codes` | **90 days** after end of life (earliest of redeemed/revoked/expired); active codes never | delete | confirm |
| Registration attempts | — | **not stored** (denied requests write nothing; allowed ones are counters) | — | — |
| **Never cleaned** | `wallets`, `accounts`, `wallet_ledger` (append-only, even the owner cannot back-date it), `store_purchases`, `refund_records`, `reward_claims`, `account_links`, `revoked_auth_users`, `products`, `config`, `retention_policy` | — | tested: row counts identical before/after cleanup, including 3-year-old purchases | financial/ownership records: retention = legal/tax decision |
Properties (tests): first run removes exactly the expired rows (1/1/1/0 in the seeded case) and keeps live/recent ones; **second run returns zeros (idempotent)**; bounded per call (120 expired rows with limit 50 → 50, 50, 20, 0; limits 0/-1/100001 rejected); `retention_policy.keep` cannot be set below 1 day (CHECK); cleanup is executable by **no** API or Edge role (owner/operator only).
**No hosted scheduled job was created.** `pg_cron` availability/cost on Free is UNVERIFIED. Until a scheduler is approved, cleanup is a documented operator step (`select app.cleanup_expired();` daily). Orphaned empty Auth users (a response lost after `register-device`) are not removed by this function — a separate, approved Auth-admin sweep (e.g. no wallet activity after N days) is a future item; storage impact is small.
Account deletion / right-to-erasure (Apple 5.1.1(v), Play, DPDP) is **not designed** here: deleting an Auth user removes the device link and retires its codes (tested) but keeps the wallet/ledger (financial record); the policy for anonymising a wallet needs counsel.
