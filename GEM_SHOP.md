# Gem Shop (Milestone M1 - UI and Windows purchase simulation)

Status: M1 implemented 2026-10-14 (uncommitted, no build). **No real payment, no purchased-gem delivery.**
Android/iPhone verification is pending (nothing was built or run on a device).

## What M1 is

A responsive Gem Shop screen with three entry points and a safe UI-only mock checkout on Windows. The shop
reads the one wallet (`SaveManager.gems`) and never writes it. Billing is behind a seam
(`GemPurchaseBackend`) so M3/M4 can plug in Google Play Billing / StoreKit without touching the UI.

## Files

| File | Role |
|---|---|
| `scripts/ui/gem_shop.gd` (`GemShop`) | Full-screen modal. `GemShop.open(parent)` is the only way in (refuses a second instance and the connectivity gate). Header (Back + GEM SHOP), balance panel (`GemIcon` + `SaveManager.gems`, follows `gems_changed`), four `GemPackCard`s, notice line, footnote, and the mock-checkout / message overlay. `request_back()` = Back/Escape (cancels an open mock checkout first, then dismisses a message, then closes). Emits `closed`. |
| `scripts/ui/gem_pack_card.gd` | One pack card (whole card is the touch target). Orange edge = badged pack. |
| `scripts/ui/gem_plus_button.gd` | HUD "+" next to the gem balance (64x50 hit area, 40 px glyph). Only interactive child of `GemBalanceChip`; the chip itself stays input-transparent. |
| `scripts/ui/shop_menu_button.gd` | Main Menu SHOP button (native drawn, orange accent, gem icon). |
| `scripts/store/gem_pack_catalog.gd` | Proposed packs. **Not** in `StoreConfig` on purpose (StoreManager would query them). |
| `scripts/store/gem_purchase_backend.gd` | Billing seam (signals `purchase_pending/cancelled/failed`, `localized_price()`, `purchase()`), and `create(os_name)` factory. **No "completed" signal and no wallet access.** |
| `..._backend_sim.gd` | Windows-only mock. Extra `simulated_result` signal, shown as text only. |
| `..._backend_unavailable.gd` | Every other platform: purchase fails safely ("not available yet"). |
| `scripts/ui/hint_ad_dialog.gd` | Gained GET GEMS (visible only while the balance is short), `set_suspended()`, `refresh_balance()`. |
| `scripts/gameplay/game.gd` | `_open_gem_shop(source)`, `_on_gem_shop_closed()`, Back routing, guards. |
| `scripts/ui/main_menu.gd` | `_build_shop_button()`, `_open_shop()`, Back routing. |
| `tools/tests/cases/test_gem_shop.gd` | 18 tests. |

## Entry points and navigation

* **Gameplay -> Shop -> Gameplay**: HUD "+" -> `GemShop` added as the last child of `game.tscn`'s root. The
  dim and root are `MOUSE_FILTER_STOP`, so no tap reaches the board/HUD; `_on_hint_pressed`, `_request_reset`,
  `_open_tile_info`, `_on_pause_pressed` also refuse while it is open. Board, moves, hint state untouched.
* **Main Menu -> Shop -> Main Menu**: SHOP under TUTORIALS (all existing buttons/footer preserved).
* **Hint/Reset dialog -> GET GEMS -> Shop -> same dialog**: the dialog is *suspended* (hidden, input-dead) and kept
  alive; on close it is shown again and only its displayed balance is refreshed. Nothing is retried or spent
  automatically; WATCH AD still works. Costs unchanged (Hint 20, Reset 30).
* Android Back / Escape: shop first (`game.gd._notification`, `main_menu.gd._notification`, `GemShop._input`).
  Every path refuses under `InternetManager.is_blocking()`.

## Catalog (PROPOSED - not approved, not configured in any store)

| Product id | Gems | Reference price (placeholder) |
|---|---:|---:|
| `beamshift_gems_100` Starter | 100 | 29 |
| `beamshift_gems_300` Explorer | 300 | 79 |
| `beamshift_gems_750` Power (POPULAR) | 750 | 179 |
| `beamshift_gems_1600` Mega (BEST VALUE) | 1,600 | 349 |

## Placeholder pricing policy

Prices are display-only text in the catalog, never read by logic. Every card shows "SAMPLE PRICE" and the footnote
says final prices come from the store. `GemPurchaseBackend.localized_price(id)` returns `""` in M1; when it returns a
store string the card shows it and drops the "SAMPLE" mark (M3/M4). No discounts, crossed-out prices or per-gem
claims. POPULAR / BEST VALUE are shop-design labels.

## Windows simulation

