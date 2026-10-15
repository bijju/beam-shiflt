# M2C-S Spike Results (2026-10-14)

Everything below was **executed** unless marked UNVERIFIED. Local single-node PostgreSQL 16.9; synthetic accounts/purchases only.

## 1. Environment

| | |
|---|---|
| Branch / commit | `dev_abhilas` / `2056f64` (working tree already had ~119 uncommitted entries — untouched) |
| OS / CPU | Windows 11 (10.0.26200), 32 logical CPUs, default Postgres tuning, fsync on |
| Present | Python 3.14.8 (venv: psycopg 3.3.6, pytest 9.1.1, cryptography 50.0.2, PyJWT 2.15.1, app-store-server-library 3.1.2) |
| **Missing** | Docker, Supabase CLI, psql/Postgres (installed portable by approval), Node, Deno |
| Added (git-ignored) | `.tools/` 440 MB (Postgres), `.venv/` 69 MB, `.data/` 68 MB |

**Supabase local stack: could not start** (needs Docker). So Supabase Auth, PostgREST, Edge Functions, Vault, pg_cron and
Realtime are **UNVERIFIED**. Roles `anon`/`authenticated`/`service_role` and `auth.uid()` were **emulated** on plain Postgres.

## 2. Test totals (`reports/junit.xml`)

**202 executed, 202 passed, 0 failed, 0 errors, 0 skipped** (217 s). Counts are pytest test functions/parameter cases; pytest does not count assertions.

| Suite | Tests |
|---|---|
| unit: Google double 21 · identity 5 · recovery 3 | 29 |
| integration: atomic fulfilment | 39 |
| integration: wallet + refunds | 27 |
| integration: failure/recovery | 12 |
| integration: Apple feasibility | 13 |
| integration: performance | 3 |
| concurrency | 15 |
| security | 64 |

**Mutation check (do the tests bite?)** — three deliberate breakages, each caught by the suite:
M1 drop the Google token unique index → cross-account race test FAILED; M3 grant `UPDATE` on wallets to `authenticated` →
direct-write test FAILED; M4 remove the wallet row lock from `spend_gems` → concurrent-spend test FAILED. (Schema restored afterwards.)

The Godot production / internal-QA suites were **not run**: no game code changed.

## 3. Schema summary (`supabase/migrations/0001_core.sql`)

`gem.accounts, wallets (earned/purchased/debt, CHECK 0..999,999,999), products (server catalog), config, store_purchases,
wallet_ledger (append-only), purchase_verification_attempts, reward_claims, refund_records, recovery_codes, recovery_attempts`;
`emu_auth.sessions` (emulation). Key constraints:

* `UNIQUE(store, purchase_token_hash)` — **Google identity is the token hash**; `orderId` is stored as information only.
* `UNIQUE(store, store_transaction_id)` partial for Apple. A CHECK requires the right identity per store.
* `uq_one_credit_per_purchase` (partial unique on ledger `purchase_id` for `purchase_credit`), `UNIQUE(account_id, idempotency_key)`,
  `uq_one_debit_per_refund`, `UNIQUE(store, store_event_id)`, `UNIQUE(purchase_id, kind)`.
* Ledger `UPDATE/DELETE/TRUNCATE` blocked by trigger **even for the superuser/owner**.
* Fulfilled purchases cannot exist without `fulfilled_at`; `quantity = 1`; `binding_ok` must be true.
* "Fulfillment record" is not a separate table: it is `store_purchases.status/fulfilled_at` + the `purchase_credit` ledger row, written in one transaction (a second table could disagree with the first).
* Least privilege: objects owned by non-superuser `app_owner`; `PUBLIC` has no EXECUTE on any function; `authenticated` can call only `api.get_wallet / spend_gems(key, reason) / claim_level_reward(key)`; `service_role` has `SELECT` + `EXECUTE app.*` only (no table DML); RLS on every table; all `SECURITY DEFINER` functions pin `search_path`.

## 4. Atomic fulfilment (`app.fulfill_purchase`)

