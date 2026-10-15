# Gem Shop M2B - Secure Backend Architecture (PLANNING ONLY)

Date: 2026-10-14 - Branch `dev_abhilas` - Decision record: `DECISIONS.md` D143 (all choices are PROPOSALS until the owner approves).
Nothing in this milestone was implemented, deployed, registered, built or committed.

Companion docs: [backend comparison](GEM_SHOP_BACKEND_COMPARISON.md) - [database](GEM_SHOP_DATABASE_DESIGN.md) - [API](GEM_SHOP_API_CONTRACT.md) - [security and recovery](GEM_SHOP_SECURITY_AND_RECOVERY.md) - [roadmap](GEM_SHOP_IMPLEMENTATION_ROADMAP.md).

Labels used everywhere: **[CONFIRMED]** = read in this repo today. **[RECOMMENDED]** = my proposal. **[UNVERIFIED]** = external fact (price, store API detail, policy) from memory; official docs were NOT fetched in this pass and must be re-checked before M2C/M3/M4. **[OPEN]** = needs an owner decision.

> **Verification update (2026-10-14, D144):** external facts were re-checked against official docs in `GEM_SHOP_M2B_VERIFICATION_REPORT.md`. Confirmed corrections: Google idempotency key is the purchase token (not `orderId`); Apple `REVOKE` is Family-Sharing-only; prefer Supabase Auth anonymous sign-ins over custom token tables (3.3, 3.5); the vendored StoreKit plugin cannot deliver or defer-finish consumables (iOS BLOCKED until patched or notification-driven); the 41,400 migration cap is not a proven bound and gems have never shipped, so "no migration" is preferred; add a platform-neutral recovery code (3.4). **All remaining choices are still PROPOSALS.** Items labelled [UNVERIFIED] below are superseded by the report where it says VERIFIED.

---

## 1. Current implementation (confirmed)

| Area | Fact |
|---|---|
| Wallet | `SaveManager.gems` (int, clamped to `GemEconomy.MAX_BALANCE`), written only by `award_level_gems(key, amount)` (once per key, ever, via `gem_rewarded_levels`) and `spend_gems(cost)` (rolled back if the save write fails). Local file `user://savegame.json`, tmp/verify/backup writer (D131). |
| Economy numbers | `GemEconomy`: `LEVEL_REWARD=10`, `HINT_COST=20`, `RESET_COST=30`. Gems only exist where a Reset already needed an ad; No Forced Ads, tutorials, campaign, QA and desktop stay free. NEW GAME preserves wallet + reward ledger (anti-farming). |
| Purchase pipeline (M2A) | `GemPurchaseCoordinator` (11-state machine, not an autoload), `GemStoreAdapter` (+Android/iOS disabled stubs, Windows mock), `GemPurchaseVerifier` (`is_authoritative()==false`, answers RETRYABLE), `GemDeliverySink` (`is_enabled()==false`, `DISABLED`), `GemTransactionLedger` (in-memory, hash-only proof), `GemPackCatalog` (`gems_for()` is the only quantity source, `STORE_REGISTERED=false`). No code in the pipeline may reference `SaveManager`/`StoreManager`/`AdManager`/HTTP (source-scan test). |
| No Forced Ads IAP | `StoreManager` autoload + `StoreConfig.NO_FORCED_ADS` + `play_billing_backend.gd` / `store_kit_backend.gd`, entitlement in `SaveManager.entitlements`. Completely separate from the gem pipeline. Untouched by this plan. |
| Identity | `PlatformAccount` autoload: Android = Play Games (only after the age screen says 13+: `AgeGroup.play_games_allowed`), iOS = Sign in with Apple (flag + name only in `user://platform_account.json`, tokens never stored), desktop = none. Optional; failure never blocks play. **No backend, no server session, no account id exists.** |
| Connectivity | Internet is MANDATORY: `InternetBlocker` pauses the SceneTree when the probe fails. Practical consequence: today the game is **not playable offline**, so "offline gameplay" is a short-outage/flaky-network concern, not a design mode. |
| Audience | `AdConfig.CHILD_DIRECTED=true` for every player; age range is local-only, never transmitted (test-enforced). Privacy policy currently states progress is local-only and no accounts exist. |
| Banned | Firebase, Google Sign-In, cloud save, sync (CLAUDE.md "Account / platform identity rules"). |
| CI | One `release.yml`; `tools/ci/stamp_store_config.sh` injects secrets. No backend deploy lane exists. |

