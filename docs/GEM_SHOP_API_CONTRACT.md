# Gem Shop - API Contract v1 (M2B, planning only)

Proposed, not implemented. Base URL placeholder: `https://api.example.invalid/v1` (real host decided in M2C). JSON over HTTPS (TLS 1.2+), UTF-8. Godot client uses `HTTPRequest`; every call is gated by `InternetManager` and its failure is **never** treated as an internet-gate trigger by itself (backend down must not pause the game).

## 0. Conventions

* **Auth**: `Authorization: Bearer <access_jwt>` on everything except `POST /auth/session` and store webhooks (which use their own verification).
* **Versioning**: path prefix `/v1`; client sends `X-Client-Version: 1.0.3+10007` and `X-Platform: android|ios`. `GET /config` returns `min_client_version`; below it every mutating call returns `426 CLIENT_TOO_OLD`.
* **Idempotency**: every mutating call carries `Idempotency-Key: <uuid v4>` (header). Same key + same body -> the stored response (HTTP status identical, `idempotent_replay: true`). Same key + different body -> `409 IDEMPOTENCY_KEY_REUSED`. Keys are generated once per logical operation and persisted in the client outbox before the first send.
* **Request ID**: server returns `X-Request-Id`; echoed in error bodies; no PII in logs.
* **Error shape**:
```json
{ "error": { "code": "INSUFFICIENT_GEMS", "message": "Not enough gems.", "retryable": false, "request_id": "r_8f3a", "details": { "balance": 12 } } }
```
* **Money-state responses** always include the authoritative wallet: `"wallet": { "balance": 142, "earned": 112, "purchased": 30, "debt": 0, "version": 57 }` (the client only ever displays `balance`).
* **Retry rules** (client): network error/timeout/5xx/429 -> retry the SAME `Idempotency-Key` with exponential backoff (1,2,4,8,16,30 s, jitter, cap ~10 attempts then park in outbox until next launch/resume). 4xx other than 408/429 -> never retry; surface the error.
* **Rate limits** (per account unless noted; values are starting points): see each endpoint; `429` carries `Retry-After`.
* Times are RFC 3339 UTC.

### Common error codes
`UNAUTHENTICATED 401`, `TOKEN_EXPIRED 401` (refresh then retry), `FORBIDDEN 403`, `NOT_FOUND 404`, `IDEMPOTENCY_KEY_REUSED 409`, `VALIDATION_FAILED 422`, `RATE_LIMITED 429`, `CLIENT_TOO_OLD 426`, `PURCHASES_DISABLED 503` (kill switch), `SERVER_ERROR 500/502/503` (retryable).

---

## 1. Authentication / session

### POST /v1/auth/session  (no auth)
Create or resume an anonymous session.
Request:
```json
{ "device_id": "b1f0c2e0-0000-4000-8000-000000000001", "refresh_token": null, "platform": "android" }
```
* `refresh_token` null -> create a NEW anonymous account. Present -> rotate and return a new pair.
Response 200:
```json
{ "account_id": "acc_6f1d...", "access_token": "<jwt>", "access_expires_at": "2026-10-14T10:15:00Z", "refresh_token": "<opaque>", "refresh_expires_at": "2026-12-13T10:00:00Z", "is_new": true }
```
Errors: `INVALID_REFRESH_TOKEN 401` (also on reuse -> family revoked), `RATE_LIMITED`. Idempotency: creation keyed by `device_id` + `Idempotency-Key` so a retry after a lost response returns the same account (once). Rate limit: 10/hour per IP, 5/day per `device_id` (account-farming control). Retry: safe.

### POST /v1/auth/logout  (auth)
Revokes the refresh-token family. 204. Idempotent.

## 2. Config
### GET /v1/config  (auth optional)
```json
{ "min_client_version": "1.0.3", "purchases_enabled": false, "migration_enabled": false,
  "gem_costs": { "hint": 20, "reset": 30, "level_reward": 10 },
  "products": [ { "product_id": "beamshift_gems_300", "gems": 300 } ] }
```
Cacheable 5 min. 60/min per IP.

