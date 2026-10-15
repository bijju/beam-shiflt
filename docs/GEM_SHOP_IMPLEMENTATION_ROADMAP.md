# Gem Shop - Implementation Roadmap (M2B -> M5, planning only)

Nothing below is authorised yet. Each milestone starts only after the owner approves the previous one. Standing rules for every milestone: no commit/push/CI/version change/APK/AAB/IPA unless the owner asks; QA flags and `BuildConfig` rules unchanged; Android verification is **APK-first** when a build is later authorised (install the APK on a device and verify before any AAB/store track); No Forced Ads IAP and rewarded-hint behaviour are never modified by gem work.

## M2B - Architecture approval (this milestone; documents only)
* **Scope**: backend selection, identity model, wallet model, verification + ledger design, API contract, catalog review.
* **Dependencies**: none. **Output**: `docs/GEM_SHOP_*.md`, D143 (proposal).
* **Acceptance**: owner answers the decision list (architecture doc section 10) - at minimum backend, identity, wallet buckets + spend order, migration policy, refund policy, legal reviewer, catalog.
* **Testing**: n/a (review).
* **Risks**: approving with unverified external facts (pricing, store API shape, child-audience rules) - mitigated by the M2C spike and an explicit "re-verify against official docs" step.
* **Rollback**: none needed.

> **Gate added 2026-10-14 (D144, `GEM_SHOP_M2B_VERIFICATION_REPORT.md`): CONDITIONAL GO to an M2C *spike* only.** Before M2C proper: owner decisions in report section 11, legal/privacy review engaged, M2B corrections applied (token-hash key, Supabase Auth anonymous, recovery code, migration policy). iOS is BLOCKED until the StoreKit plugin gap is resolved; Android may proceed first.

## M2C - Backend foundation (no real money, no client change except a dev flag)
* **Scope**: Supabase staging + production projects; SQL migrations for all tables; the five SQL functions; Edge Functions for `/auth/session`, `/config`, `/wallet`, `/wallet/spend`, `/rewards/claim`, stubs for purchases/webhooks; RLS deny-all + CI test of it; secret store; logging/alerts; backend CI (deploy to staging on merge); privacy/legal review started; **Go/No-Go spike** (comparison doc section 5).
* **Dependencies**: M2B approved; Supabase org; decision on repo for backend code (`backend/` in this repo vs private repo - **[OPEN]**, recommend a separate private repo so secrets and deploy keys stay out of the game repo).
* **Acceptance**: 50-way concurrency test on `fulfill_purchase` with a fake store yields exactly one credit; 50-way concurrent `spend` never overdraws; replay of every mutating call returns identical results; anon/authenticated roles cannot read or execute anything; ledger projection check passes; p95 latency < 500 ms; alerts fire in a drill.
* **Testing**: SQL tests (pgTAP or script), Edge Function unit tests with recorded store fixtures, load test, security checklist, restore drill into staging.
* **Risks**: Edge runtime limits, JWT signing details, mis-set RLS. Mitigation: spike + CI guards.
* **Rollback**: staging is disposable; production is created empty and unused; delete project.

## M2D - Wallet migration and integration (client)
* **Scope**: `WalletService` seam (server wallet + cached balance + idempotent outbox); `SaveManager.award_level_gems`/`spend_gems` call sites routed through it behind `config` flag; migration endpoint use; account id/refresh token file separate from the save (NEW GAME and save recovery cannot change identity); link UI in Settings/Account screen (optional); privacy policy + Data Safety text; QA sandbox sessions stay local and never contact the server.
* **Dependencies**: M2C live on staging; policy rewrite drafted; Play Games `requestServerSideAccess`-style capability confirmed in the plugin (spike; otherwise link via custom flow or defer Android linking).
* **Acceptance**: honest-save migration credits exactly the local balance; tampered save is capped; interrupted/duplicate migration returns same result; two devices behave per policy; offline/outbox tests (airplane mode mid-spend, mid-claim); hint/reset/reward amounts unchanged; ad alternative works with backend down; no regression in tutorials/campaign/No Forced Ads; existing 140+ test functions still pass, plus new tests (fake HTTP transport in `tools/tests/fakes/`).
* **Testing**: automated suite (`run_coverage.ps1`), rendered screenshots for any new UI, **MANUAL TEST REQUIRED** on real devices (never claim verified headlessly).
* **Risks**: client/server price table drift; save-schema change (additive only); user confusion about linking. 
* **Rollback**: server flag `wallet_server_enabled=false` returns the client to the local wallet; because the server wallet is only an additional source until the flag is the default, the local balance remains the cache; migration results are idempotent and re-runnable. A rollback after real purchases must NOT revert to local-only (paid gems live only on the server) - gate: do not enable purchases until the server wallet has run in production for a soak period.