Pack tap -> MOCK CHECKOUT (DEV ONLY - NOT A REAL PURCHASE) -> SIMULATE SUCCESS or CANCEL -> message. SIMULATE SUCCESS
adds **no** gems, writes **no** save, touches **no** StoreManager/AdManager and emits only the sim-specific
`simulated_result` (no production completion callback exists). Selection is `GemPurchaseBackend.create(OS.get_name())`:
only `"Windows"` gets the sim; Android, iOS and other desktops get the unavailable backend, which has no simulation
controls at all. Tests inject the OS name to prove it.

## Deliberately NOT done (later milestones)

* M2: decide/approve packs, prices, ids; Play Console / App Store Connect product setup.
* M3: Google Play Billing consumable products + localized prices; M4: StoreKit consumables.
* Later: transaction verification / fraud protection, acknowledge/consume, **exactly-once gem delivery**
  (purchase ledger in the save), recovery of unfinished transactions after a crash, cross-device recovery,
  refunds/revocation policy, privacy policy + Data safety updates for purchases, economy balance review.
* No new save schema or purchase ledger was added.

## Verification

See `TEST_PLAN.md` ("Gem Shop M1"). Screenshots (Windows, rendered): 720x1280, 540x1200 (=1080x2400),
540x960 (=1080x1920) of shop-from-menu, shop-from-gameplay, shop-from-Hint, packs, mock checkout, success,
cancel, mobile-unavailable and the HUD "+". The display here is shorter than 1920 px, so 1080x1920 is rendered at
half scale (identical logical canvas). Real touch/device behaviour: MANUAL TEST REQUIRED (Android/iPhone).


---

# Milestone M2A - Secure purchase architecture (D142, 2026-10-14, uncommitted)

Status: implemented, tested with test doubles. **No real billing, no store product registered, no purchased-gem
crediting, no production wallet path.** The shop looks and behaves as in M1; underneath, taps now go through a
purchase coordinator that is ready for M3 (Android) / M4 (iOS) but refuses to deliver anything until a trusted
verifier AND an enabled delivery sink exist.

## Pipeline

```
Gem Shop UI --request_purchase--> GemPurchaseCoordinator --purchase--> GemStoreAdapter (Android | iOS | Windows mock | disabled)
                                          |  evidence (a CLAIM)
                                          v
                          GemTransactionLedger.record  (idempotent, key = platform|transaction_ref)
                                          v
                          GemPurchaseVerifier  --> TRUSTED BACKEND (future) --> Google Play / Apple
                                          v   (VERIFIED for the same product + transaction only)
                          GemDeliverySink.deliver  (wallet credit + FULFILLED mark, ONE atomic save - future)
                                          v
                          adapter.finish_transaction  (Android consume / iOS finish)  --> COMPLETED
```

| File (`scripts/store/`) | Role |
|---|---|
| `gem_pack_catalog.gd` | Product catalog (below). `gems_for(id)` is the ONLY source of a delivery quantity. `validate()` rejects duplicate/bad ids, zero gems, and collisions with `StoreConfig`. `STORE_REGISTERED=false`, `PRICES_ARE_SAMPLES=true`. |
| `gem_purchase_state.gd` | State enum + the one legal-transition table. |
| `gem_purchase_coordinator.gd` | The state machine / pipeline. No UI, no SaveManager, no SDK, no network. `acquire(backend)` reuses an in-flight coordinator, so a purchase survives the shop closing. |
| `gem_purchase_evidence.gd` | What the store reported (platform, product, transaction ref, raw proof). Proof is memory-only; the ledger keeps a hash. |
| `gem_verification_result.gd`, `gem_purchase_verifier.gd`, `..._unconfigured.gd` | Trust boundary. `is_authoritative()` is false by default; the default verifier only ever answers RETRYABLE. |
| `gem_delivery_sink.gd`, `gem_delivery_sink_disabled.gd` | The only door to a wallet. M2A ships only the disabled sink. |
| `gem_transaction_ledger.gd` | Ledger schema + idempotency rules (in-memory, `to_dict()/from_dict()`, NOT in the save yet). |
| `gem_store_adapter.gd` (+ `_android`, `_ios`, `_mock`) | Platform billing seam. Base class = disabled adapter (`billing_disabled`). Android/iOS are disabled stubs with the M3/M4 plan in their header; the mock wraps the M1 `GemPurchaseBackendSim`. |

`GemPurchaseBackend` (the M1 UI seam: mock overlay signals, `localized_price`) is unchanged; `GemStoreAdapter.create_for(backend)`
bridges it. The shop now calls `coordinator.request_purchase()` and shows coordinator outcomes.