## 3. Wallet

### GET /v1/wallet  (auth)
```json
{ "wallet": { "balance": 142, "earned": 112, "purchased": 30, "debt": 0, "version": 57 }, "server_time": "2026-10-14T10:00:00Z" }
```
Read-only, idempotent. 30/min.

### GET /v1/wallet/transactions?cursor=&limit=50  (auth)
```json
{ "items": [ { "id": 981, "type": "spend", "delta": -20, "reason": "hint", "at": "2026-10-14T09:58:00Z" },
             { "id": 977, "type": "purchase_credit", "delta": 300, "reason": "pack:beamshift_gems_300", "at": "2026-10-13T18:00:00Z" } ],
  "next_cursor": "977" }
```
Shows net `delta` only (not the bucket split). 30/min.

## 4. Spend

### POST /v1/wallet/spend  (auth, Idempotency-Key required)
```json
{ "reason": "hint", "client_context": { "level_key": "p|512|6" } }
```
`reason` in allow-list (`hint`, `reset`); **the server decides the amount from config**; the client never sends a price. Response 200:
```json
{ "granted": true, "spent": 20, "wallet": { "balance": 122, "earned": 92, "purchased": 30, "debt": 0, "version": 58 }, "idempotent_replay": false }
```
Errors: `INSUFFICIENT_GEMS 409` with `details.balance`; `DEBT_OUTSTANDING 409`; `VALIDATION_FAILED`. The client grants the Hint/Reset **only after** a 200 (or replay 200); a timeout after send keeps the op in the outbox and retries the same key, so a charge is never lost or doubled and the feature is granted at most once per key (client stores the key->granted mark). Rate limit 60/min.

## 5. First-clear reward

### POST /v1/rewards/claim  (auth, Idempotency-Key)
```json
{ "reward_key": "p|512|6" }
```
Response: `{ "granted": 10, "already_claimed": false, "wallet": { ... } }`. Replay or already claimed -> 200 with `granted: 0, already_claimed: true`. Errors: `VALIDATION_FAILED` (bad/out-of-range key), `RATE_LIMITED` (cap: 120/hour, 600/day). Batch variant `POST /v1/rewards/claim-batch` (max 50 keys) for the outbox flush.

## 6. Purchase verification

### POST /v1/purchases/verify  (auth, Idempotency-Key = purchase evidence key)
Android:
```json
{ "store": "google_play", "product_id": "beamshift_gems_300", "order_id": "GPA.0000-0000-0000-00000",
  "purchase_token": "<opaque, sent once, never logged>", "package_name": "com.foursagez.beamshift", "environment": "production" }
```
iOS:
```json
{ "store": "app_store", "product_id": "beamshift_gems_300", "transaction_id": "2000000000000001",
  "signed_transaction": "<JWS>", "bundle_id": "com.foursagez.beamshift", "environment": "sandbox" }
```
Server steps: validate shape -> verify with the store (never trust request fields) -> compare product/package|bundle/state/binding with account -> `fulfill_purchase()`.
Response 200 (status values): 
```json
{ "status": "fulfilled", "product_id": "beamshift_gems_300", "transaction_id": "GPA.0000-0000-0000-00000", "gems": 300,
  "wallet": { "balance": 442, "earned": 142, "purchased": 300, "debt": 0, "version": 60 }, "store_action": "consume" }
```
`status`: `fulfilled` (new), `already_fulfilled` (replay; same body, no second credit), `pending` (store says pending - nothing credited, client waits), `rejected` (final), `retry` (store API temporarily unavailable; HTTP 503 is also acceptable). `store_action`: `consume` (Android) / `finish` (iOS) = the client may now complete the store transaction; **only after this field**. Errors: `PURCHASE_REJECTED 422` (`details.reason`: `invalid_token`, `wrong_package`, `wrong_product`, `refunded`, `account_binding_mismatch`, `environment_mismatch`), `PURCHASE_OWNED_BY_OTHER_ACCOUNT 409`, `PURCHASES_DISABLED 503`. Rate limit: 20/hour per account; 100/hour per IP. Concurrent duplicates -> exactly one `fulfilled`, others `already_fulfilled` (database guarantee).