## M3 - Android billing
* **Scope**: Play Console consumable products (ids from the approved catalog), prices/regions; `GemStoreAdapterAndroid` (Billing library via the existing plugin or a dedicated one; queryPurchases, launchBillingFlow with obfuscated account id, PENDING, consume); real `GemPurchaseVerifierBackend`, server `GemDeliverySinkServer`; Google verification code, RTDN Pub/Sub push, Voided Purchases poll, acknowledgement sweeper; `StoreConfig` stays untouched for gems unless the owner wants unification; flip `GemPackCatalog.STORE_REGISTERED` only when real.
* **Dependencies**: M2D; Play Console access, service account, license testers, internal test track; **APK-first verification build** authorised separately.
* **Acceptance**: licence-tester purchases credit exactly once; double-tap, kill-app-mid-flow, airplane-mode, pending purchase, cancelled purchase, wrong account binding, replayed token, refund (test) debit, consume failure retry - all behave per the recovery table; Gem balance consistent across two Android devices on a linked account.
* **Testing**: sandbox/internal testing, scripted fake-store backend tests, manual device matrix, log review (no tokens).
* **Risks**: 3-day acknowledge deadline, plugin limitations, Families-policy IAP rules, Data Safety mismatch.
* **Rollback**: `purchases_enabled=false` server flag + hide buy buttons; unreleased products can be deactivated; do not delete products (ids are permanent).

## M4 - iOS billing
* **Scope**: App Store Connect consumables; `GemStoreAdapterIOS` using the existing StoreKit plugin approach (godot-store-kit v1.5.0 caveats in `RELEASE_READINESS_IOS.md`); Sign in with Apple linking; App Store Server API + JWS verification; Server Notifications V2 endpoint; CONSUMPTION_REQUEST handling.
* **Dependencies**: M3 backend pieces reusable; Apple keys; TestFlight; sandbox testers; iPhone-only (D133). **HARD PREREQUISITE (verification report 4.3, 2026-10-14): the vendored godot-store-kit v1.5.0 never delivers consumable transactions to GDScript (`currentEntitlements` excludes consumables) and auto-finishes before our server sees them - choose and spike a fix (patched plugin, notification-driven `ONE_TIME_CHARGE` fulfilment, other plugin, or own extension) before any M4 work.** `REVOKE` is Family-Sharing-only; CONSUMPTION_REQUEST needs customer consent and is out of scope at launch.
* **Acceptance**: sandbox purchase credits once; unfinished transaction recovery on relaunch; Ask-to-Buy pending; refund notification debits; `appAccountToken` mismatch rejected; wallet intact after reinstall when Apple-linked.
* **Testing**: sandbox/TestFlight on a real iPhone; **MANUAL TEST REQUIRED** (iOS flows have never been device-verified in this project).
* **Risks**: plugin maturity, App Review treatment of consumables for a child-directed app, signing.
* **Rollback**: as M3.

## M5 - Release validation
* **Scope**: end-to-end security tests (threat-model table), penetration-style abuse tests (replay, race, forged JWS, token theft), device verification on both platforms, purchase recovery drills, cross-device behaviour, store compliance (Data Safety, App Privacy, Families, account deletion URL, policy), production rollout plan (staged rollout %, kill switch, monitoring dashboard), reconciliation against store reports, load test, runbooks.
* **Dependencies**: M3 + M4 complete.
* **Acceptance**: all acceptance lists above re-run on release candidates; zero P0/P1; legal sign-off; production secrets rotated after testing; `BuildConfig` production mode and QA flags reviewed; owner approval to enable `purchases_enabled`.
* **Rollback**: server kill switch (instant), staged rollout halt, previous app version stays functional (older clients without the shop are unaffected; `min_client_version` guards old wallet logic).

## Suggested sequencing and effort (rough, single developer + owner console work)
M2B decisions: days. M2C: 1-2 weeks. M2D: 1-2 weeks. M3: 1-2 weeks incl. store review waits. M4: 1-2 weeks. M5: 1 week. Owner console tasks (products, tax, service accounts, Apple keys) run in parallel and are the usual critical path.

## Test strategy to add to the repo (planned, not created)
`tools/tests/cases/test_wallet_service.gd`, `test_gem_backend_verifier.gd`, `test_gem_migration.gd`, `test_gem_outbox.gd` using a fake HTTP transport; a source-scan test that only the wallet/verifier seams contain HTTP code and no secrets; backend SQL/function tests in the backend repo; extend `test_gem_purchase.gd` for backend verdict mapping.