**Reusable without touching No Forced Ads:** the whole M2A gem pipeline (it is already store-agnostic and verifier-pluggable), `GemPackCatalog`, `GemPurchaseState`, the adapter seam, the idempotency idea of the ledger, `InternetManager` for backend reachability. **Needs replacing/extending:** `GemPurchaseVerifier` (real HTTPS implementation), `GemDeliverySink` (server-wallet implementation, no longer an "atomic local save"), `GemTransactionLedger` (becomes a client-side cache/outbox; the server ledger is the truth).

Git working tree at planning time: branch `dev_abhilas`, 112 changed/untracked entries, all pre-existing uncommitted work (Gem Shop M1/M2A, HUD, etc.). This milestone only ADDED `docs/GEM_SHOP_*.md` and appended to five tracked docs.

---

## 2. Recommendations at a glance

| Question | Recommendation |
|---|---|
| Backend | **Supabase** (managed Postgres + Edge Functions), Pro plan for production. Detail: comparison doc. |
| Identity | **Server-issued anonymous account created automatically on first purchase/sync, optional linking** to Play Games (13+, Android) and Sign in with Apple (iOS). Separate Android/iOS wallets by default; optional explicit link-code later. |
| Wallet | **Server-authoritative, two buckets (earned, purchased) shown as one number.** Spend earned first. |
| Offline | Server is the truth, client keeps a cached balance and an **idempotent operation outbox**. Spending needs the server; earning never blocks. |
| Verification | Client evidence -> our backend -> Google Play Developer API / App Store Server API -> atomic DB fulfilment -> only then consume/finish. |
| Invariant | Enforced by `UNIQUE` constraints + one transaction-scoped SQL function, not by application checks. |
| Migration | One-time, earned-only, capped by `min(local_gems, 10 x valid reward keys)`; imported keys become server-side claimed rewards. Never paid. |
| Refunds | Claw back from the purchased bucket; remainder becomes visible "gem debt" settled from future earnings; gameplay never blocked; repeat abusers lose *purchasing*, not play. |
| Catalog | Keep the four packs; revisit before store registration (section 9). |

---

## 3. Account and identity design

### 3.1 Why identity is needed at all
A consumable balance that must survive reinstall/device change and resist a hand-edited save needs a server-side owner. The store tells us *a purchase happened*; it does not tell us *whose wallet* gets the gems unless we bind it.

### 3.2 Options evaluated

| Option | Friction | Recovery | Child-safe | Verdict |
|---|---|---|---|---|
| Play Games id only | Low (Android 13+) | Android devices of same Google account | **No**: UNKNOWN/CHILD never initialise Play Games (confirmed rule) | Cannot be the only identity |
| Sign in with Apple only | Low on iOS | Apple ID across iOS devices | Apple sign-in not age-gated in code today | iOS-only |
| Anonymous server account only | None | **None** after reinstall / device loss | Yes | Required as the base layer |
| Mandatory email/social login | High | Good | Poor for a child audience | Rejected |
| **Anonymous base + optional Play Games / Apple link** | Near zero | Available when linked | Yes | **Recommended** |