## Product catalog (PROPOSED - not registered in Play Console / App Store Connect)

| Product id | Gems | Reference price (sample text only) |
|---|---:|---:|
| `beamshift_gems_100` | 100 | Rs 29 |
| `beamshift_gems_300` | 300 | Rs 79 |
| `beamshift_gems_750` | 750 | Rs 179 |
| `beamshift_gems_1600` | 1,600 | Rs 349 |

Ids are stable and consumable. Quantities never derive from a price; the amount charged is always the store's localized
price (`GemStoreAdapter.localized_price()`, "" until M3/M4, then the card drops its "SAMPLE PRICE" mark). A test forbids
the purchase pipeline from reading `placeholder_price`. The ids stay OUT of `StoreConfig` (StoreManager would query them).

## State machine

States: IDLE, LOADING_PRODUCTS, READY, PURCHASING, PENDING, VERIFYING, DELIVERING, COMPLETED, CANCELLED, FAILED,
RECOVERY_REQUIRED. Legal transitions live only in `GemPurchaseState.TRANSITIONS`; anything else is refused and counted
(`refused_transitions`), never applied.

```
IDLE -> LOADING_PRODUCTS -> READY | FAILED
READY/IDLE/COMPLETED/CANCELLED/FAILED -> PURCHASING            (resting states: a new request may start)
PURCHASING -> PENDING | VERIFYING | CANCELLED | FAILED | COMPLETED(simulated mock only)
PENDING -> VERIFYING | CANCELLED | FAILED                       (pending never verifies or delivers)
VERIFYING -> DELIVERING | FAILED(rejected/mismatch) | RECOVERY_REQUIRED(retryable/timeout/not authoritative)
DELIVERING -> COMPLETED | RECOVERY_REQUIRED(delivery disabled/failed, store completion failed) | FAILED
RECOVERY_REQUIRED -> VERIFYING | DELIVERING | ... (recover())   no NEW purchase until resolved ("recovery_pending")
```

Behaviours: duplicate request while busy -> refused `busy` (store asked once); a second transaction arriving mid-flight is
queued and de-duplicated; stale/duplicate callbacks and verifier answers for another transaction are ignored
(`ignored_callbacks`); the verify timeout (`VERIFY_TIMEOUT_SEC`, generation-guarded timer) parks the purchase, a late answer is
ignored; `notify_app_resumed()` calls `recover()` unless the store sheet is still open; a mock "success" ends COMPLETED with
**no ledger entry, no verification, no delivery** (a simulated claim from a non-simulation adapter is ignored).

## Verification trust boundary and future flow

A purchase is NOT valid because the client says so. Future flow (M3/M4):

1. Store returns a purchase (Android purchase token + order id / iOS transaction id + signed transaction).
2. Adapter reports it as `GemPurchaseEvidence`; the coordinator identifies the product (unknown id -> refused, never recorded).
3. Ledger records it (idempotent). PENDING stays pending.
4. The verifier submits the evidence to **our trusted backend** over HTTPS (client holds no server credentials/API keys/signing secrets).
5. Backend verifies with Google Play Developer API / App Store Server API; checks product, purchase state (PURCHASED, not
   PENDING/refunded), package/bundle id, and that the transaction was never fulfilled before (server-side ledger).
6. Backend answers VERIFIED with the product + transaction it actually saw (client rejects a mismatch) and records the
   fulfillment durably server-side.
7. `GemDeliverySink.deliver()` credits `GemPackCatalog.gems_for(product)` and marks the ledger entry FULFILLED in the **same
   atomic save write** (never "credited but unmarked" or "marked but uncredited").
8. Only then the store transaction is completed: Android consume (also acknowledges; unacknowledged purchases are refunded after
   3 days) / iOS `finish`. If completion fails after delivery, recovery retries ONLY the completion; the FULFILLED mark prevents
   a second credit. (Platform ordering: Android must acknowledge/consume within 3 days; iOS keeps redelivering an unfinished
   transaction, so finishing after delivery is the safe order.)

M2A enforces: a non-authoritative verifier parks every real purchase in RECOVERY_REQUIRED ("verifier_not_authoritative"); even an
authoritative verdict cannot deliver through the default disabled sink ("delivery_disabled"). Test doubles
(`tools/tests/fakes/fake_gem_doubles.gd`, export-excluded) are the only authoritative verifier / enabled sink in the repo.

## Ledger