Order inside one transaction: validate inputs → catalog lookup (gems come from `gem.products`, no gem parameter exists) →
**lock the wallet row** → look up existing purchase by identity → insert purchase (a `unique_violation` handler re-reads the
winner) → ledger credit (settling debt first) → wallet update → status `fulfilled`. Duplicate → original result, `duplicate:true`. 39 tests, including: all 4 packs, 14 invalid-input cases (nothing left behind),
replay with new/absent `orderId`, cross-account replay, evidence mismatch, direct-SQL attempts to bypass via second credit /
duplicate purchase / duplicate idempotency key / negative balance / FK, and a **fault injected at the last statement** (all earlier writes rolled back, retry credits once).

## 5. Concurrency (real separate sessions, barrier-released; each worker = its own backend process)

| Scenario | Result |
|---|---|
| 2 / 10 / 50 identical requests | exactly **1** credit each; others returned `duplicate:true`; 0 errors |
| 10 rounds × 50 identical (500 requests) | 10 credits total |
| Same purchase, 10 accounts racing, 15 rounds × (Google and Apple) | exactly 1 winner per round, 9× `PURCHASE_OWNED_BY_OTHER_ACCOUNT`, total credited = one pack, 0 double credits |
| 40 distinct purchases, one wallet | balance = exact sum, version = 40 |
| 20 concurrent hint spends on 100 gems | exactly 5 succeed, 15 `INSUFFICIENT_GEMS`, balance 0 |
| 25 concurrent spends, same key | 1 debit |
| 30 mixed reward claims + spends | wallet == arithmetic of successes; never negative |
| 30 concurrent replays of one reward key | 1 credit |
| 20 concurrent refund events (same + different event ids, one purchase) | 1 refund |
| refund racing 7 spends (5 rounds) | `debited + shortfall = pack`, debt = shortfall, no negative |
| 20 concurrent redemptions of one recovery code | exactly 1 success |
| 12 concurrent code rotations | exactly 1 active code |

After every scenario `app.wallet_consistency_violations()` (wallet == sum of ledger) returned no rows.

## 6. Google Play double

12 scenarios: valid, invalid, pending, cancelled, refunded, wrong_package, wrong_product, expired, unavailable, timeout,
retryable_error, permanent_error (+ N transient failures then success). Retryable errors back off and are retried up to 3 times
(sleep injected, no real waiting), then `RETRY_LATER` (no credit, claim stays recoverable); 4xx-class errors are not retried.
Client package/product/token/gems are untrusted; account binding (`obfuscatedExternalAccountId` analogue) is required. Raw
tokens are never recorded (only SHA-256). The response shape is **modelled from memory of the public docs — UNVERIFIED against the live API**.
Intended production interface (not built): the same `get_purchase(package, token)` protocol over a service-account HTTPS client,
then consume/acknowledge after durable fulfilment.

## 7. Apple feasibility

Ran the **official** `app-store-server-library` `SignedDataVerifier` against a synthetic root→intermediate→leaf ES256 chain.
Passed: valid fulfilment + dedupe, signature tampering, forged-payload, untrusted root, expired chain, wrong bundle id, Production
payload vs Sandbox verifier, quantity ≠ 1, wrong product, wrong `appAccountToken`, revoked transaction, REFUND notification →
`apply_refund` (idempotent), same transaction for two accounts, redelivery after a lost response.
Learned: the library needs exactly 3 certs, SKI/AKI + keyUsage on the CA certs and Apple's marker OIDs; online OCSP was disabled
(real Apple OCSP/roots **UNVERIFIED**). It is a Python library; the Edge Function runtime is Deno/TypeScript, so the library
choice there is **UNVERIFIED**. **iOS remains BLOCKED** by the client plugin (godot-store-kit v1.5.0 never exposes consumables and
auto-finishes them); nothing here changes that.

## 8. Identity (EMULATED)