### 3.3 Recommended design
1. First time the player opens the Gem Shop or a wallet sync is needed, the client calls `POST /v1/auth/session` with an install-generated random `device_id`. The server creates an **anonymous account** and returns an access token (short-lived JWT, ~15 min) plus a **rotating refresh token** (hashed server-side, reuse detection revokes the family).
2. Tokens are stored in `user://` (Godot has no hardware keystore API; **[OPEN]** evaluate a platform secure-storage plugin). A stolen refresh token is revocable and cannot move money; the worst case is access to that player's gem balance.
3. **Link (Android, 13+ only):** client obtains a Play Games server-side access code (`requestServerSideAccess`-style flow **[UNVERIFIED]** whether the installed `GodotPlayGameServices` plugin exposes it - M2C spike), backend exchanges it with Google and stores the player id as an identity. **Link (iOS):** client sends the Sign in with Apple `identityToken`; backend verifies the JWT against Apple's JWKS (`iss`, `aud` = bundle id, `exp`, nonce) and stores the stable `sub`.
4. Linking to an identity already attached to another account triggers **merge-or-refuse**: default refuse and offer "restore that account" (switch the session) so two wallets are never silently combined. A real merge (add buckets) is a support action.
5. Bind store purchases to the account: Google `obfuscatedExternalAccountId` (hash of account id) and Apple `appAccountToken` (UUID derived from account id) are set at purchase time; the server rejects evidence whose binding does not match the calling account, which defeats "claim someone else's receipt".

### 3.4 Explicit limitations (must be disclosed to the owner)
* **Play Games id** is per-game and only exists for 13+ players who chose to sign in; it does not exist for the child age groups, and it is not a cross-platform id.
* **Apple `sub`** is stable per Apple ID + team but unrelated to any Google identity.
* **There is no automatic Android<->iOS wallet recovery.** The project's current rule ("Android and iOS progression are separate by design") stays; a cross-platform *link code* (single-use, 10 minute, shown on device A and entered on B) is a possible later feature, **[OPEN]**.
* An **anonymous, unlinked** account is lost on uninstall/device loss. Mitigations: prompt to link after the first purchase ("protect your gems"), and a support path that re-attaches a verified store order id **[OPEN]**: Google Play does not give developers a proof of "who owns this order" beyond what we recorded, so this is a manual, audited process.
* Reinstall on the same device without linking: the new install has no `device_id`/refresh token. Same limitation.

### 3.5 Token lifecycle
Access 15 min; refresh 60 days sliding, rotated on every use; reuse of an old refresh token revokes the family and forces a new session (anonymous accounts then cannot be re-entered unless linked - accepted). Sessions are tied to `account_id`, not to a device; a `devices` table records installs for abuse analytics only.

### 3.6 Account deletion
In-app (Settings) and web-form path (**required by store policy for apps with account creation [UNVERIFIED]**, Apple 5.1.1(v) already tracked in CLAUDE.md). Deletion: revoke sessions, delete identities and PII, anonymise `store_purchases`/`wallet_ledger` (account_id set to a tombstone id) because financial/audit records have a retention duty **[OPEN: confirm period with counsel]**. Local progress is unaffected.

### 3.7 Privacy / compliance impact (must precede any rollout)
Introducing a server and a persistent anonymous id contradicts the current privacy text ("no accounts", "stored on this device"). Required in the same change as M2C: `PrivacyPolicyText` + regenerated HTML, `PRIVACY_AUDIT.md`, Play Data Safety (user ids, purchase history), App Privacy labels, and a Families-programme/COPPA review for a child-directed audience **[OPEN, legal]**. Also review whether IAP in a child-directed app needs a parental gate / purchase confirmation **[UNVERIFIED]**.

---

## 4. Wallet architecture

### 4.1 Models compared

| | 1. Unified server balance | 2. Earned + purchased buckets, one display | 3. Hybrid (local earned, server purchased) |
|---|---|---|---|
| Refund clawback | Cannot tell which gems were paid; clawback is arbitrary | **Exact** (debit only the purchased bucket) | Exact for paid |
| Accounting / audit | Simple | Clean, separates free vs paid money (useful for taxes and consumer-law "paid virtual currency" rules **[UNVERIFIED]**) | Two stores of truth |
| Tamper resistance | Server | Server | Local earned bucket stays editable -> spends cross two systems, races |
| Complexity | Lowest | Moderate | Highest (cross-store atomic spend impossible) |
| Offline | Outbox | Outbox | Natural for earned |