Per entry: platform, product_id, transaction_ref, proof_ref (hash only), gems (from the catalog), verification
(UNVERIFIED/VERIFIED/REJECTED), fulfillment (NOT_FULFILLED/FULFILLED), store_completed, recovery (NONE/REQUIRED), first_seen,
updated, attempts. Guarantees (tested): repeated `record` never resets an entry; `mark_fulfilled` succeeds once; delivery only
from VERIFIED+NOT_FULFILLED; unknown products / malformed evidence never stored; a verifier product or transaction mismatch marks
REJECTED; `from_dict` of an unknown schema, tampered quantity or unknown product yields an empty ledger (`ok=false`, never partial
trust). Failed, cancelled and pending purchases never reach VERIFIED/FULFILLED.

**Limitation (important):** a local ledger cannot give exactly-once delivery across reinstall, a second device, a restored backup
or a tampered save file. Production gem purchases require the trusted **server-side** ledger.

## Recovery

* App closed after payment, before fulfillment: on restart the store still lists the unconsumed/unfinished purchase
  (`query_unfinished` -> `unfinished_found`); the coordinator re-verifies (or, if the ledger says VERIFIED/FULFILLED, resumes at
  delivery / completion). Raw proof is never persisted, so recovery depends on the store re-supplying it.
* Duplicate callbacks, network loss (RETRYABLE), verification timeout, completion failure: covered by the state machine above;
  `recover()` is idempotent and repeatable.
* Recovery is separate from No Forced Ads restoration (`StoreManager` is untouched and never references the gem pipeline).
* **Not promised:** restoring a consumable gem balance after reinstall without an account-linked backend.

## Wallet safety

M2A never credits gems: no code in the pipeline references `SaveManager`, `gems`, `award_level_gems` or `spend_gems` (source
scan). Level rewards (10), Hint (20), Reset (30), the reward ledger, save format, free-Reset and No Forced Ads rules are untouched.

## Required backend decisions (before M3/M4 can be enabled)

1. Identity: account-linked purchases (Play Games / Apple sign-in are optional today) vs anonymous device purchases.
2. Hosting + auth for the verification service; where the server-side ledger lives; retention.
3. Does the wallet become server-authoritative (balance on server) or does the server only vouch for credits?
4. Refund/chargeback policy for consumed gems (negative balance? lock?).
5. Privacy policy / Data safety / App Privacy / Families-programme impact of purchase data and a server (child-directed audience).
6. Economy balance review of pack sizes vs Hint 20 / Reset 30 / reward 10.

## Roadmap

* **M2B - store setup (owner):** approve ids/quantities/prices; create consumable products in Play Console and App Store Connect;
  tax/localized price tiers; move ids into `StoreConfig`; backend decision above.
* **M3 - Android billing:** `GemStoreAdapterAndroid` (product details, launch flow, purchases-updated, PENDING, tokens,
  consume, query purchases), real verifier + server, enabled delivery sink with atomic wallet+ledger write, license-tester run.
* **M4 - iOS billing:** `GemStoreAdapterIOS` (products, purchase, signed transaction, unfinished-transaction listener, finish),
  server verification with App Store Server API, sandbox run.

## Tests

`tools/tests/cases/test_gem_purchase.gd`; coverage map in `TEST_PLAN.md` "Gem purchase architecture M2A".


---

# Milestone M2B - Secure backend architecture PLAN (D143, 2026-10-14, documents only)

Status: planning complete, **awaiting owner approval; nothing implemented**. No backend, no store product, no code or save change.
Full set: `docs/GEM_SHOP_M2B_ARCHITECTURE.md` (start here), `GEM_SHOP_BACKEND_COMPARISON.md`, `GEM_SHOP_DATABASE_DESIGN.md`, `GEM_SHOP_API_CONTRACT.md`, `GEM_SHOP_SECURITY_AND_RECOVERY.md`, `GEM_SHOP_IMPLEMENTATION_ROADMAP.md`.

PROPOSED (not approved): Supabase (Postgres + Edge Functions, Pro for prod); anonymous server account with optional Play Games (13+) / Sign in with Apple linking, separate Android/iOS wallets; server-authoritative wallet with earned + purchased buckets shown as one number, earned spent first; DB-enforced "one credit per store transaction" (unique indexes + one SQL function); earned-only capped one-time migration of the local wallet; refunds claw back the purchased bucket, remainder is debt repaid from future earnings, gameplay never blocked. Answers the six "Required backend decisions" listed in M2A above. Client reuse: coordinator/state machine/adapters stay; M2D adds a real `GemPurchaseVerifier`, a server `GemDeliverySink` and a `WalletService`. Roadmap: M2C backend foundation -> M2D migration/integration -> M3 Android -> M4 iOS -> M5 release validation.


---

# Milestone M2B verification gate (D144, 2026-10-14, documents only)

