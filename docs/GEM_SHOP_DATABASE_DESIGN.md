# Gem Shop - Database and Ledger Design (M2B, planning only)

PostgreSQL (Supabase). Pseudo-DDL for review; **not applied anywhere**. All tables: RLS enabled with **no policies** (deny-all); only server functions using the service role touch them. Money-affecting writes happen only inside the SQL functions in section 4.

Required invariant: **a store transaction can produce at most one durable gem credit.**

## 1. Tables

### accounts
| field | type | notes |
|---|---|---|
| id | uuid PK | also the auth user id |
| created_at | timestamptz | |
| kind | text | `anonymous` / `linked` |
| status | text | `active` / `purchases_suspended` / `deleted` (tombstone) |
| deleted_at | timestamptz null | |
| flags | jsonb | support notes (no PII) |

### account_identities
`id uuid PK, account_id FK accounts, provider text ('play_games'|'apple'), provider_subject text, linked_at, last_seen_at`.
**UNIQUE(provider, provider_subject)** - an identity belongs to exactly one account. Index on account_id. For Play Games store the player id (scoped to our game); for Apple store `sub`. No emails, no names stored (not needed; privacy).

### devices (abuse analytics only)
`id uuid PK, account_id FK, device_hash text (hash of install id), first_seen, last_seen, platform`. UNIQUE(account_id, device_hash). Not used for authorisation.

### refresh_tokens (only if we manage tokens ourselves; Supabase Auth otherwise)
`id, account_id, family_id, token_hash UNIQUE, issued_at, expires_at, revoked_at, replaced_by`.

### wallets
`account_id uuid PK FK accounts, earned_balance bigint NOT NULL DEFAULT 0, purchased_balance bigint NOT NULL DEFAULT 0, debt bigint NOT NULL DEFAULT 0, version bigint NOT NULL DEFAULT 0, updated_at`.
CHECKs: `earned_balance >= 0 AND purchased_balance >= 0 AND debt >= 0`. Upper bound CHECK mirrors `GemEconomy.MAX_BALANCE` (999,999,999). `version` increments on every change (client conflict hints; support).
`balance = earned_balance + purchased_balance` (debt reported separately; see refunds). Balances are a **projection of the ledger**; a nightly job recomputes and alerts on drift.

### wallet_ledger (append-only)
| field | type | notes |
|---|---|---|
| id | bigserial PK | |
| account_id | FK | |
| entry_type | text | `reward`, `spend`, `purchase_credit`, `refund_debit`, `debt_settlement`, `migration_credit`, `admin_adjustment` |
| earned_delta | bigint | signed |
| purchased_delta | bigint | signed |
| debt_delta | bigint | signed |
| earned_after / purchased_after / debt_after | bigint | snapshot for audit |
| reason | text | `hint`, `reset`, `first_clear`, `pack:beamshift_gems_300`, ... |
| ref_type / ref_id | text / text | e.g. `reward_claim`/key, `purchase`/uuid, `refund`/uuid, `migration`/id |
| purchase_id | uuid null FK store_purchases | |
| idempotency_key | text NOT NULL | client op UUID or `purchase:<id>` etc. |
| created_at | timestamptz | |

Constraints:
* **UNIQUE(account_id, idempotency_key)** - replays of any client operation return the stored result.
* **UNIQUE INDEX uq_one_credit_per_purchase ON wallet_ledger(purchase_id) WHERE entry_type='purchase_credit'** - the database-level guarantee that one purchase has at most one credit.
* **UNIQUE INDEX uq_one_debit_per_refund ON wallet_ledger(ref_id) WHERE entry_type='refund_debit'**.
* No UPDATE/DELETE: a trigger raises on both (append-only). Corrections are new entries.
Indexes: (account_id, id DESC) for history paging.

### store_purchases
| field | type | notes |
|---|---|---|
| id | uuid PK | |
| account_id | FK | the buyer wallet (from the verified account binding) |
| store | text | `google_play` / `app_store` |
| store_transaction_id | text NULL for Google, NOT NULL for Apple | Apple `transactionId`; Google `orderId` is informational and may be absent (promo purchases) - **corrected 2026-10-14, see `GEM_SHOP_M2B_VERIFICATION_REPORT.md` 2.2** |
| purchase_token_hash | text; NOT NULL for Google | sha256(token) for Google - **the Google idempotency key** (Google: "Don't use orderId as a unique key"); null for Apple |
| product_id | text | |
| gems | int | **copied from the server `products` table at fulfilment time**, never from the request |
| environment | text | `production` / `sandbox` / `test` |
| store_state | text | `pending` / `purchased` / `canceled` / `refunded` / `revoked` |
| status | text | `received` -> `verified` -> `fulfilled` -> `store_completed`; or `rejected` |
| quantity | int | must be 1 |
| purchased_at / verified_at / fulfilled_at / store_completed_at | timestamptz | |
| account_binding_ok | bool | obfuscated account id / appAccountToken matched |
| raw_proof_enc | bytea null | encrypted token/JWS, **only while needed for retry**; nulled at `store_completed` (+ <= 30 days max) |
| created_at / updated_at | | |