**Recommendation: Model 2.** Hybrid is rejected because a spend that needs both buckets cannot be atomic across a local file and a server, which re-creates the exact local-trust problem we are leaving. Model 1 is rejected because refund handling becomes guesswork.

### 4.2 Rules
* Server holds `earned_balance` and `purchased_balance` (both >= 0 except the refund-debt rule below). UI shows `earned + purchased` as the single "gems" number; the Gem Shop never exposes the split (support screen may).
* **Spend order: earned first, then purchased.** Reason: it leaves purchased gems intact for later clawback (fewer negative balances), and it spends free currency before paid, which is the conventional consumer-friendly interpretation. **[OPEN]**: if counsel says paid-first is required in a jurisdiction, flip one constant; the schema supports both.
* Every change is an **append-only ledger entry** (`wallet_ledger`) with a signed amount per bucket and a unique idempotency key; the balances are a cached projection updated in the same transaction.
* Existing rules preserved: +10 per eligible first clear (once ever per reward key), Hint 20, Reset 30, free Reset rules, No Forced Ads unchanged. Prices stay in `GemEconomy` on the client **and** are echoed by the server as `gem_costs` in the config endpoint; the server enforces an allow-list of spend reasons (`hint`, `reset`) with exactly those amounts, so a hacked client cannot spend a different amount. **[OPEN]** how to keep client and server price tables in lock-step during economy changes (recommend: server returns the table; client displays server prices).
* First-clear rewards: client submits `{reward_key}`; server grants `LEVEL_REWARD` once per `(account, reward_key)`. The server cannot verify that the level was actually solved (game logic is client-side). Mitigations: key-format and range validation (`p|level|gen_version` with level 1-4000 and a known version, `c|1-140`), per-account rate limit, daily cap. Residual risk accepted: it only inflates *earned* gems, which have no cash value and only buy hints/resets that are already free-ish via ads.

### 4.3 Offline behaviour (policy)
Because the app already hard-blocks without internet, there is no new loss of functionality, but the design must tolerate short drops:
* The client keeps a **cached balance** (display only) and an **outbox** of pending operations, each with a client-generated UUID idempotency key (survives crash).
* **Earning offline**: rewards queue and are shown optimistically ("pending +10"); they apply when the server accepts them. Never lost, never doubled (unique key).
* **Spending**: requires server acceptance **before** the Hint/Reset is granted. If the server is unreachable the gem option is disabled with a clear message; the **rewarded-ad path stays available** exactly as today. No silent feature removal: free play, tutorials and the ad alternative are unchanged.
* If the internet gate is later relaxed (not planned), earn-offline still works via the outbox, and spend-offline stays server-gated by design.
* Server unreachable at launch: show cached balance, mark "syncing".

### 4.4 Multiple devices
Wallet is per account; every operation is serialised by a row lock on the wallet; the client always renders the server's returned balance. Two devices spending the same last 30 gems: one succeeds, the other gets `INSUFFICIENT_GEMS` with the fresh balance. Unlinked second device = different account (limitation in 3.4).

---

## 5. Migration of the existing local wallet

Facts: every local gem so far was **earned** (no purchase can ever have credited gems: M2A has no crediting path). Local `gems` can therefore never legitimately exceed `10 x len(gem_rewarded_levels)`. Save is user-editable; backups restore stale values; NEW GAME preserves both fields.