Report: `docs/GEM_SHOP_M2B_VERIFICATION_REPORT.md`. **Evidence, not approval** - D143's proposals (Supabase, identity, wallet, migration, refunds, catalog) are still PROPOSALS. Verdict: **CONDITIONAL GO to an M2C spike (Android first); iOS BLOCKED; no purchase code yet.**

Key results: Supabase limits/pricing/anonymous-auth/RLS/backups verified in official docs; Google Play flow verified (key on purchase token, server-side consume, RTDN OIDC push); Apple server API verified but the vendored godot-store-kit v1.5.0 cannot deliver or defer-finish consumables (blocking gap, options in report 4.3); gems have never shipped so migration is probably unnecessary (report 6); refund-debt policy contradicts itself (report 2.5); a server wallet needs a policy/Data Safety/App Privacy rewrite and counsel (report 8, LEGAL). The Gem Shop remains UI-only/mock; no code changed.

## Milestone M2C-S - local backend spike (2026-10-14, findings only, D145)

`experiments/gem_backend_spike/` proved on local PostgreSQL 16.9 (202 tests, 0 failed) that a server-side wallet can credit one verified store transaction at most once under concurrency, replay, rollback and crash. **Nothing in the game changed; gems are still not purchasable and no backend URL exists in the game.** Supabase itself (Docker/Auth/Edge Functions), real Google/Apple APIs and devices are UNVERIFIED; iOS is still BLOCKED by the plugin. Verdict CONDITIONAL GO to a staging-only foundation, subject to `docs/GEM_SHOP_M2C_S_DECISION_GATE.md`. D143/D144 proposals remain unapproved.

## Milestone M2C-S2.1 (hardening, findings only - no game change)
Local-stack hardening of recovery, links, sessions and sign-up/recovery limits; see `docs/GEM_SHOP_M2C_S2_1_HARDENING_REPORT.md`, `..._SECURITY_REVIEW.md`, `..._DECISION_GATE.md` and D147. The game still has no backend URL and gems are still not purchasable. Verdict: CONDITIONAL GO to a separately approved, staging-only foundation; iOS BLOCKED; nothing is approved.

## Milestone M2C-S3 - hosted staging readiness PLANNING (2026-10-14, documents only, D148)
Six docs `docs/GEM_SHOP_M2C_S3_{STAGING_ARCHITECTURE,SECURITY_CONFIGURATION,DEPLOYMENT_RUNBOOK,TEST_PLAN,COST_AND_PRIVACY,DECISION_GATE}.md`. **Outcome: CONDITIONAL GO to ask the owner for a staging-only Supabase project; sign-up model BLOCKED until proven on hosted; nothing approved, nothing provisioned.** The S2/S2.1 experiment migrations are NOT deployable as-is (fixed-password roles, emulation schema; gaps G1-G13). Recommends disabling legacy shared-secret JWTs (rehearsed first), HMAC origin keys, separate lost-device/add-device recovery flows, <= US$40/month staging ceiling. Game, purchase code, saves, IAP/ads untouched.

## Milestone M2C-S4 - free-first staging-candidate package (2026-10-14, local engineering only, D149)
`experiments/gem_backend_spike/s4/` (git-untracked, isolated) + six `docs/GEM_SHOP_M2C_S4_{STAGING_PACKAGE,AUTH_SECURITY,RECOVERY_AND_RETENTION,CROSS_PLATFORM,LOCAL_TEST_REPORT,DECISION_GATE}.md`. **Outcome: CONDITIONAL GO to ask for a free, staging-only, synthetic-data project; sign-up model still BLOCKED; iOS gem purchases still BLOCKED; production billing NOT authorized; nothing deployed.**
Built from the tested S2.1 code: 4 forward-only migrations with no passwords/emulation/table grants (`gem_edge` NOLOGIN, zero table privileges, 11 EXECUTE grants), Edge auth via local ES256/RS256 JWKS + live-session check (legacy HS256 can never be accepted by an Edge Function), `api.get_wallet` now session-checked, secret-key (`sb_secret_`) model, separated `lost_device` / `add_device` recovery, HMAC-keyed counter rate limiting (no raw IP), retention + idempotent `cleanup_expired`, no debug endpoint (the gated temporary probe is a template outside the package). Tests: original baseline re-run 556/556 on the unchanged `s2` stack; new candidate suite 101/101 (twice), incl. rollback/reapply, fault injection, DB restart. Open: R1 (PostgREST trusts the legacy key locally), hosted proofs, backups (none on Free), legal/privacy programme, iOS plugin route. Game, saves, IAP, ads untouched.
