# Gem Shop - M2B Verification Report (documentation review, NOT a live proof)

Verification date: **2026-10-14** - Branch `dev_abhilas` - Decision record: `DECISIONS.md` D144.
Scope: research and documentation only. Nothing was provisioned, registered, deployed, built, migrated, committed or published. Every choice in the M2B docs remains a **PROPOSAL** (D143); this report does **not** approve Supabase or any wallet policy.

Evidence labels: **VERIFIED-DOC** = read in official documentation on 2026-10-14 (URL given). **VERIFIED-CODE** = read in this repo / vendored plugin binaries today. **SECONDARY** = non-official or search-snippet source. **UNVERIFIED** = not confirmed; needs a spike or counsel. **LEGAL** = engineering research is not legal approval.

Fetch caveats: Apple's HTML docs pages render client-side and returned no body; the Apple facts below come from the `developer.apple.com/tutorials/data/documentation/...md` endpoints, which did return the real text. Where a page returned only a title, the answer is marked UNVERIFIED even if it is common knowledge.

---

## 0. Executive summary

| # | Criterion | Status | One-line reason |
|---|---|---|---|
| 1 | Google purchase verification securely | **CONDITIONAL** | API and flow verified in docs; needs a live spike (service-account auth from Edge Functions, `productsv2` vs `products`). |
| 2 | Apple purchase verification securely | **BLOCKED (as-is)** | Server side is feasible, but the vendored StoreKit plugin never hands a consumable transaction to GDScript and finishes it before our server sees it (section 4). Needs a plugin change or notification-driven fulfilment. |
| 3 | Apple signed transactions validated correctly | **CONDITIONAL** | Apple's official MIT Node library does chain validation; running it on Supabase's Deno runtime is UNVERIFIED (spike). |
| 4 | Wallet credits committed atomically | **CONDITIONAL** | Postgres transaction + unique-index design is sound; two details in the plan need correcting (section 2.4). Needs a concurrency test on a real instance. |
| 5 | Duplicate transactions rejected at DB level | **CONDITIONAL** | Android key must be the purchase **token**, not `orderId` (confirmed correction). Then PASS-able; unproven until tested. |
| 6 | Interrupted purchases recoverable | **CONDITIONAL** | Android: yes (unconsumed purchases are re-queryable). iOS: not with the current plugin (section 4). |
| 7 | Balances survive reinstall after account recovery | **CONDITIONAL** | Only for linked or recovery-code accounts; anonymous-only accounts are lost by design (section 5). |
| 8 | Secrets entirely server-side | **PASS (design) / CONDITIONAL (practice)** | Supabase Edge secrets are server-only and never reach the client (VERIFIED-DOC); correct only if no secret is placed in the game build or repo. |
| 9 | Reasonable budget | **PASS (estimate)** | Pro $25/month base verified; realistic total about USD 25-35/month; PITR (+$100) not needed at launch. |
| 10 | Meets privacy and store requirements | **BLOCKED until reviewed** | The backend contradicts the published privacy policy and the standing "no accounts / no server" rules; account-deletion, Data Safety, App Privacy and children's-law review are mandatory and LEGAL. |

**Recommendation: CONDITIONAL GO** for continuing to the M2C *spike* on Supabase, **Android first**, with iOS blocked until the StoreKit plugin gap is resolved, and with no real-money code before the legal/privacy gate and owner decisions in section 11. **NO-GO** for shipping any purchase code in the current form of the plan (section 12).

---

## 1. Supabase feasibility

### 1.1 Verified facts (all VERIFIED-DOC, fetched 2026-10-14)

| Topic | Verified fact | Source |
|---|---|---|
| Edge Function limits | CPU 2 s per request (async I/O not counted); request idle timeout 150 s; wall clock 150 s (Free) / 400 s (paid); memory 256 MB; function size 20 MB (CLI bundle). | https://supabase.com/docs/guides/functions/limits |
| Dependencies | `npm:` specifiers and Node built-ins are supported (`node:crypto` not explicitly confirmed on the page). | https://supabase.com/docs/guides/functions/dependencies |
| Secrets | Set via dashboard/CLI, available to functions immediately, not visible to clients; Owner/Admin required to change; names must not start with `SUPABASE_`. Default env includes URL, DB URL, publishable/secret keys, JWKS. | https://supabase.com/docs/guides/functions/secrets |
| JWT signing | HS256 shared secret (legacy, "strongly" discouraged) or RS256/ES256; public keys at `/auth/v1/.well-known/jwks.json`; JWKS cached by Edge for 10 min (wait >= 20 min after key rotation). | https://supabase.com/docs/guides/auth/jwts |
| Function auth | `verify_jwt` defaults to true; webhooks without a Supabase JWT need `verify_jwt = false` and the function must verify the provider's own signature. | https://supabase.com/docs/guides/functions/auth |
| Anonymous auth | Supported; anonymous users run under the `authenticated` DB role and carry an `is_anonymous` claim; **default limit 30 anonymous sign-ins per hour per IP** (configurable); CAPTCHA/Turnstile recommended; "signing out, clearing browser data, or switching devices makes the account unreachable"; no automatic cleanup. | https://supabase.com/docs/guides/auth/auth-anonymous , https://supabase.com/docs/guides/auth/rate-limits |
| Account linking | Documented for email/phone (`updateUser`) and OAuth providers (`linkIdentity`, manual linking must be enabled). **Linking Sign in with Apple to an anonymous user is not documented on the Apple page; Play Games is not a Supabase provider at all.** | auth-anonymous page; https://supabase.com/docs/guides/auth/social-login/auth-apple |
| Apple sign-in (native) | `signInWithIdToken` with registered Client IDs; nonce optional per platform example. | auth-apple page |
| RLS | Enable RLS on every exposed table; `service_role` bypasses RLS; revoke default grants from `anon`/`authenticated`; SECURITY DEFINER functions must set `search_path = ''`, must not live in an exposed schema; docs do not explicitly say to revoke `anon` execute, so verify it ourselves; pgTAP tests recommended. | https://supabase.com/docs/guides/database/postgres/row-level-security |
| Auth rate limits | Token refresh 150 per 5 min per IP; sign-ups 30 per 5 min per IP; all configurable. | rate-limits page |
| Backups | Daily backups on Pro (7-day retention); Free has none; PITR is an add-on (needs >= Small compute, replaces daily backups, worst-case RPO 2 min); Storage objects not included. | https://supabase.com/docs/guides/platform/backups |
| Pricing | Free $0 (pauses after 1 week of inactivity, 500 MB DB, 500 K function invocations); Pro from $25/month (8 GB disk, 2 M invocations, 100 K MAU, 250 GB egress, daily backups 7 days); **PITR add-on $100/month**; spend cap on by default. | https://supabase.com/pricing |
| Scheduling | `pg_cron` + `pg_net` invoke functions on a schedule; Vault recommended for secrets used by cron SQL. | https://supabase.com/docs/guides/functions/schedule-functions |