JWT (HS256) validation incl. expiry via injected clock, forged/`alg:none`/wrong-role/tampered tokens rejected, refresh rotation,
**refresh-token reuse revokes the whole family**, expired refresh rejected. This validates the *contract* we need from an
anonymous provider; whether Supabase Auth behaves identically is **UNVERIFIED**.

## 9. Recovery codes

160-bit `secrets` CSPRNG code (8×4 base32), stored only as HMAC-SHA256(pepper); single use; **redeem rotates** (new code issued, old
dead); one active code per account; one hash ↔ one account (unique); redemption failures are persisted for rate limiting
(redeem **returns** an error object instead of raising, because a raised error would roll back the failure log). Limits: 5 failures/15 min per client key (even
the correct code is refused for that key), and a global ceiling (200 failures/hour, configurable) that stops distributed guessing at the price of a
possible **recovery DoS** — documented trade-off. All failure causes return the same `INVALID_CODE`. A full pg_dump contains no plaintext code.
**Reinstall flow**: new install signs in anonymously (fresh empty account) → player enters code → server returns old account id,
issues a session for it and a NEW code → wallet restored; the empty account is orphaned. Tested incl. across a DB crash.

## 10. Wallet and refunds

Earned-first spending, server-fixed prices (`api.spend_gems(key, reason)` has no amount), idempotent keys (reuse with another reason rejected), debt blocks spending only.
First-clear reward is **key-validated and capped (60/h/account) but not provable** — there is no authoritative gameplay server.

| Refund policy | Behaviour | Pros | Cons |
|---|---|---|---|
| `debt` | debit what remains; shortfall becomes debt; spending blocked until next purchase settles it | recovers full value | blocks a (possibly child) player from spending; negative state; support load |
| `purchased_only` | debit what remains, forgive the rest | simple, no negative state, no lockout | buy→spend→refund farms the unspent portion |
| `restrict` | like `purchased_only`, and suspend *purchases* if any shortfall | bounds abuse without debt | needs a reversible support path |

**Recommendation (for later owner approval, not decided):** `purchased_only` by default, escalating to `restrict` on repeat shortfalls;
avoid `debt` for a child-directed game. All three are implemented and tested incl. refund before/after partial/after total
spend, duplicate notifications, repeat callbacks after refund, and refund racing spends.

## 11. Failure and recovery

Verified: timeout before commit (nothing persisted, retry credits once); after commit (durable, retries return duplicate);
client disconnect; backend killed while holding the wallet lock (waiter proceeds after 1.0 s, one credit); backend killed mid-transaction;
**server restart**; **`pg_ctl stop -m immediate` crash** (committed credit survives, uncommitted discarded, both retries behave);
verification service down then up; session expiry→refresh→retry. The four states are separate in the result:
`verified` / `fulfilled` / `store_completed` (never performed here) / `client_confirmed` (never performed here).

## 12. Performance (local, loopback; **not** hosted-Supabase capacity)

| Metric | Value |
|---|---|
| Fulfilment latency, warm connection, sequential (n=300) | p50 0.56 ms · p95 0.85 ms · max 4.8 ms |
| Wallet read via `api.get_wallet()` (n=500) | p50 0.07 ms · p95 0.16 ms |
| New connection (SCRAM) | p50 53 ms · p95 154 ms |
| 16 workers, distinct wallets, 640 txns | 802 txn/s · p50 2.7 ms · p95 4.2 ms · 0 errors |
| 16 workers, ONE contended wallet, 640 txns | 619 txn/s · p50 8.4 ms · p95 13.6 ms · 0 errors |
| Max concurrent backends observed under load | 16 (= workers) |

## 13. Not tested / residual

Backup-restore and PITR, replication/failover, Postgres `SERIALIZABLE`/other isolation settings (all run in READ COMMITTED), pgbouncer/transaction
pooling behaviour (Supabase's pooler), PostgREST exposure rules, Supabase default grants (hosted `service_role` bypasses RLS and has broad grants — the model here
is *stricter* and would have to be re-created with explicit REVOKEs), JWT key rotation, Realtime, pg_cron sweeper, any load beyond one laptop, all real store APIs, any real device.
