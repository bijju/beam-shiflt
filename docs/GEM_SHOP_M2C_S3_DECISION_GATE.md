# Gem Shop — M2C-S3 Decision Gate (2026-10-14) — PLANNING ASSESSMENT, NOT AUTHORIZATION TO DEPLOY

## 1. Outcome: **CONDITIONAL GO** — the owner may be asked to approve a *staging-only* Supabase project, subject to the conditions below.
It is **not** a GO because: the sign-up model is **BLOCKED** until proven on hosted staging (§2 S3-SU-1); hosted proxy/header, Auth throttling, signing-key and pooler behaviour are all UNVERIFIED; legacy shared-secret JWT acceptance should be disabled first; the experiment's migration set cannot be deployed as-is (gaps G1–G13, Architecture §1); privacy/legal review has not started; iOS gem purchases remain BLOCKED (godot-store-kit v1.5.0).
It is **not** a NO-GO because: the money core (atomic fulfilment, atomic recovery, session-checked mutations, forged-JWT mitigation) passed 556 local tests with 0 failures, and every remaining unknown can be answered cheaply on a synthetic-data staging project within a ≤ $40/month ceiling.
*Local results do not establish hosted Supabase security or live-store compatibility.*

Conditions before staging traffic: (1) owner approves rows 1, 2, 5, 6 below; (2) rebuilt staging migration set without roles/passwords/emulation; (3) legacy-JWT plan rehearsed on a throwaway project; (4) privacy counsel engaged in parallel (blocks production, not synthetic staging); (5) budget ceiling accepted.

## 2. Status of the key sub-models
| Item | Status |
|---|---|
| Staging architecture | PROPOSED (Architecture doc) |
| Signup model (`register-device`) | **BLOCKED** pending S3-SU-1..6 on hosted staging |
| Recovery (atomic redeem) | Local PASS; hosted TBD; lost-device/add-device split is design only (not built) |
| Legacy JWT | Recommend **disable** for staging (migrate → rotate → disable legacy keys → revoke), rehearsed first |
| Rate limiting | Local PASS; hosted header behaviour must be measured first |
| Backups | Pro daily; PITR optional/unapproved |
| Store verification | Out of scope (synthetic only) |

## 3. Decision matrix — every row is **PROPOSED; none is approved**
| # | Decision | Options | Recommendation | Security impact | Cost impact | Dependencies | Approval status |
|---|---|---|---|---|---|---|---|
| 1 | Supabase staging approval | (a) approve staging-only project; (b) choose another backend (D143 comparison); (c) stop | (a), time-boxed, synthetic data | Hosted risks only measurable on hosted | ≤ $40/month ceiling | 2, 5, 6, 12 | **NOT approved** |
| 2 | Anonymous signup model | A `register-device` gate; B Auth anonymous + limits; C A/B + attestation | Try A on staging; B as fallback; C evaluated later | A removes unrestricted door but needs admin key in a public function; B depends on unverified header; C only real anti-farming | none now; attestation later | hosted proof S3-SU-1 | **BLOCKED / NOT approved** |
| 3 | Recovery defaults | revoke_others default for lost-device vs multi-device default; separate add-device flow | Lost-device: revoke by default; add-device: explicit opt-in; separate code `purpose` | Limits damage from a found device; may lock shared-tablet families | dev effort | UX + legal (parent gate) | NOT approved |
| 4 | Multi-device linking | Allow / forbid / allow with parent confirmation | Allow with explicit confirmation | Increases bearer-code exposure | low | 3 | NOT approved |
| 5 | JWT signing configuration | Keep legacy / migrate and disable legacy | Migrate to asymmetric, disable legacy keys, revoke legacy secret after rehearsal | Removes forged-token class | none | rehearsal, code change for secret key (G4) | NOT approved |
| 6 | Wallet-only exception to the no-cloud rule | Permit server wallet for gems only / keep local only | Permit **wallet-only**, nothing else (no progress sync) — staging first | New server-side data about children ⇒ privacy work | none | legal, policy text | NOT approved |
| 7 | Access-token read-after-logout window | Accept ≤ expiry for reads / shorten expiry (e.g. 900 s) / gate reads via function | Accept, shorten to ≤ 15 min if staging shows no cost issue | Reads (balance) leak to logged-out tokens | slightly more refresh calls | — | NOT approved |
| 8 | Rate-limit thresholds | Prototype: sign-up 10/h origin, 300/h global; recovery 5 fail/origin (30 shown safe for 160-bit codes), 10/h per user, 200/h global, 10 successes/day/account | Start with prototype values, make configurable, tune after header measurement; favour tolerance for shared IPs | Too tight = lock out families; too loose = farming | none | measurement | NOT approved |
| 9 | Legacy recovery RPC retirement | Drop `app.redeem_recovery_code` / keep | Drop in the staging set | Removes non-atomic path | S1 test edits | destructive-migration rule | NOT approved |
| 10 | Migration (existing local gems) policy | None / capped credit as earned bucket / full | **None** (D143 recommendation) — local wallet never trusted as paid currency | Prevents free-gem forgery | none | player-communication | NOT approved |
| 11 | Refund policy | No clawback / debt / bounded negative balance | Earned-first spending already built; choose debt/clawback rule with counsel and store policy | Fraud vs fairness (children) | support | stores' refund signals | NOT approved |
| 12 | Four gem-pack ids and prices | placeholder set in `GemPackCatalog` | Keep placeholders; real ids/prices only after owner + store-console config | n/a | store fees | tax/regional pricing | NOT approved |
| 13 | Backend repository location | New private repo `beamshift-backend` / sub-folder of the game repo (outside export) / keep in `experiments/` | New private repo (keeps secrets/CI/permissions separate, game repo stays export-clean) | Lower leak risk to game repo | none | CI design | NOT approved |
| 14 | Privacy/legal ownership | Owner alone / external counsel for COPPA+DPDP+Families | Engage qualified counsel; owner is accountable | Compliance risk is the production blocker | counsel fees (unestimated) | all disclosures | NOT approved |
| 15 | Region | Pending data-residency advice | Same region for staging and production | — | — | 14 | NOT approved |
| 16 | PITR / backup tier | Daily only / PITR | Staging daily; production PITR before real money | Recovery of paid records | +$100/mo/7 d | pricing check | NOT approved |
| 17 | Recovery code lifetime | 365 d prototype / shorter | Add-device 15 min; lost-device pre-issued ≥ 30 d, owner to decide | Longer = bigger bearer window | none | UX | NOT approved |

## 4. Not done in this pass (kept)
No hosted project, provisioning, deployment, signing-config change, store API call, billing, product registration, gem credit, gameplay/Godot/save/IAP/ads/StoreKit change, Firebase/Google Sign-In, privacy publication, build, commit, push, CI or version change.

## 5. Next step options (owner chooses; none starts automatically)
(A) Approve rows 1, 2 (try A), 5, 6, 15, budget → next milestone **M2C-S4 "staging build-out"**: rebuild migration set, add pepper versioning + lost/add-device purposes, then execute the runbook on a staging project. (B) First a throwaway-project rehearsal of the JWT key migration only. (C) Pause the gem backend and keep the local/mock shop. **STOP: wait for explicit approval before creating any hosted infrastructure.**
