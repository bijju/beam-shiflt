# Gem Shop - Security, Verification, Refunds and Recovery (M2B, planning only)

Labels as in the architecture doc. Store API specifics are **[UNVERIFIED]** and must be re-read from official Google/Apple documentation at M3/M4 start.

## 1. Trust boundaries

```
Godot client (UNTRUSTED)  --HTTPS+JWT-->  Our backend (TRUSTED)  --service credentials-->  Google Play / App Store (AUTHORITATIVE)
```
* The client may *claim*; only the backend may *decide*; only the stores may *attest payment*.
* No private key, service-account JSON, App Store key, pepper or DB credential ever ships in the app, the APK/IPA, GitHub variables used at build time, or `config/*.local.json`. Those live in the backend's secret store (Supabase secrets/Vault; GitHub Actions secrets only for deploying the backend, never for the game build).
* The game's `GemPurchaseVerifier`, `GemDeliverySink` and `WalletService` seams are the only code that talks to the backend (source-scan test in M2D, like the existing pipeline scans).

## 2. Android - Google Play verification path
1. Client: Billing flow (M3 adapter) with `setObfuscatedAccountId(hash(account_id))`; on `PURCHASED` sends token + order id to `/purchases/verify`.
2. Server: call Play Developer API for the product purchase using a **least-privilege service account** (only "view financial data / manage orders" permissions it needs **[UNVERIFIED exact roles]**).
3. Validate: `packageName == com.foursagez.beamshift`; `productId` equals the claim and is in `products`; `purchaseState == PURCHASED` (not Pending/Canceled); `quantity == 1`; test purchases only in `environment=test` accounts; `obfuscatedExternalAccountId` matches the calling account (mismatch = reject `account_binding_mismatch`); `orderId` consistent; not already consumed by a different account.
4. `fulfill_purchase()` (database doc).
5. (Verified 2026-10-14: server-side `Purchases.products:consume` is Google's recommended path when a backend exists - check `consumptionState` first; rejected purchases should be refunded with `Orders:refund` revoke; Pub/Sub push is authenticated by validating its OIDC token; key on purchase token, not orderId.) Server then **acknowledges/consumes** via API (primary, not only a backstop) and returns `store_action: consume`; client calls `consumeAsync`. Unacknowledged purchases are refunded by Google after ~3 days **[UNVERIFIED]**, so the sweeper acknowledges promptly.
6. **Pending purchases** (cash/slow payment methods): server returns `pending`; no credit; the coordinator's PENDING path waits; RTDN/next-launch recovery completes it when the purchase becomes `PURCHASED`.
7. **Retry**: store API 5xx/timeouts -> `retry`; client + sweeper retry with backoff. A 4xx "not found/invalid" is final `rejected`.
8. **Refunds/voids**: Real-time developer notifications (Pub/Sub) + Voided Purchases API poll every 30 min as backstop **[UNVERIFIED]**; both call `apply_refund()`.

## 3. iOS - App Store verification path
1. Client (StoreKit plugin, M4): `purchase(id)` with `appAccountToken = uuid(account_id)`; send the signed transaction (JWS) + transaction id.
2. Server: (a) verify JWS signature and x5c chain to the pinned **Apple Root CA G3**, check leaf OID/validity; (b) fetch the transaction via **App Store Server API** (production, fall back to sandbox on the documented "not found in production" code; staging uses sandbox only); (c) check `bundleId`, `productId`, `environment`, `type == Consumable`, `appAccountToken == uuid(account)`, `revocationDate` absent, `transactionId` equals claim.
3. `fulfill_purchase()`; return `store_action: finish`; the client calls `finish` **only then**. Unfinished transactions are redelivered by StoreKit at launch -> `/purchases/recover`. Note `godot-store-kit v1.5.0` limitations from D133 (refunds do not arrive as client events) are irrelevant to gems because refunds come from the **server** notification channel.
4. **Notifications V2** (corrected 2026-10-14: `REVOKE` is Family-Sharing-only and does not apply to consumables; add `REFUND_REVERSED`; `ONE_TIME_CHARGE` is an optional purchase signal; CONSUMPTION_REQUEST needs customer consent and an App Privacy disclosure - do not implement at launch, see verification report 4.2): REFUND -> `apply_refund()`; REFUND_REVERSED -> re-credit; legacy wording follows: CONSUMPTION_REQUEST -> answer with usage info (gems delivered/consumed ratio) within the deadline **[UNVERIFIED]**, helps Apple decide refund requests.
5. **Ask to Buy / pending**: StoreKit reports pending; no credit until a purchased transaction arrives.

## 4. Threat model

| Threat | Attack | Mitigation | Residual |
|---|---|---|---|
| Fake purchase callback | Patch client / Lucky-Patcher-style "purchase succeeded" | Client success is never proof; backend re-queries the store; delivery needs `fulfilled` from backend | None for credit; client could grant itself only *cached display* - the next sync overwrites it; spends validated server-side |
| Replayed purchase token | Same token sent twice / by another account | `UNIQUE(store, txn)`, `UNIQUE(store, token_hash)`, `PURCHASE_OWNED_BY_OTHER_ACCOUNT`, account binding | None |
| Forged/edited store JWS | Fabricated receipt | Chain to Apple Root CA G3 + server API lookup; Google API lookup by token | Dependent on correct crypto implementation -> tested with vendor test vectors |
| Modified save file | Edit `gems` | Server wallet is truth; local value is cache; migration capped | Bounded free earned gems at migration (accepted) |
| Duplicate transactions / concurrency | Parallel verify calls, double tap | Unique indexes + wallet row lock; one function transaction | None |
| Multi-device races | Spend same gems twice | Row lock; `INSUFFICIENT_GEMS` for loser | Unlinked device = other account |
| Compromised session | Stolen refresh token | Short access TTL, refresh rotation + reuse detection, revocation, per-account rate limits, no way to withdraw money; spending only on allow-listed reasons | Attacker can drain a victim's gems until revoked (low impact; support reset) |
| Unauthorized wallet modification | Call internal functions via PostgREST | RLS deny-all, functions `REVOKE EXECUTE` from anon/authenticated, all access through our authenticated endpoints, service key only server-side | Misconfiguration risk -> automated test in CI that anon/authenticated roles cannot SELECT/EXECUTE anything |
| Reward farming | Script `/rewards/claim` | Key validation, caps, per-account/IP rate limits, account-creation limits | Cheap free gems possible; no cash value |
| Account farming | Mass anonymous accounts to repeat migration | Rate limits; optional Play Integrity / App Attest **[OPEN]** | Bounded |
| Webhook spoofing | Fake refund/notification | Verify Pub/Sub OIDC / Apple JWS; re-query store | None |
| Insider/support abuse | Manual credits | `admin_adjustment` ledger entries + audit log, two-person rule for large adjustments **[OPEN]** | Process |
| Backend outage | Shop down | Gameplay unaffected; ad alternative remains; clear shop message | Revenue only |
| Child-data exposure | Persistent id + purchase history | Collect minimum (random id, purchases), no names/emails/ages, privacy policy, no analytics SDK | Legal review **[OPEN]** |

## 5. Operations
* **TLS** only (HSTS); client may pin the API host's public key hash **[OPEN]** (pinning breaks on cert rotation; recommend CA-level trust only).
* **AuthN/Z**: every endpoint resolves `account_id` from the JWT; no endpoint accepts an `account_id` parameter.
* **Rate limiting**: per account + IP (edge or DB-backed counters).
* **Replay protection**: idempotency keys; JWT `exp`; webhook message ids stored.
* **Secrets**: rotation runbook (Google service account key, Apple key id/issuer, JWT secret, encryption key); separate staging/prod; no secrets in repo or logs.
* **Backups**: daily (Pro) + PITR if justified; quarterly restore drill into staging.
* **Monitoring/alerts**: purchase verify failure rate, p95 latency, sweeper backlog, ledger drift, refund spike, 5xx rate, webhook failures, anonymous-account creation spike. Pager target: owner email/phone **[OPEN]**.
* **Logging**: structured, request id, no tokens/JWS/PII; 30-day retention.
* **Environments**: `staging` (sandbox/test purchases, test tracks, separate secrets) and `production`; the game selects the API host by build mode (`BuildConfig`), and QA builds can never point at production money.
* **Kill switches**: `config.purchases_enabled=false` makes `/purchases/verify` return `PURCHASES_DISABLED` (client hides buy buttons); `migration_enabled`; per-product `active`.
* **Incident recovery**: freeze purchases -> snapshot DB -> identify affected `store_purchases` -> compensate through ledger entries only (never edit rows) -> post-mortem; reconciliation vs store reports.
* **Privacy**: policy/Data Safety/App Privacy update, deletion path, retention table; `PRIVACY_AUDIT.md` addendum.

## 6. Refund, revocation and dispute policy (recommended)

0. **OPEN CONTRADICTION (found 2026-10-14):** rule 2 below repays debt from future earned gems but rule 7 says never claw back earned gems. Owner must pick one (report 2.5).
1. **Full refund / revoke / chargeback / void** -> `apply_refund()`: debit the purchased bucket by the credited gems (or what remains). Record in `refund_records` and a visible `refund_debit` ledger row; never delete the original credit.
2. **Gems already spent**: purchased bucket may be partly/fully consumed. The unrecoverable shortfall becomes `debt` (not a negative balance). While `debt > 0`: gem *spending* is paused (balance shows 0 spendable) but **everything else is unchanged** - levels, tutorials, rewarded-ad Hint/Reset, free resets and No Forced Ads remain available. Future earned gems (first-clear rewards, migration is excluded) first repay debt (`debt_settlement` rows), after which spending resumes. A new purchase also repays debt first (customer gets the remainder). Rationale: player-friendly (no lockout, no permanent negative), still recovers value.
3. **Partial refunds** (if the stores ever report them for consumables **[UNVERIFIED]**): proportional clawback; ship disabled until a store actually emits one; log and alert on unknown event shapes.
4. **Suspicious activity**: thresholds (e.g., >= 2 refunds in 30 days or refund rate > 50% over >= 3 purchases) set `accounts.status = purchases_suspended` (purchases only) and open a review item; never auto-ban gameplay; suspension is reversible by support with an audit entry.
5. **Disputes/support**: support can add `admin_adjustment` rows with reason and approver; never UPDATE/DELETE ledger rows.
6. **Transparency**: transaction history screen shows refunds ("Purchase refunded -300"). Store receipts remain the user's proof.
7. **Do not** silently remove history, immediately block gameplay, or claw back earned gems.
8. Open: jurisdictional refund rights (EU 14-day etc.) are handled by the stores for IAP; confirm our debt policy does not conflict **[OPEN, legal]**.

## 7. Recovery scenarios (all must be tested in M3/M4/M5)
| Scenario | Expected result |
|---|---|
| Crash after payment, before verify | Store still lists purchase; launch -> `/purchases/recover` -> fulfilled -> consume/finish |
| Crash after fulfilment, before consume/finish | Recover returns `already_fulfilled` + `store_action`; client completes; no second credit |
| Verify response lost (timeout) | Same idempotency key retried; replay response |
| Backend down | Purchase stays unconsumed/unfinished (store holds it); shop shows "will complete when online"; sweeper/recovery later; Android 3-day limit monitored |
| Pending purchase | No credit until purchased; completes via recover/RTDN |
| Reinstall, unlinked account | Wallet unrecoverable; purchase tokens already consumed cannot be re-claimed; **disclose in UI before first purchase** and push linking |
| Reinstall, linked account | Restore via Play Games (13+) / Apple; wallet intact |
| Refund after spending | Debt policy above |
| DB restore | Reconciliation against store reports and unconsumed purchases |
