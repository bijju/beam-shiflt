# Gem Shop — M2C-S4 cross-platform plan (2026-10-14) — RESEARCH / DESIGN ONLY

**Status: PROPOSAL. Nothing here is implemented or approved.** No plugin was installed or modified, no platform sign-in or cloud save was built,
no store API was called. External facts are marked **WEB** (fetched/searched 2026-10-14, not independently verified against source) or **UNVERIFIED**.
Standing owner rules respected: no Firebase; platform identity stays optional (`PlatformAccount`, `AgeGroup`: Play Games only for 13+); ads stay child-directed.

## 1. One wallet, three separate authorities

| Concern | Authority | NOT the authority |
|---|---|---|
| Who owns the gem wallet / ledger | Supabase `gem.accounts` + `gem.wallet_ledger` (server) | Play Games / Game Center saved data, device `SaveManager.gems` |
| Is a purchase real | Server-side verification with the store (Google Play Developer API / App Store Server API) — M3/M4, not built | Client "purchase complete" callback, local ledger |
| Who is the player (optional, 13+) | Play Games Services (Android) / Sign in with Apple (iOS, already shipped as `PlatformAccount`) | Never required to hold or spend gems |
| Platform features (achievements, leaderboards) | Play Games / Game Center | Gems, entitlements |

Rules:
* Platform saved data (Play Games Saved Games, iCloud/Game Center) must **never** carry or restore a gem balance. A restored/edited cloud save is attacker-controlled input.
* A platform identity may later be offered as an **additional recovery factor** (a 13+ player proves "I am the Play Games player X" → server links the device account). That would be a
  third recovery flow with its own consent, privacy and threat model; **not designed or built here**. Until then recovery = the two code flows of this milestone.
* Shared Android/iOS wallet is a *product* decision with a *store-policy* side: Google and Apple each allow spending server-held virtual currency purchased elsewhere only within their own
  rules (**UNVERIFIED** — needs a store-policy read before launch; some platforms restrict cross-platform currency marketing). Treat "one wallet" as a conditional goal.

## 2. Android
* **Identity (optional):** Google Play Games Services v2 via the plugin already in the project (`GodotPlayGameServices`; see `CLAUDE.md` Account rules). Only started for TEEN/ADULT by `PlatformAccount.apply_age_group()`. Unchanged.
* **Billing:** Google Play Billing. The client sends `{productId, purchaseToken}` plus the Supabase session to `fulfill-purchase`; the server verifies with the Play Developer API
  (idempotency key = **purchase token**, not `orderId` — D144), credits atomically, then the client *consumes* the purchase. Acknowledge/consume only **after** the server confirms fulfilment,
  and always within Google's 3-day window or the purchase is auto-refunded (**WEB**, Play Billing docs). Pending purchases must stay pending server-side.
* **Plugin:** Godot's official Google Play Billing plugin / the existing `StoreManager` Android backend. Gem consumables are a *new product type* for it (today only the non-consumable No Forced Ads). Compatibility with Godot 4.7.1 is whatever the project already ships for that IAP — re-check on the build.
* Play Games plugin (**WEB**): listed as a Godot 4.3+ plugin with sign-in, achievements, leaderboards, saved games, events; no explicit 4.5–4.7 test statement found. The project already ships a Play Games integration, so no new dependency is required.

## 3. iOS
* **Identity (optional):** Sign in with Apple through the vendored `GodotApplePlugins` (shipped). Game Center remains *disabled* by owner decision (`CLAUDE.md`).
  If Game Center is ever wanted for achievements/leaderboards: third-party **GameCenterKit** GDExtension claims official Godot 4.5–4.7 single-precision builds, iOS 14+, and *no* saved games (**WEB**). It is a platform-feature layer only.
* **Billing:** StoreKit 2 — see §4 for the blocker. Server verification uses the signed transaction (JWS) → App Store Server API / local JWS chain verification (the S1 spike proved the JWS chain shape synthetically only).
* Apple requires server-delivered consumables to be `finish()`ed only after delivery (**WEB**: StoreKit docs: "deliver then finish"). A plugin that auto-finishes consumables breaks the sequence *unless* the server can later recover the transaction (`Transaction.unfinished`/`currentEntitlements` don't list finished consumables → Apple's transaction history API is the fallback).