### 1.2 PostgreSQL guarantees (VERIFIED-DOC, with one nuance)

* Unique indexes enforce at most one row per key; concurrent inserters of a matching key **block** on each other (https://www.postgresql.org/docs/current/sql-insert.html).
* The manual guarantees an atomic outcome explicitly for `ON CONFLICT DO UPDATE`; for `DO NOTHING` it only says the insert may be skipped because of another transaction's outcome (transaction-isolation page, Read Committed). **The M2B function leans on `DO NOTHING` followed by a SELECT; that is correct in Read Committed (the SELECT is a new statement with a fresh snapshot) but the invariant must not rest on `DO NOTHING` semantics alone.** The real backstop is the unique index plus the single transaction. Keep both and prove with a concurrency test.
* `SELECT ... FOR UPDATE` makes a second locker wait for the first transaction and then lock the updated row (https://www.postgresql.org/docs/current/transaction-iso.html). This supports the per-wallet serialisation in the plan.
* A partial unique index can be an `ON CONFLICT` arbiter when the statement repeats its predicate (INSERT page).

### 1.3 Can Edge Functions securely handle store verification? **CONDITIONAL YES**

* The CPU budget (2 s, async excluded) is ample for two HTTPS calls plus one ES256/RS256 signature and one short certificate-chain verification.
* A 150 s idle timeout comfortably covers store API latency; retry handling still belongs to the client/outbox.
* Needed, not yet proven: (a) OAuth service-account JWT signing for Google from Deno/WebCrypto, (b) `npm:@apple/app-store-server-library` (or hand-rolled WebCrypto) running on the Deno runtime, (c) Pub/Sub push OIDC token validation, (d) p95 latency. The existing spike list in `GEM_SHOP_BACKEND_COMPARISON.md` section 5 stays the gate; do not skip it.
* **Supporting infrastructure that IS needed:** a Google Cloud project (service account for the Play Developer API, Pub/Sub topic + push subscription for RTDN). This is Google Cloud, not Firebase; it is still a Google dependency and the owner should confirm that is acceptable alongside the "no Firebase" rule.
* **Not needed:** a separate server, queue or worker. `pg_cron` + `pg_net` cover the sweeper at this scale.

### 1.4 Corrections to the M2B docs from this section

1. **Use Supabase Auth anonymous sign-ins instead of a hand-written `refresh_tokens` table.** M2B (database doc, API `/auth/session`) designs custom token rotation and reuse detection - security-sensitive code the team does not need to own. Supabase Auth already issues and refreshes JWTs. (Rotation/reuse-detection settings were not on the pages read: confirm in the Sessions guide - UNVERIFIED.) Keep the idempotency and rate-limit ideas; drop the custom token tables.
2. **Anonymous sign-in IP limit (30/hour/IP) is a real constraint** for mobile carrier NAT: many players share an IP. Raise the limit deliberately and add CAPTCHA/attestation rather than relying on the default.
3. **Verify tokens with asymmetric signing keys and the JWKS endpoint.** Confirm the project actually uses signing keys, not the legacy HS256 secret (UNVERIFIED for a newly created project).
4. **SECURITY DEFINER functions: `search_path = ''`, private schema, explicit `REVOKE EXECUTE ... FROM PUBLIC, anon, authenticated`.** The M2B text says "pinned"; make it exactly this and add a CI test.
5. Pro is not "unlimited": the spend cap is on by default; decide whether to keep it (protects budget, can throttle service).

---

## 2. Wallet, ledger and atomicity (database level)

### 2.1 What stands
Two-bucket wallet, append-only ledger, `UNIQUE(account_id, idempotency_key)`, partial unique index per purchase credit, per-wallet `FOR UPDATE` serialisation, projection drift job. No evidence against any of these.

### 2.2 Confirmed inaccuracy: Android transaction key
Google's own guidance (https://developer.android.com/google/play/billing/security): "`purchaseToken` is globally unique and can serve as a primary key", and "**Don't use `orderId` as a unique key or for duplicate checks. Not all purchases generate one. Promo-code purchases don't.**" The M2B schema has `store_transaction_id NOT NULL` = Google `orderId` and `UNIQUE(store, store_transaction_id)`.
**Correction:** for Google the idempotency key is `purchase_token_hash` (NOT NULL for Google); `orderId` is a nullable informational column. The `ProductPurchaseV2.orderId` is documented as possibly absent (https://developers.google.com/android-publisher/api-ref/rest/v3/purchases.productsv2). Apple keeps `transactionId` (and also record `originalTransactionId`).

### 2.3 Replay and rejected-purchase handling
Google recommends: check the token has not been processed, verify with the API, check the obfuscated account id, grant only if `PURCHASED`, then acknowledge/consume immediately; for purchases the server rejects, call `Orders:refund` with revoke rather than letting it silently auto-refund (security page). Add the explicit reject-and-refund path to the Android flow (it is absent from M2B).

### 2.4 Function-level corrections
1. Take the wallet row lock **before** the purchase insert (lock order: wallet then purchase) so concurrent calls for the same account serialise first; cross-account replays still collide on the unique indexes, and a unique violation should be caught (exception block) and converted to `PURCHASE_OWNED_BY_OTHER_ACCOUNT`.
2. Document that `ON CONFLICT DO NOTHING` + re-SELECT is correct only under Read Committed and is not the sole guarantee (see 1.2).
3. A `purchase_credit` needs `entry_type`-specific CHECKs so a credit row cannot carry a negative delta.

### 2.5 Refund policy: an internal contradiction to resolve
`GEM_SHOP_SECURITY_AND_RECOVERY.md` section 6 rule 2 settles refund debt from **future earned gems**, while rule 7 says "do **not** claw back earned gems". Both cannot hold. Google's own advice for voided purchases is to "set the balance negative and limit activity until it's positive" (security page), which supports debt but says nothing about taking free earnings. **Owner decision needed:** either (a) debt is repaid only from future *purchases* (and earned gems are never touched; spending is paused until then), or (b) earned gems may repay debt. Option (a) is friendlier to a child audience; option (b) recovers value faster. LEGAL review for consumer-protection rules (UNVERIFIED).

---

## 3. Google Play Billing

### 3.1 Verified requirements (VERIFIED-DOC)

| Topic | Fact | Source |
|---|---|---|
| Consumables | Consume after granting; with a backend use `Purchases.products:consume` and check `consumptionState` first; `consumeAsync` also acknowledges. | https://developer.android.com/google/play/billing/integrate |
| Acknowledgement deadline | 3 days or Google auto-refunds and revokes; the window starts when the state becomes `PURCHASED` (not at pending). | integrate page |
| Pending purchases | Must be supported for one-time products (`enablePendingPurchases(PendingPurchasesParams...)`, no-arg form removed in 8.0); grant only on `PURCHASED`; completion arrives via the listener, `queryPurchasesAsync()` on resume, or RTDN `ONE_TIME_PRODUCT_PURCHASED` / `ONE_TIME_PRODUCT_CANCELED`. | integrate page, https://developer.android.com/google/play/billing/release-notes |
| Recovery | Call `queryPurchasesAsync()` after connect and on foreground: covers network loss after payment, device switch, pending completion. Consumed purchases are not returned: track them yourself. | integrate page, release notes |
| Server verification | `Purchases.products:get` (or `purchases.productsv2`); token is globally unique; check obfuscated account/profile id; do not grant on PENDING; a spike in CANCELED may mean entitlements were granted while pending. | security page |
| API shape | `GET .../purchases/productsv2/tokens/{token}`; `ProductPurchaseV2` has `productLineItem[]` (with `consumptionState`, `quantity`, `refundableQuantity`), `purchaseStateContext` (PURCHASED/CANCELLED/PENDING), `testPurchaseContext`, `orderId` (may be absent), `obfuscatedExternalAccountId`, `regionCode`, `acknowledgementState`. | https://developers.google.com/android-publisher/api-ref/rest/v3/purchases.productsv2 |
| RTDN | Pub/Sub push; one-time notifications `ONE_TIME_PRODUCT_PURCHASED(1)` / `_CANCELED(2)` only if enabled; `VoidedPurchaseNotification` (`purchaseToken`, `orderId`, `productType`, `refundType`); dedupe on `messageId`; notifications only signal a change - re-query the API. | https://developer.android.com/google/play/billing/rtdn-reference |
| Push authentication | OIDC JWT in `Authorization: Bearer`; validate signature (Google certs), `iss`, `aud`, `exp`, `email` and `email_verified`; token can be up to an hour old. | https://docs.cloud.google.com/pubsub/docs/authenticate-push-subscriptions |
| Voided purchases | Poll the Voided Purchases API; voided purchases with no clawback content are not returned; graduated responses recommended; negative balance acceptable. | security page |
| Library requirement | Since **2026-08-31** new apps and updates must use Billing Library **8 or later** (extension to 2026-11-01); latest is 9.1.0 (2026-06-18). | https://developer.android.com/google/play/billing/deprecation-faq , release notes |

### 3.2 Compatibility with the vendored plugin (VERIFIED-CODE)
* `addons/GodotGooglePlayBilling` v3.3.0 pulls `com.android.billingclient:billing-ktx:9.1.0` (its `export_plugin.gd`) - **meets the Aug-2026 requirement**.
* `BillingClient.gd` exposes `purchase()`, `query_purchases()`, `consume_purchase()`, `acknowledge_purchase()`, `set_obfuscated_account_id()`; the compiled plugin class contains `consumePurchase`, `setObfuscatedAccountId`, `setObfuscatedProfileId`.
* The purchase dictionary (strings in the compiled `Utils.class`) carries `purchase_token`, `order_id`, `package_name`, `product_ids`, `purchase_state`, `purchase_time`, `quantity`, `is_acknowledged`, `original_json`, `signature`. It has **no** account-identifier field; the server reads `obfuscatedExternalAccountId` from the API, so this is not a gap. Note `order_id` can be empty (see 2.2).
* **Two integration cautions for M3:** (1) Google says keep **one active `BillingClient` connection**; the gem adapter must share the connection owned by the existing `play_billing_backend.gd` (No Forced Ads) rather than open a second one. (2) `play_billing_backend._scan_purchases` auto-acknowledges only products where `StoreConfig.sells(id)` is true; gem ids are not in `StoreConfig`, so it will not touch them - keep it that way, and do not auto-acknowledge gem purchases on the client.

### 3.3 Changes to the proposed M2B purchase flow
1. Idempotency key = purchase token hash (2.2).
2. Add server-side `Orders:refund` revoke path for rejected purchases.
3. Prefer **server-side consume** (`Purchases.products:consume`) after fulfilment; the plan only used it as a "backstop" - promote it to the primary completion step, with the client `consumePurchase` as the fallback. Check `consumptionState` first.
4. Sweeper acknowledgement window is 3 days from `PURCHASED` (not from client receipt).
5. Make RTDN `ONE_TIME_PRODUCT_PURCHASED` the pending-completion trigger, dedupe by `messageId`, and authenticate Pub/Sub push by validating the OIDC token inside the function (`verify_jwt = false`, `auth: none`, own verification).
6. Test purchases: use `testPurchaseContext` to confirm test vs real; reject test purchases in production.
7. `productsv2` vs `products`: both documented; pick one in the spike. UNVERIFIED which Google recommends for new integrations.

---

## 4. Apple StoreKit

### 4.1 Verified requirements

| Topic | Fact | Source |
|---|---|---|
| Consumables not in entitlements | "Consumable Apple In-App Purchases also don't appear in the current entitlements. To get transactions for unfinished consumables, use the `unfinished` or `all` sequences." | https://developer.apple.com/tutorials/data/documentation/storekit/transaction/currententitlements.md |
| Finish | "Call `finish()` to complete a transaction after you deliver the purchased content." | .../transaction/finish().md |
| appAccountToken | A UUID that associates the transaction with a user on your own service; sent when the purchase starts; returned unchanged in the transaction. | .../transaction/appaccounttoken.md |
| Get Transaction Info | `GET /inApps/v1/transactions/{transactionId}`, all IAP types, **including transactions already finished**; response `signedTransactionInfo` (JWS). | .../appstoreserverapi/get-transaction-info.md |
| API auth | ES256 JWT, `kid`, `iss` (issuer id), `iat`, `exp` <= 60 min, `aud=appstoreconnect-v1`, `bid`; In-App Purchase key (.p8). | https://developer.apple.com/documentation/appstoreserverapi/generating-json-web-tokens-for-api-requests |
| Notifications V2 | `ONE_TIME_CHARGE` (consumable purchase), `REFUND`, `REFUND_REVERSED`, `REFUND_DECLINED`, `CONSUMPTION_REQUEST`; `REVOKE` is **Family Sharing only** (not applicable to consumables). | .../appstoreservernotifications/notificationtype.md |
| Consumption info | `CONSUMPTION_REQUEST` -> reply within **12 hours** via Send Consumption Information; **requires the customer's affirmative consent**; Apple states the developer is solely responsible for consent and the data must be disclosed in App Privacy labels. | .../appstoreserverapi/send-consumption-information-v1.md |
| Official library | `apple/app-store-server-library-node`: API client + `SignedDataVerifier` (root certificates, `enableOnlineChecks`), MIT, Node 16+. | https://github.com/apple/app-store-server-library-node |
| Review guidelines | 3.1.1: purchased in-game currency may not expire; provide a restore mechanism for restorable purchases. | https://developer.apple.com/app-store/review/guidelines/ |

UNVERIFIED (page returned only a title): the exact JWS certificate-chain rules (Apple Root CA G3 pin, leaf OID checks), the "production first, then sandbox" lookup order, and the REFUND notification's consumable semantics beyond the table above. The plan's claim about those details stays UNVERIFIED until the spike uses the official library and test vectors.

### 4.2 Corrections to M2B
* M2B said "REFUND/REVOKE -> `apply_refund()`". **`REVOKE` is Family Sharing only** and does not apply to consumables: handle `REFUND` and `REFUND_REVERSED` (re-credit when Apple reverses a refund - new case, absent from M2B) and ignore `REVOKE`.
* Add `ONE_TIME_CHARGE` as an optional server-side purchase signal (see 4.3 option B).
* `CONSUMPTION_REQUEST` is optional and needs explicit customer consent plus an App Privacy disclosure: **do not implement at launch** without a legal decision (M2B listed it as a helpful default).
* The Apple Developer Forums report that `appAccountToken` in `purchase()` can keep returning the first value (https://developer.apple.com/forums/thread/800411, SECONDARY, unresolved). Mitigation already in the plan: derive one **stable** UUID per account (never per purchase). Test on a device.

### 4.3 Existing Godot StoreKit plugin: exact gap (VERIFIED-CODE + plugin source, fetched from github.com/atlasapplications/godot-store-kit tag v1.5.0)

| Needed for secure backend verification | What the plugin v1.5.0 does | Verdict |
|---|---|---|
| Pass `appAccountToken` at purchase | `purchase(productId, options)` accepts an option dictionary with key `appAccountToken` (UUID string). BeamShift's `store_kit_backend.gd` already calls `purchase(id, [])`. | OK (needs a device test) |
| Transaction id to send to the server | Dictionary includes `id` (Int64), `originalId`, `productId`, `appAccountToken`, `purchaseDate`, `revocationDate`, `jsonRepresentation` (unsigned JSON text). | OK **if** the dictionary reaches GDScript |
| Signed JWS / environment | **No `jwsRepresentation`, no `environment` key.** | Not required: the server can fetch the signed transaction by id from the App Store Server API |
| Consumable transaction delivered to GDScript | `purchased_transactions` is emitted from `Transaction.currentEntitlements`, which **excludes consumables** (Apple doc above). `purchase_complete(status)` carries only a status integer. | **GAP - blocking** |
| Delay `finish()` until our server credited the gems | The plugin runs `updateProductStatus()` then `await transaction.finish()` itself, before `emitPurchaseComplete`, and also finishes everything arriving on `Transaction.updates`. No `finish(id)` method exists. | **GAP - blocking** (contradicts "finish only after server fulfilment") |
| Recover an interrupted purchase | No access to `Transaction.unfinished` / `all`. | **GAP - blocking** |

Consequence: with the plugin as vendored, a purchased consumable is paid, finished, and never visible to GDScript, so the client cannot present evidence to the backend. (BeamShift's current No Forced Ads IAP is a non-consumable and works because non-consumables appear in `currentEntitlements`.)

**Ways forward (owner picks; none implemented):**
* **A. Patch/fork the plugin**: emit a new signal with the transaction dictionary straight from the purchase result *before* finishing; add `finish_transaction(id)`; enumerate `Transaction.unfinished` at launch. Needs Swift + macOS CI; maintain a pinned fork. Cleanest security model.
* **B. Notification-driven fulfilment**: App Store Server Notifications V2 `ONE_TIME_CHARGE` carries the signed transaction including `appAccountToken`; the server credits the bound account without client evidence, and the client just polls the wallet after `purchase_complete`. Early finish becomes harmless. Risks (UNVERIFIED): notification latency/reliability, sandbox behaviour, and the need for a public HTTPS endpoint. A reconciliation poll is still needed.
* **C. Different plugin** (e.g. an OpenIAP-based one, SECONDARY - not evaluated): re-audit for the same four properties.
* **D. Own Swift GDExtension**: highest effort and most control.

Recommendation: A or B (or both for defence in depth), decided in a one-day iOS spike on a device. **Do not start M4 until this is chosen.**

---

## 5. Identity and account recovery

### 5.1 Verified/confirmed facts
* Supabase anonymous accounts are unrecoverable after sign-out, data clearing or device change (VERIFIED-DOC) - exactly the M2B limitation; the recommendation must therefore *add* a recovery path, not rely on anonymous alone.
* The vendored Play Games plugin exposes `request_server_side_access(server_client_id, force_refresh_token)` -> signal `server_side_access_requested(token)` (VERIFIED-CODE, `addons/GodotPlayGameServices/scripts/sign_in/sign_in_client.gd`). So the Android link spike is feasible technically; it needs an OAuth "web" client id from a Google Cloud project, and exchanging the code with Google is UNVERIFIED (not fetched). It also applies only to players aged 13+ (the age gate is VERIFIED-CODE in CLAUDE.md rules).
* Sign in with Apple identity token: iOS plugin exposes `identity_token` (VERIFIED-CODE, `tools/ios_plugin_src/README.md`); Supabase supports native `signInWithIdToken` (VERIFIED-DOC). Linking it to an existing anonymous user is **not documented** on the pages read (UNVERIFIED).
* Neither platform id is cross-platform. Play Games id: per game, 13+ only. Apple `sub`: iOS only.

### 5.2 Recommendation (proposal, owner decision): **three layers, none mandatory**
1. **Anonymous Supabase Auth account** created lazily when the player first opens the Gem Shop or a server operation is needed (no sign-in wall before play).
2. **Recovery code (child-safe, platform-neutral)** shown once after the first purchase: a high-entropy code the player can write down or screenshot; redeeming it on a new install attaches that install to the same account. No email, no third-party login, works on both platforms, works for under-13 players. Server stores only a hash, rate-limits redemption, and invalidates after use/rotation. This is the only mechanism that protects *every* paying player, including children and Android/iOS-agnostic recovery, without asking them to sign in before playing.
3. **Optional convenience linking** for 13+ players: Play Games (Android) / Sign in with Apple (iOS), where the spikes confirm feasibility.
* Reinstall/lost device with none of the above = wallet lost; the UI must say so *before* the first purchase.
* Store-side restore of consumables does not exist (consumed Android purchases are gone; Apple consumables are not restorable), so there is no "restore purchases" recovery for gems - state this plainly in the UI (Apple guideline 3.1.1 requires a restore mechanism for *restorable* purchases only).
* Account deletion: required in-app + web link if the app creates accounts (section 8). Cross-platform wallet transfer stays out of scope; a recovery code *could* enable it later - owner decision, and it weakens platform separation.
* Do not reintroduce Firebase or Google Sign-In: nothing here uses either. Play Games server-side access is not Google Sign-In but touches the same Google Cloud OAuth surface; the owner should confirm that is acceptable.

---

## 6. Wallet and migration review

### 6.1 The decisive fact: gems have never shipped
`git log -S"gem_rewarded_levels"` returns no commit, and `HEAD:scripts` has no occurrence (VERIFIED-CODE). The last tagged release (1.0.2, versionCode 10007 in `export_presets.cfg`) contains no gem wallet. **No player in the wild holds gems.** Only developer/QA saves have them. The 41,400-gem migration therefore protects against a population that does not exist unless a gem build ships *before* the server wallet does.

### 6.2 Weaknesses in the proposed migration (VERIFIED-CODE where noted)
1. **The cap is not a proven honest bound.** Reward keys are `p|<level>|<generator_version>` and `c|<id>` (VERIFIED-CODE, `save_manager.gd:404`). A level number can be rewarded once *per generator version*, so a player who resumed an older-version puzzle can hold more than one key per level. 10 x (140 + 4000) assumes one key per level; it is a typical ceiling, not a mathematical one. (Also 4000 only holds for the V6 world; `MAX_LEVEL` is 4000 in the current code.)
2. **41,400 gems is not a small loss:** at 20 gems per Hint that is 2,070 hints. A tampered save (user-editable JSON, VERIFIED-CODE) could claim the whole cap for free.
3. **Local progress can corroborate the claim and the plan does not use it.** The save also records campaign completion and `procedural_current_level` (VERIFIED-CODE). A player cannot legitimately hold a reward key for a level beyond their recorded progress.
4. **No data basis for 41,400:** BeamShift has no analytics, so there is no distribution of real player progress. The number came from the content size, not player behaviour. State this plainly.
5. **Multiple devices:** each unlinked device is a separate anonymous account and can each import its own save once; reward keys are unique per *account*, so one person with two devices can earn twice. Bounded by per-device honest earnings, not preventable without linking.
6. **Replayed first-clear rewards:** the server cannot verify the level was solved (all game logic is client-side). The key-format check blocks nonsense, not forged-but-valid keys. Accepted residual risk for free currency; keep a per-account daily cap.
7. **Interrupted migration:** safe if the whole credit is one transaction keyed by `(account_id, migration_id)`. Add: the stored response must be returned on retry even if the retry payload differs.
8. **Concurrent wallet operations:** safe with per-wallet `FOR UPDATE`; test with real concurrent clients.
9. **Refund after spending:** see 2.5 (policy contradiction).

### 6.3 Recommended migration policy (proposal)
* **Preferred (zero-cost): no migration.** Release the gem feature together with the server wallet; every server wallet starts at 0. Local dev/QA gems are discarded (document it). This removes weaknesses 1-5 entirely and needs no cap.
* **If a gem build must ship before the server:** import is *earned-only* and bounded by `min(local_gems, LEVEL_REWARD x |valid keys that are corroborated by the save's own progress|)` where corroboration means: campaign key => campaign level completed in the save; procedural key => level number < `procedural_current_level` (or equals a completed level); count at most **one key per level number**; and an absolute first-release ceiling set by the owner. Because no real player has gems yet, the ceiling can be deliberately low (a few thousand) at almost no fairness cost; 41,400 would only be justified by a tested honest-player maximum. Every imported key becomes a server claim. The ceiling is a config value, not a code constant.
* Never import into the purchased bucket (VERIFIED-CODE: no code path ever credited purchased gems).
* Local `gems` becomes a display cache after migration (as M2B proposes).

---

## 7. Offline behaviour (VERIFIED-CODE)

* **The game requires internet to play.** `InternetManager` runs a real HTTPS probe; `is_blocking()` is true before the first successful probe and after two consecutive runtime failures; `InternetBlocker` (CanvasLayer 128) pauses the SceneTree and shows INTERNET CONNECTION REQUIRED/LOST with RETRY (`scripts/managers/internet_manager.gd`, `internet_blocker.gd`). Nothing in gameplay runs while blocked. So "works offline" is false today; the realistic failure mode is *internet up, backend down* (the probe hits a generic 204 endpoint, not our backend, so the gate would not trip).
* **Works now without our backend:** play, tutorials, local saves, rewarded-ad hint/reset, No Forced Ads purchase (store-side), gem earning and spending (all local today: `award_level_gems`, `spend_gems`, VERIFIED-CODE).
* **Would require the backend after M2C/M2D:** buying gems, spending gems (server-authorised), the authoritative balance, first-clear rewards (queued in an outbox), migration, recovery code redemption.
* **Hint/Reset with gems under a server wallet:** spend must be accepted by the server first; backend unreachable => gem option disabled with a message, rewarded-ad path unchanged. This is already M2B's design and it holds up against the code (the dialog already has two independent paths).
* **Existing local saves vs server authority:** local `gems` is currently authoritative; after cut-over it must be treated as a cache. Dangerous gap: until cut-over, the local wallet can be edited, and nothing but the migration policy limits what is carried across (section 6).
* **A change to standing rules is implied:** CLAUDE.md says "NO cloud save and NO cross-platform sync" and UI text must say progress is stored on this device. A server wallet is account-linked server state; it must be explicitly allowed as an exception for the *wallet only*, with gameplay progress still local. Owner decision.
* Offline gameplay behaviour was not changed.

---

## 8. Privacy and children's policy review

**LEGAL: everything below is engineering research, not legal advice or approval.**

### 8.1 Verified requirements
| Source | Requirement relevant to the backend |
|---|---|
| Google Play Families policy (https://support.google.com/googleplay/android-developer/answer/9893335) | Privacy policy must accurately reflect data practices; disclose any personal/sensitive data collected from children incl. via SDKs; apps solely targeting children must not transmit AAID/device identifiers and must avoid `AD_ID`; solely-child-directed apps must not include unapproved APIs/SDKs; in-app purchases must clearly distinguish virtual coins from real money; no manipulative tactics to push purchases. No specific account/sign-in rule was on the page. |
| Google account deletion (https://support.google.com/googleplay/android-developer/answer/13327111) | If the app lets users create an account: in-app deletion path **and** a web link; delete associated data (all Data-safety-listed data); retention for fraud/regulatory reasons must be disclosed. "Accounts created and operated offline are not app accounts" - a server account is not offline. |
| Google Data safety (https://support.google.com/googleplay/android-developer/answer/10787469) | Account/user ids = "User IDs"; purchase history = "Financial info"; declare collection incl. SDKs; declare deletion mechanism; form reflects all versions. |
| Apple guidelines (https://developer.apple.com/app-store/review/guidelines/) | 5.1.1(v) in-app account deletion if account creation exists; Kids Category (1.3/5.1.4) forbids purchasing opportunities outside a parental gate and third-party analytics/ads - **BeamShift is explicitly not in the Kids Category** (`STORE_RELEASE.md`), so the parental-gate rule is not automatically triggered, but whether the audience still needs a gate is LEGAL/review judgment; 3.1.1 currency may not expire. |
| FTC COPPA FAQ (https://www.ftc.gov/business-guidance/resources/complying-coppa-frequently-asked-questions) | Persistent identifiers can be personal information; internal-operations exception exists (FAQ J.5-J.8 **not read**); mixed-audience services may use a neutral age screen; retention only as long as needed; Rule amended 2025 (dates **not read**). |
| India DPDP Rules 2025 (SECONDARY, e.g. https://www.scconline.com/blog/post/2025/12/26/digital-personal-data-protection-rules-2025-key-highlights/) | Children's-data obligations incl. verifiable parental consent reportedly apply from **14 May 2027**; no tracking/behavioural targeting of children. Final text not verified. |

### 8.2 Conflicts with the current published policy and rules
1. Published privacy policy and `PrivacyPolicyText` say progress is local and **no accounts exist**; CLAUDE.md "Account / platform identity rules" says "NO cloud save... no sync" and UI must say "Game progress is stored on this device". A persistent anonymous account id, purchase history and a server wallet contradict both. The policy, `PRIVACY_AUDIT.md`, Data Safety (User IDs, Financial info), App Privacy labels and the "age range is never transmitted" test all need a coordinated update *before* any server call ships.
2. The age screen deliberately classifies under-13 players; the recommended recovery code and anonymous account work for them without personal data, but whether the *server wallet itself* is acceptable for a child audience is LEGAL (COPPA, Families, DPDP, GDPR-K).
3. Play Games linking is 13+ only (the age gate already enforces this); Apple sign-in is not age-gated in code today - note when designing iOS linking.
4. The Apple Consumption-Information path needs affirmative consent and an App Privacy disclosure: leave it out.
5. Retention of ledger/purchase rows after account deletion (tombstoning) needs a documented basis and disclosed period (period is **OPEN, LEGAL**).
6. Apple/Google purchase controls for minors (parental approval, spending limits) are store features; whether BeamShift additionally needs a gate/confirmation is **LEGAL/review judgement, not verified here**.

### 8.3 Items requiring counsel (not engineering decisions)
Children's-data legality of a server wallet for the whole audience; DPA/data-processing agreement and data residency with the backend vendor (not researched); retention period; account-deletion scope; whether a parental gate is advisable; refund-debt rules in consumer law; Data Safety / App Privacy answers; DPDP applicability.

---

## 9. Infrastructure cost (VERIFIED-DOC base, estimates marked)

| Item | Monthly USD | Basis |
|---|---:|---|
| Supabase Pro (prod) | 25 | pricing page (includes 100 K MAU, 8 GB disk, 2 M invocations, 7-day daily backups) |
| Supabase staging (Free) | 0 | pauses after 1 week of inactivity; no backups - export with CLI |
| Google Cloud (service account, Pub/Sub for RTDN) | ~0 | at this volume; UNVERIFIED quota detail |
| Monitoring/uptime (free tier) | 0-10 | estimate |
| PITR add-on (not recommended at launch) | +100 | pricing/backups pages; needs >= Small compute |
| Apple/Google developer accounts | already paid | |
| **Launch total** | **~25-35** | unchanged from M2B; now anchored to verified Pro price |

Notes: Edge Function invocations at 10^3-10^5 MAU stay far below 2 M; overage $2 per million. The spend cap on Pro can throttle service if exceeded - decide deliberately. Compute size beyond the base is not on the pricing page read; UNVERIFIED whether the base plan's compute is enough for the sweeper plus concurrency.

---

## 10. Risk register

| ID | Risk | Likelihood | Impact | Mitigation / owner |
|---|---|---|---|---|
| R1 | iOS plugin cannot deliver/finish consumables safely | Certain (as-is) | Blocks iOS | Plugin patch or notification-driven fulfilment spike (section 4.3) |
| R2 | Edge runtime cannot run Apple/Google crypto | Medium | Forces Option C | M2C spike gate; fallback = Node on Cloud Run/Fly + Postgres |
| R3 | Privacy/legal review rejects server wallet for child audience | Medium | Blocks feature | Counsel before M2C; recovery-code design collects no personal data |
| R4 | Players lose wallet (anonymous-only) | High (by design) | Support load, bad reviews | Recovery code + pre-purchase warning + optional link |
| R5 | Android: Google dedupes on token; `orderId` empty | Certain if unfixed | Duplicate/blocked credits | Key on token hash (2.2) |
| R6 | Pending/unacknowledged purchase auto-refunded after 3 days | Medium | Lost sales | Server ack/consume + sweeper + RTDN |
| R7 | Refund after spending creates debt; policy conflict | Medium | Support/legal | Resolve 2.5 before M2C |
| R8 | Tampered save migration | Low (no shipped gems) | Free currency | No migration or corroborated tiny ceiling (6.3) |
| R9 | Anonymous-account farming (30/h/IP default, mobile NAT) | Medium | Free gems, false throttling | CAPTCHA/attestation, tuned limits, per-account caps |
| R10 | RLS/grant misconfiguration exposes wallet | Medium | Critical | Deny-all + revoke grants + pgTAP in CI |
| R11 | Apple `appAccountToken` quirk (forum thread) | Low-Med | Wrong-account binding | Stable per-account UUID; device test |
| R12 | Sole reliance on Supabase availability | Low | Shop down | Gameplay + ad path unaffected |
| R13 | Adding Google Cloud conflicts with "no Google/Firebase" intent | Low | Policy | Owner confirmation |
| R14 | Price/commission assumptions wrong | Medium | Revenue | Re-check consoles at product registration (all UNVERIFIED) |
| R15 | Single developer operating payments/support | Medium | Operational | Runbooks, alerts, kill switches (already in plan) |

---

## 11. Decisions that need the owner (none finally approved)

1. Continue to the M2C **spike** on Supabase (CONDITIONAL GO) vs. choose Custom now.
2. Resolve the iOS plugin gap: patch (A), notification-driven (B), other (C/D) - or ship Android-only first.
3. Identity: anonymous + recovery code + optional link; confirm no mandatory sign-in; confirm Google Cloud usage.
4. Exception to "no cloud/sync" for the wallet only, and the matching policy/UI wording.
5. Migration: "no migration" (recommended) or corroborated ceiling.
6. Refund-debt policy (2.5) and spend order.
7. Legal review scope and who owns the policy rewrite; retention period.
8. Whether to use Pro spend cap; whether to add attestation (Play Integrity / App Attest) at launch.

## 12. Verdict

**CONDITIONAL GO** to proceed to a bounded M2C *backend spike* (no real money, no client purchase code) provided: owner answers items 1-4 above; counsel is engaged in parallel; and the spike's exit criteria (Google sandbox verify, Apple library on Edge runtime, 50-way concurrent fulfil, RLS deny-all test) pass. **NO-GO** for building purchase code (M3/M4) before the M2B docs carry the corrections in this report, the iOS gap is resolved, and the legal/privacy gate is cleared. **BLOCKED** items: iOS client evidence path (R1) and publication-readiness of the privacy position (criterion 10).

## 13. Source list (all fetched 2026-10-14)

Supabase: functions/limits, functions/dependencies, functions/secrets, functions/auth, functions/schedule-functions, auth/jwts, auth/auth-anonymous, auth/rate-limits, auth/social-login/auth-apple, database/postgres/row-level-security, platform/backups, pricing (all under https://supabase.com/docs/guides/... and https://supabase.com/pricing).
PostgreSQL: https://www.postgresql.org/docs/current/sql-insert.html , https://www.postgresql.org/docs/current/transaction-iso.html .
Google: https://developer.android.com/google/play/billing/integrate , /billing/security , /billing/rtdn-reference , /billing/release-notes , /billing/deprecation-faq ; https://developers.google.com/android-publisher/api-ref/rest/v3/purchases.products/get , .../purchases.productsv2 ; https://docs.cloud.google.com/pubsub/docs/authenticate-push-subscriptions ; https://support.google.com/googleplay/android-developer/answer/9893335 , /13327111 , /10787469 .
Apple: developer.apple.com/tutorials/data/documentation/ storekit/transaction/{currententitlements,finish(),appaccounttoken}.md , appstoreserverapi/{get-transaction-info,send-consumption-information-v1}.md , appstoreservernotifications/notificationtype.md ; https://developer.apple.com/documentation/appstoreserverapi/generating-json-web-tokens-for-api-requests ; https://developer.apple.com/app-store/review/guidelines/ ; https://github.com/apple/app-store-server-library-node ; plugin source https://github.com/atlasapplications/godot-store-kit (tag v1.5.0, `GodotStoreKit.swift`, `StoreKitUtilities.swift`).
Regulatory: https://www.ftc.gov/business-guidance/resources/complying-coppa-frequently-asked-questions ; DPDP via search snippets (SECONDARY).
Repo: `addons/GodotGooglePlayBilling/**`, `addons/GodotPlayGameServices/scripts/sign_in/sign_in_client.gd`, `scripts/store/*`, `scripts/managers/{save_manager,internet_manager,internet_blocker}.gd`, `scripts/gameplay/game.gd`, `export_presets.cfg`, `.github/workflows/release.yml`, `RELEASE_READINESS_IOS.md`.