### 5.1 Policy (recommended): one-time, earned-only, capped, key-based
1. Client sends `{local_gems, reward_keys[]}` once the account exists and the migration feature flag is on.
2. Server validates every key (format, version, range). Only keys **not already claimed** for this account are imported (inserted into `reward_claims`, unique `(account_id, reward_key)`).
3. Credit = `min(local_gems, LEVEL_REWARD x new_valid_keys, MIGRATION_CAP)` into the **earned** bucket. `MIGRATION_CAP` = 41,400 (10 x (140 campaign + 4000 procedural) levels), a hard ceiling no honest save can exceed.
4. The migration is recorded in `migrations` with a unique `(account_id, migration_id)` and a payload hash; a repeat call returns the stored result (idempotent). Interrupted migration: the whole thing is one DB transaction - it either committed (retry returns the same result) or it did not (retry runs it).
5. Different devices with different saves: each may run once for its **own account**; since reward keys are unique per account, a second device can only add keys the first did not claim, and the min() with its own `local_gems` bounds the credit. Cross-account farming (many anonymous accounts each claiming a cap) is limited by anonymous-account creation rate limits and, if needed, an attestation requirement **[OPEN]**.
6. After success the client marks `wallet_migrated=true`; **the local `gems` value is thereafter a cache** of the server balance; the local reward ledger remains as an advisory dedupe (server decides).

### 5.2 Fairness vs fraud
A tampered save can claim up to the cap of free earned gems - an accepted, bounded loss (no cash value; the only sinks are hints/resets). Honest players lose nothing: an honest save is always <= the formula. Players with a restored old backup simply get the lower number. Alternatives considered: *no migration* (punishes real players); *full trust of local balance* (rejected by the owner constraint); *recompute from progress* (`campaign_*`/procedural completion flags would be a better proof than the gem ledger - **[OPEN]** M2D should check whether completion data can corroborate reward keys cheaply).

### 5.3 Not in M2B
No migration code, no save-schema change. Future schema additions (M2D): `wallet_account_id`-free by design (the account id lives in a separate small file, not the save, so NEW GAME and corrupt-save recovery cannot change identity), `wallet_migrated`, outbox.

---

## 6. Purchase verification (summary; detail in the security doc)

Trust boundary: Godot (untrusted) | our backend (trusted) | Google / Apple (authoritative for "was it paid").
* Evidence from the client is a **claim**. The backend re-fetches the truth from the store with server credentials; the client holds none.
* Android: purchase token -> Google Play Developer API (`purchases.products` / `productsv2` **[UNVERIFIED which one to use in 2026]**), checks `packageName`, `productId`, `purchaseState`, `consumptionState`, account binding, quantity, `orderId`.
* iOS: signed transaction (JWS) -> verify the x5c chain to Apple Root CA G3 locally **and** call the App Store Server API transaction lookup; check `bundleId`, `productId`, `environment`, `appAccountToken`, `revocationDate`, `transactionId`.
* Then the **fulfilment SQL function** (database doc) inserts the purchase and ledger entry atomically; only after it commits does the client consume (Android) / finish (iOS). Pending purchases never fulfil.
* Client-side change: only `GemPurchaseVerifier` (real, `is_authoritative()==true`) and a server-wallet `GemDeliverySink` are added; the coordinator, state machine and adapter seam are reused as-is. The coordinator's rule "deliver only for the same product + transaction" is kept: the server response echoes both.

## 7. Ledger guarantees (summary)
`store_purchases` has `UNIQUE(store, store_transaction_id)` (and `UNIQUE(store, purchase_token_hash)` on Android); `wallet_ledger` has a partial `UNIQUE(purchase_id) WHERE entry_type='purchase_credit'` and `UNIQUE(account_id, idempotency_key)`. Fulfilment is one function executed in one transaction with the wallet row locked. **A store transaction can produce at most one durable gem credit because the second insert violates a unique index and rolls back, regardless of how many requests, retries or servers race.** See the database doc for proof sketches.

