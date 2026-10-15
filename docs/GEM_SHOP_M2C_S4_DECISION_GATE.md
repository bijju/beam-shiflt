# Gem Shop — M2C-S4 decision gate (2026-10-14) — ASSESSMENT, NOT AUTHORIZATION TO DEPLOY

## 1. Verdict: **CONDITIONAL GO** — to ask the owner to approve a *free, staging-only, synthetic-data* Supabase project. Not GO. Not NO-GO.
**Why not NO-GO:** the money core, atomic recovery (now two separated flows), session-checked reads and writes, HMAC-keyed multi-dimensional rate limiting, retention cleanup and a clean least-privilege package all pass locally — 556/556 original baseline tests (unchanged) and 101/101 new candidate tests, including rollback/reapply and fault injection.
**Why not GO:** everything that matters for *hosted* safety is still unproven (sign-up, legacy-key disable, gateway headers, pooler, Auth limits, backups); the iOS consumable path is still BLOCKED; production billing, privacy/legal work and the refund/migration policies are not approved. *Local results are not hosted evidence.*

## 2. Status ledger (baseline statuses preserved unless new evidence changed them)
| Item | Status | Change in S4 |
|---|---|---|
| Staging-candidate package (migrations + 3 functions) | **LOCAL PASS**, deployable-in-principle to a throwaway staging project | new: no fixed passwords / emulation / table grants / debug function / legacy key |
| Hosted sign-up security (`register-device`) | **BLOCKED** (retained) | stronger local proof (13 Auth entry points closed, exact concurrency, fail-closed); hosted proof S3-SU-1..6 still required; no attestation |
| Hosted Auth / gateway / JWT / pooler | **UNVERIFIED** (retained) | Edge no longer depends on legacy-key behaviour; PostgREST residual R1 remains until legacy keys are disabled hosted |
| Recovery | **LOCAL PASS**; lost-device vs add-device **separated** (was design-only) | built backend flows; no UI; UX/legal undecided |
| Rate limiting | **LOCAL PASS**, HMAC-keyed; hosted header rule **UNVERIFIED** | replaces unsalted truncated sha256 |
| Retention/cleanup | **LOCAL PASS**; legal retention values unapproved; no scheduler | new |
| Hosted backup/restore proof | **BLOCKED on Free** | local dump→restore rehearsed only |
| iOS consumable purchases | **BLOCKED** (retained) | options compared, nothing installed/modified |
| Production billing / real-store verification | **NOT AUTHORIZED** (retained) | synthetic block only |
| Platform identity (Play Games/Apple) coexistence | design only | documented; no sign-in/cloud-save built |

## 3. Remaining blockers (in order of dependence)
1. Owner approval for a hosted staging project (this gate). 2. Hosted proofs: S3-SU-1..6, S3-JWT-1..7 (legacy-key disable & rollback rehearsal on a throwaway project), gateway header measurement (diagnostics procedure), pooler/advisory-lock behaviour, Data API/GraphQL exposure, hosted secret-key admin API. 3. iOS consumable path (option A→B→D, device-only acceptance). 4. Real store verification (M3/M4) incl. crash-between-pay-and-credit recovery on both platforms. 5. Privacy/legal: wallet-only server exception to the no-cloud rule, privacy policy + `PRIVACY_AUDIT.md` + Data Safety + App Privacy + account deletion, Families/COPPA/DPDP counsel, retention values. 6. Refund/debt policy, migration (none recommended), pack ids/prices in both consoles. 7. Production tier (Pro+, backups/PITR, no pausing) — Free is staging-only. 8. Attestation decision (the only real anti-farming control).

## 4. Decisions requiring owner approval (all **NOT approved**; recommendation in brackets)
| # | Decision | Recommendation |
|---|---|---|
| 1 | Create ONE hosted **Free** Supabase staging project, synthetic data only, spend cap on, torn down after proof | Approve when ready; set a time box |
| 2 | Hosted legacy-JWT disable rehearsal on a **throwaway** project first | Yes, before touching staging |
| 3 | Approve the **temporary gated header probe** (≤ 1 h, then deleted & verified) | Yes, with the written procedure |
| 4 | Sign-up model: keep `register-device` (try on staging) vs. Auth anonymous + limits vs. + attestation | Try `register-device`; attestation later |
| 5 | Recovery defaults: lost-device revoke-by-default (implemented) and add-device transfer-by-default with consent-gated keep (implemented); code lifetimes (365 d / 15 min) | Approve as implemented, tune UX with counsel |
| 6 | Retention values (30/30/90 d, 2 d counters) and the cleanup scheduler (operator-run vs `pg_cron`) | Operator-run first; counsel on log retention |
| 7 | Wallet-only exception to "no cloud / no sync" + privacy/legal programme | Required before any real user data |
| 8 | Backup alternative on Free: manual `pg_dump` of synthetic data → local restore | Approve (zero cost) |
| 9 | iOS blocker route (A read changelog → B fork → D native) and who owns macOS CI iteration | A then B |
| 10 | Whether Free-plan pausing is acceptable for staging (no keep-alive automation) | Accept |
| 11 | Backend repo location (new private `beamshift-backend` vs keep in `experiments/`) | New private repo before any deploy |
| 12 | Region, refund policy, migration policy, pack ids/prices | Unchanged from S3 recommendations; not blocking staging |

## 5. Not done in this pass (kept)
No hosted project, provisioning, deployment, signing-config/key change, store API call, billing, product registration, gem credit, Godot/game/save-schema/IAP/ads/StoreKit change, Firebase/Google Sign-In, platform sign-in or cloud save, privacy publication, APK/AAB/IPA, commit, push, CI or version change. Only `experiments/gem_backend_spike/s4/`, `reports/s4_*`, six docs and five root-doc edits were added/edited. Docker/Supabase CLI were already installed (S2); nothing new was installed system-wide.

## 6. Next step options (owner chooses; none starts automatically)
(A) Approve decisions 1–3, 8 → **M2C-S5 "hosted staging proof"**: run the hosted proofs above on a Free project and report. (B) First only the legacy-key throwaway rehearsal. (C) Pause the gem backend; keep the local/mock shop. **STOP: wait for explicit approval before creating any hosted infrastructure.**