Constraints:
* **UNIQUE(store, store_transaction_id) WHERE store_transaction_id IS NOT NULL** - the Apple idempotency key (Google's is the token hash below; corrected 2026-10-14).
* **UNIQUE(store, purchase_token_hash) WHERE purchase_token_hash IS NOT NULL** - catches the same token presented with a different/missing order id.
* CHECK(status transitions) enforced by the function, plus CHECK(quantity = 1).
Indexes: (account_id, created_at DESC), (status) partial where status in (`received`,`verified`) for the recovery sweeper.

### purchase_verification_attempts
`id, purchase_id FK (nullable until the purchase row exists), store, requested_at, store_http_status, result text ('ok'|'pending'|'invalid'|'error'), error_code, latency_ms, request_id`. No tokens. Used for retry/alerting; retention 90 days.

### fulfillments
Folded into `store_purchases.status/fulfilled_at` + the `purchase_credit` ledger row (single source of truth). A separate table is intentionally **not** created to avoid two places that can disagree. `fulfilled_at` is set in the same transaction as the ledger insert.

### refund_records
`id uuid PK, purchase_id FK, store, store_event_id text, kind text ('refund'|'revoke'|'void'|'chargeback'), amount_gems int (debited), shortfall_gems int, received_at, raw_event_hash`.
**UNIQUE(store, store_event_id)** (idempotent notifications); **UNIQUE(purchase_id, kind)** (a purchase is refunded at most once; partial refunds are an **[OPEN]** extension).

### reward_claims
`account_id, reward_key text, amount int, claimed_at, source ('play'|'migration')`. **PRIMARY KEY(account_id, reward_key)** - first-clear and migration rewards are once-ever per account.

### idempotency_keys (HTTP-level response cache; optional)
`account_id, key, request_hash, response_json, created_at, PRIMARY KEY(account_id,key)`; TTL 7 days via cron. Lets a retry get the identical response even for non-ledger operations. Same key + different `request_hash` -> 409 `IDEMPOTENCY_KEY_REUSED`.

### migrations
`account_id, migration_id text ('local_wallet_v1'), payload_hash, requested_local_gems, accepted_keys int, credited int, created_at, PRIMARY KEY(account_id, migration_id)`.

### products (server catalog)
`product_id PK, store_ids jsonb, gems int, active bool, sort`. Mirrors `GemPackCatalog`; CI compares both.

### config
Singleton rows: `purchases_enabled`, `min_client_version`, `gem_costs` (`hint`:20,`reset`:30,`level_reward`:10), `migration_cap`, `migration_enabled`. Read by `GET /v1/config`; the kill switch.

### audit_log
`id, at, actor ('system'|'support:<id>'|'account'), account_id, action, detail jsonb, request_id`. Append-only; support adjustments always write here.

## 2. Relationships
accounts 1-N account_identities, devices; 1-1 wallets; 1-N wallet_ledger, store_purchases, reward_claims, migrations. store_purchases 1-0..1 purchase_credit ledger row; 1-N verification attempts; 1-0..1 refund_records (per kind).

## 3. Isolation and locking
* Default `READ COMMITTED` is sufficient because every mutation first does `SELECT ... FROM wallets WHERE account_id=$1 FOR UPDATE` (serialises per wallet) and every dedupe is a unique-index insert (serialises per transaction).
* Never read-then-insert without the unique index as the backstop. Never compute balance in application code; use `UPDATE wallets SET earned_balance = earned_balance + $d` inside the function.

## 4. SQL functions (the only mutating surface)

### fulfill_purchase(p_account, p_store, p_txn, p_token_hash, p_product, p_environment, p_binding_ok, p_purchased_at)
```
BEGIN;
  gems := (SELECT gems FROM products WHERE product_id=p_product AND active)  -- NULL -> raise UNKNOWN_PRODUCT
  INSERT INTO store_purchases(...status='verified', gems=gems...)
     ON CONFLICT (store, store_transaction_id) DO NOTHING RETURNING id INTO v_id;
  IF v_id IS NULL THEN                       -- duplicate / replay / race loser
     SELECT * INTO v FROM store_purchases WHERE store=p_store AND store_transaction_id=p_txn;
     IF v.account_id <> p_account THEN raise PURCHASE_OWNED_BY_OTHER_ACCOUNT;  -- replayed token for a different wallet
     RETURN existing result (already fulfilled or in flight: idempotent)
  END IF;
  PERFORM 1 FROM wallets WHERE account_id=p_account FOR UPDATE;
  INSERT INTO wallet_ledger(..., entry_type='purchase_credit', purchased_delta=+gems, purchase_id=v_id,
       idempotency_key='purchase:'||v_id);   -- partial unique index is the hard backstop
  -- debt settlement: if debt>0 apply min(debt, gems) per policy, writing a debt_settlement row
  UPDATE wallets SET purchased_balance = purchased_balance + gems, version=version+1 ...;
  UPDATE store_purchases SET status='fulfilled', fulfilled_at=now() WHERE id=v_id;
COMMIT;
```
**Verification note (2026-10-14):** take the wallet `FOR UPDATE` lock *before* the purchase insert; catch the unique violation and map it to `PURCHASE_OWNED_BY_OTHER_ACCOUNT`; `ON CONFLICT DO NOTHING` + re-SELECT is correct only in Read Committed and the PostgreSQL manual guarantees atomic outcome explicitly only for `DO UPDATE`, so the invariant must rest on the unique indexes + single transaction and be proven by a concurrency test (report 1.2, 2.4).

Race analysis: two concurrent calls both attempt the INSERT; the unique index makes the second block until the first commits, then it takes the `DO NOTHING` branch and returns the first call's result. If the first crashes/rolls back, the second inserts. There is no window in which a row exists without its credit (same transaction) or a credit without its row (FK + same transaction).

### spend_gems(p_account, p_key, p_reason, p_cost)
Allow-list `p_reason`/`p_cost` against `config.gem_costs`; idempotency check on `(account, key)` first; lock wallet; if `earned+purchased < cost` -> `INSUFFICIENT_GEMS` (no write); debit earned first, then purchased; append ledger row (`spend`) with both deltas; update balances; return new balance. Debt > 0 blocks gem spending (see refund policy) but never ad alternatives.

### claim_reward(p_account, p_key, p_amount)
`INSERT INTO reward_claims ... ON CONFLICT DO NOTHING`; only if inserted: ledger `reward` row + earned balance increment. Server fixes the amount from config, ignoring the client's.

### migrate_local_wallet(...)
Single transaction implementing migration policy section 5 of the architecture doc: insert migration row (PK conflict returns stored result), insert new `reward_claims(source='migration')`, ledger `migration_credit` for `min(...)`.

### apply_refund(p_store, p_event_id, p_store_txn, p_kind)
Insert `refund_records` (unique event + unique purchase/kind); lock wallet; `debit = min(purchased_balance, gems)`; `shortfall = gems - debit`; ledger `refund_debit` (purchased_delta = -debit, debt_delta = +shortfall); update; set `store_purchases.store_state`. Idempotent by the unique indexes.

All functions: `SECURITY DEFINER`, `search_path` pinned, `EXECUTE` revoked from `anon`/`authenticated`, granted to the service role only.

## 5. Failure and recovery behaviour
* **DB failure mid-call**: single transaction -> all-or-nothing. Edge Function times out -> client retries the same idempotency key -> returns the stored result.
* **Crash after DB commit, before response**: retry hits the unique index and returns the existing fulfilment (no second credit).
* **Crash after verification but before DB commit**: no state exists; client retry re-verifies (store state still `purchased`, not consumed) and fulfils. Unconsumed Android purchases are re-reported by the store; unfinished iOS transactions are redelivered. Android has a 3-day acknowledge deadline **[UNVERIFIED]** - the server also acknowledges/consumes via API after fulfilment as a backstop (`store_completed` sweeper).
* **Sweeper (cron, every 5 min)**: finds `store_purchases` in `verified`/`fulfilled` older than N minutes without `store_completed`, retries the store acknowledge/consume; alerts when > 1 hour old. Never re-credits (credit exists).
* **Backup/restore**: restoring a backup loses recent ledger rows but stores still hold the unconsumed purchases -> re-fulfilment possible; consumed purchases lost in a restore window require reconciliation against store order reports (monthly reconciliation job compares store sales reports to `store_purchases`; **[OPEN]** report format/access).
* **Projection drift**: nightly `SUM(ledger)` vs `wallets`; mismatch -> alert, never auto-fix silently.

## 6. Raw token handling
Google purchase tokens are bearer-like secrets: stored only as `purchase_token_hash` (sha256, optionally HMAC with a server pepper) for uniqueness; the raw token is kept **encrypted at rest (pgsodium/Vault key or app-level AES-GCM)** only until `store_completed`, then nulled; hard max retention 30 days. Apple JWS contain no secrets but are also dropped after completion; keep `transactionId`, `originalTransactionId`, `signedDate`. Logs never contain tokens/JWS (redaction middleware + test).

## 7. Retention
Ledger and purchases: retained for financial/audit purposes **[OPEN: confirm period, commonly years]**; on account deletion the account id is replaced by a tombstone and identities/devices are deleted. Verification attempts 90 days; idempotency cache 7 days; audit log aligned with ledger.

## 8. Migrations, environments
SQL migrations in the repo (`backend/` or a separate private repo **[OPEN]**), applied to staging first via CI; production changes require a reviewed migration + backup point. Staging and production use different projects, different store credentials (sandbox only in staging), different JWT secrets.