## 8. Refund summary
Refund/void notification -> `refund_records` row (unique per store event) + ledger debit of the purchased bucket by up to the credited gems; shortfall becomes `debt` offset by future earned gems; gameplay is never blocked; repeated refunds trigger review and purchase suspension only. Full policy in the security doc.

## 9. Product catalog review (all PROVISIONAL)

Proposed: 100 gems/Rs 29, 300/Rs 79, 750/Rs 179, 1,600/Rs 349. Prices are tax-inclusive in India **[UNVERIFIED]**; Apple prices must be real tier points **[UNVERIFIED which Indian tiers exist at exactly these values]**.

| Pack | Gems | Price | Rs/gem | Discount vs Starter | Hints (20) | Resets (30) | Levels of earning (10 each) |
|---|---:|---:|---:|---:|---:|---:|---:|
| Starter | 100 | 29 | 0.290 | - | 5 | 3.3 | 10 |
| Explorer | 300 | 79 | 0.263 | 9.2% | 15 | 10 | 30 |
| Power | 750 | 179 | 0.239 | 17.7% | 37.5 | 25 | 75 |
| Mega | 1,600 | 349 | 0.218 | 24.8% | 80 | 53.3 | 160 |

Cost of one Hint: Rs 5.8 (Starter) to Rs 4.4 (Mega); one Reset: Rs 8.7 to Rs 6.5.

Analysis:
* **Progression** is monotonic and sensible; the step between tiers (~3x, ~2.5x, ~2.1x gems for ~2.7x, 2.3x, 1.9x price) is smooth. 
* **Earning comparison**: 10 gems per first clear means Starter = 10 level clears of free earning. A player who clears ~10 new levels a day earns a Hint every two clears; paid packs mainly buy *speed*, not access. That is healthy for a puzzle game and matches "no pay-to-win" - but it also means demand may be modest; with only two sinks (Hint, Reset) even Mega (80 hints) is a very large stockpile. **No whale protection is needed for gameplay balance, but spending limits matter for a child audience** (confirmation step, possibly parental gate **[OPEN]**).
* **Commission**: assume 15% (small-developer programmes **[UNVERIFIED eligibility]**) to 30%; net on Rs 29 is roughly Rs 20-25 before India GST handling **[UNVERIFIED]**. Store minimum/maximum price rules and rounding on local currency mean the Starter pack is the least margin-resilient.
* **Regional pricing**: do not hard-code Rs; use per-country price tables in the consoles (Google lets you set per-region prices; Apple uses tiers/equalisation). The in-game price text always comes from the store (`localized_price`).
* **Recommendation**: retain ids and gem quantities; they are stable and cheap to keep. Re-evaluate **Starter** (consider 120 gems or Rs 39) only after real telemetry-free feedback (no analytics exist). Do not add bonus/discount/crossed-out claims (rule from M1). Keep all prices provisional until the owner approves. **Product ids are immutable once created in either store** (StoreConfig rule) - approve ids deliberately; consider whether `beamshift_gems_100` style names that embed the quantity are wise if quantities ever change (recommend keeping the names but treating them as opaque keys; the server catalog is the quantity source).
* **Server catalog**: product id -> gems lives in the backend config (`products` table) **and** `GemPackCatalog`; a CI/test check compares them (M2C).

## 10. Decisions requiring owner approval (also listed in the final report)
1. Backend = Supabase Pro (vs custom, vs Firebase which needs the ban lifted).
2. Anonymous-first identity with optional Play Games / Apple linking; separate platform wallets.
3. Two-bucket server-authoritative wallet; earned-first spend order.
4. Migration policy (earned-only, capped, key-validated).
5. Refund policy (clawback, debt, no gameplay block).
6. Privacy/legal review and policy rewrite owner (child-directed audience, Data Safety, account deletion).
7. Catalog approval and store product creation timing (M3/M4 prerequisite).
8. Hardening level at launch (Play Integrity / App Attest now or later), secure token storage.
9. Support tooling and who operates it; budget for ~USD 25-40/month.