## 4. iOS purchase blocker (godot-store-kit v1.5.0) — option comparison

Known limitation (D144, `RELEASE_READINESS_IOS.md`): consumables never reach GDScript with transaction data in time, and the plugin finishes automatically before server verification. **Not resolved by this research.**

| Option | What it is | Godot 4.7.1 | Receipt/transaction access before finish | Verification sequencing | Maintenance cost | Risk |
|---|---|---|---|---|---|---|
| A. Update the current plugin | Upgrade `godot-store-kit` to a newer release, if one exposes it | Currently works (project builds) | Unknown for newer releases — **UNVERIFIED**, must read its changelog/source | Only if a release adds "defer finish" | Lowest | Upstream may never add it; pinned releases mean waiting |
| B. Extend the plugin (fork, minimal patch) | Fork; add `finish_transaction(id)` + emit the verified transaction's JWS/id for consumables, turn auto-finish off | Same build chain as today (Swift/ObjC GDExtension; CI already vendors pinned releases) | Yes — you write it | Exactly the required order (verify → credit → finish) | Medium: own a fork, rebuild per Godot/Xcode bump, Apple review risk is low | Best control per line of code; requires macOS CI iteration (can't be tested on Windows) |
| C. Replace with another plugin | Candidates found (**WEB**): `godot-iap` / OpenIAP (StoreKit 2 via openiap-apple, Godot 4.3+, MIT; the standalone repo was archived 2026-04-26 and moved to `hyodotdev/openiap`), the built-in Godot `InAppStore` singleton (docs: needs `finish_transaction()` unless `set_auto_finish_transaction(true)`) | godot-iap: "4.3+" claimed, 4.7.1 **UNVERIFIED**; built-in singleton ships with the engine | godot-iap: purchase-flow docs not retrievable here — **UNVERIFIED**; built-in singleton: explicit finish exists but it is the older StoreKit-1-era API (JWS/receipt access **UNVERIFIED**) | Possible with either if finish is manual | Medium-high: re-do entitlements/restore for No Forced Ads, retest, plugin churn (the godot-iap move shows the risk) | Replacement touches the already-shipped No Forced Ads IAP — the owner's standing rule says leave that flow alone |
| D. Native iOS integration (own Swift module) | A small in-house StoreKit 2 GDExtension: `purchase()`, signed JWS out, `finish()` on command, `Transaction.updates` listener | Compatible by construction (same extension mechanism as `GodotApplePlugins`) | Yes | Exact | Highest up-front, then stable; one more native artifact to sign/notarise in CI | Most work; most control; needs a Mac + Xcode in CI (already used for `ios-appstore`) |

**Recommendation (PROPOSED):** keep the shipped plugin for No Forced Ads untouched. Evaluate **A** first (read the release notes of newer godot-store-kit releases — 15 minutes, no code), then prototype **B** in an isolated branch behind a second `GemPurchaseBackend`. Choose **D** only if B's fork proves brittle. Do **not** switch the production IAP plugin (C) for gems.
Acceptance for any option (all device-only, none claimable from Windows): sandbox purchase of a consumable returns the JWS to GDScript *before* `finish`; killing the app between purchase and credit leaves the transaction recoverable on next launch; Ask-to-Buy/pending handled; restore does not re-credit.
**The blocker stays BLOCKED.** No installation or modification was performed.

## 5. Constraints to carry into M3/M4
1. Server verification must run in `fulfill-purchase`; the S4 function contains a clearly marked **synthetic** block only.
2. A purchase must be recoverable after a crash between "store says paid" and "server credited" (Android: unconsumed purchase; iOS: needs the §4 fix).
3. Child-directed audience: no new identifiers; Supabase account = random UUID; privacy policy, Data Safety, App Privacy, account-deletion path and counsel review precede any real traffic.
4. Gem pack ids/prices stay placeholders until the owner configures both consoles.

Sources (WEB, 2026-10-14): [godot-iap](https://github.com/hyochan/godot-iap) · [Godot iOS plugins docs](https://docs.godotengine.org/en/4.5/tutorials/platform/ios/plugins_for_ios.html) · [GameCenterKit](https://store.godotengine.org/asset/keremvatandas/gamecenterkit/) · [Google Play Games Services for Godot](https://store.godotengine.org/asset/jacob-ibanez-sanchez/google-play-games-services-for-godot/)