### POST /v1/purchases/recover  (auth, Idempotency-Key)
Client lists what the store still reports as unconsumed/unfinished:
```json
{ "items": [ { "store": "google_play", "product_id": "beamshift_gems_100", "order_id": "...", "purchase_token": "..." } ] }
```
Response: per item the same object as `verify`. Max 10 items. Run at launch, resume, shop open. Also `GET /v1/purchases?status=open` returns the account's server-known unfinished purchases (ids only) for diagnostics.

## 7. Account linking

### POST /v1/accounts/link  (auth)
```json
{ "provider": "apple", "identity_token": "<jwt>", "nonce": "..." }
```
or `{ "provider": "play_games", "server_auth_code": "<code>" }` (Android 13+ only; the client must not call it for UNKNOWN/CHILD age groups; server also refuses if the app reports no 13+ attestation - **[OPEN]** how to attest without transmitting age).
Response: `{ "linked": true, "provider": "apple", "account_id": "...", "wallet": {...} }`.
Conflicts: identity already on another account -> `409 IDENTITY_ALREADY_LINKED` with `{ "restore_possible": true }`; then `POST /v1/auth/restore` `{ provider, token }` returns a session for **that** account (the current anonymous account is abandoned after the client confirms - warn about the gems it holds, or merge via support). Rate limit 10/hour.

### DELETE /v1/accounts/link/{provider}  (auth)
Unlink (204). The anonymous base account and its session remain, so unlinking is always allowed; the wallet is unaffected. Idempotent.

## 8. Migration

### POST /v1/migrations/local-wallet  (auth, Idempotency-Key; feature-flagged)
```json
{ "migration_id": "local_wallet_v1", "local_gems": 240, "reward_keys": ["c|1","c|2","p|1|6"] }
```
Response: `{ "credited": 30, "accepted_keys": 3, "rejected_keys": 0, "wallet": {...}, "already_done": false }`. Replay returns the stored result with `already_done: true`. Max 5,000 keys per call (chunk if more; credit is computed across chunks with the cap). 3/day.

## 9. Account deletion

### DELETE /v1/accounts/me  (auth, recent re-auth where available)
Body `{ "confirm": true }`. 202 then asynchronous tombstoning. Response `{ "status": "scheduled", "completes_by": "..." }`. Idempotent. Web equivalent: a form on the privacy-policy site (store requirement **[UNVERIFIED]**).

## 10. Server-to-server (not client APIs)

* `POST /v1/webhooks/google-rtdn` - Pub/Sub push (OIDC-authenticated by Google; verify audience/issuer, message id dedupe). Handles `oneTimeProductNotification` and `voidedPurchaseNotification`; every handler re-queries the Play API instead of trusting the payload.
* `POST /v1/webhooks/apple` - App Store Server Notifications V2 signedPayload (verify JWS chain, `bundleId`, `environment`); handle `REFUND`, `REVOKE`, `CONSUMPTION_REQUEST`, `TEST`. Idempotent on `notificationUUID`.
* Cron jobs: store-completion sweeper, voided-purchases poll (Play Voided Purchases API as RTDN backstop), reconciliation, ledger projection check.

## 11. Client mapping (for M2D/M3/M4)
| Contract | Client class |
|---|---|
| `/purchases/verify` | new `GemPurchaseVerifierBackend extends GemPurchaseVerifier` (`is_authoritative()=true`) mapping `fulfilled/already_fulfilled` -> VERIFIED with echoed product + transaction, `pending` -> existing PENDING path, `rejected` -> REJECTED, 5xx/timeout -> RETRYABLE |
| wallet credit | new `GemDeliverySinkServer` (enabled): no local credit; it records the returned `wallet` into the cache. FULFILLED mark = server response |
| `/wallet/spend`, `/rewards/claim` | extend the SaveManager wrappers behind a `WalletService` seam; local fallback only when the server wallet is disabled by config |
