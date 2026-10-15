# Gem Shop — M2C-S3 cost plan and privacy/children's-data inventory (2026-10-14) — PLANNING ONLY

**Not legal advice. No final legal determination is made here. Every row marked ⚖ needs qualified legal review before any staging data resembles real data, and before production.** Nothing published, nothing purchased.

# Part 1 — Cost and resource plan

## 1. Official pricing used (fetched 2026-10-14 from supabase.com/pricing; may change; compute-instance prices were **not** in the fetched excerpt ⇒ UNVERIFIED)
| Item | Free | Pro |
|---|---|---|
| Plan | $0 | from $25/month |
| Database size | 500 MB | 8 GB disk; $0.125/GB beyond |
| Egress | 5 GB | 250 GB; $0.09/GB beyond |
| MAU | 50,000 | 100,000; $0.00325/MAU beyond |
| Edge Function invocations | 500,000 | 2 million; $2 per million beyond |
| Log retention (API/DB) | 1 day | 7 days |
| Backups | none | daily, 7 days |
| PITR add-on | n/a | $100/month per 7 days retention |
| Spend cap | not described | on by default, can be turned off |
| Compute credits | none listed | $10/month (covers one Micro instance) |
| Inactivity | project paused after 1 week | never paused |
Free allows two active projects.

## 2. Staging estimate (synthetic load only)
| Component | Assumption | Estimate |
|---|---|---|
| Subscription | Pro for the test window | $25/month (UNVERIFIED whether mid-month start is prorated) |
| Compute | Micro instance covered by the $10 credit; a larger instance only if the concurrency tests starve | $0 expected; larger instance UNVERIFIED (look up) |
| DB storage | synthetic rows ≪ 100 MB | $0 |
| Edge invocations | full acceptance run ≈ 20–50k calls | $0 (inside 2 M) |
| Auth | a few thousand synthetic users | $0 |
| Bandwidth | MBs | $0 |
| Logs | 7 days included | $0 |
| Backups | daily, 7 days included on Pro | $0 |
| PITR | **not needed for staging** | $0 (would be $100/month) |
| Monitoring | dashboard + email alerts only | $0 (third-party monitoring not planned) |
**Proposed monthly staging ceiling: US$ 40** (Pro $25 + ~$15 buffer for a temporary larger compute or overage). Hard stop: if projected spend > $40, pause tests and ask the owner. PITR, add-on compute, or custom domains need separate approval. **PROPOSAL, not approved.**

## 3. Free-tier feasibility
Free covers: the smoke, RLS, bypass, forged-JWT, concurrency (small DB) and rate-limit tests — **but** has no backups (S3-BK-1 impossible), 1-day logs (hampers monitoring/log-hygiene evidence), possible dev-only limits on Auth/functions (UNVERIFIED), and pauses after a week of inactivity (a paused project loses nothing but breaks scheduled checks). Recommendation: do the functional tests on Free **only if** the owner wants zero spend, then upgrade to Pro for exactly one window to run S3-BK-1, S3-MON-1 and the production-like checks; cancel/downgrade afterwards (downgrade behaviour UNVERIFIED).
**Paid-plan triggers:** need for backups/restore test; log retention > 1 day; DB > 500 MB; function volume > 500k/month; any production-like soak; PITR requirement (production, before real money).

## 4. Cost alerts, cleanup and runaway-usage controls
* Keep the spend cap **on** (default on Pro) so overage cannot silently bill; review usage page weekly during the window.
* Budget alert at 50 % and 80 % of the $40 ceiling (via dashboard billing alerts if available — UNVERIFIED — else a calendar reminder + usage-page check).
* Application-level brakes: request body cap, per-origin/global limiters (they also cap function invocations from abuse), function timeouts, connection pool ≤ 8, no unbounded loops in test harness (cap the stress tests).
* Cleanup: runbook step 14 (delete synthetic users, probe/rehearsal/restore projects; rotate/unset secrets; pause or delete staging when idle > 2 weeks).
* Unexpected usage playbook: if invocations or egress climb unexpectedly → delete `register-device` first (closes the only account door), then rotate secrets, then investigate logs.

# Part 2 — Data inventory (children's data)

BeamShift is child-directed for ads (`AdConfig.CHILD_DIRECTED`) and shows a neutral age screen (Android); the backend would add **new** server-side data. The current published privacy text says progress is local only; a server wallet **contradicts it** (D143/D144) and needs a wallet-only exception plus policy changes in the same change.

| Data category | Purpose | Storage | Retention (proposal) | Access | Deletion behaviour | Security controls | Personal data? |
|---|---|---|---|---|---|---|---|
| Account identifier (`auth.users.id` / `gem.accounts.id`, random UUID) | Own a wallet | Auth + `gem` | Life of account | `authenticated` own row via RLS; service paths | Deleting the Auth user triggers link removal; **wallet/ledger retained** (financial record) pending policy | RLS, no PII fields | ⚖ Likely yes (persistent identifier linked to purchases) |
| Pseudo e-mail `<uuid>@device.invalid` + random password (model A) | Technical credential for sign-in | Auth | Life of account | Auth only; password never returned | Removed with user | Random 2×UUID password, never logged | ⚖ Not a real contact address, but a persistent credential |
| Recovery-code hash (HMAC with pepper) | Account recovery | `gem.recovery_codes` | Until redeemed/expired (365 d prototype; propose 30 d for lost-device pre-issued codes? owner) | service/`gem_edge` only | Revoked when last device deleted | 160-bit code, peppered HMAC, single use, rotation | ⚖ Pseudonymous bearer secret |
| Auth sessions / refresh tokens | Keep player signed in | Auth tables | Until logout/expiry | Auth service | Removed with user | Rotation, live-session checks | ⚖ Pseudonymous |
| Device identifier | **None collected by design** (no ad ID, no hardware ID; AD_ID stripped). If an install UUID is ever added it is a hint only | — | — | — | — | — | would be personal ⚖ |
| IP address | Rate limiting, abuse detection | Not stored raw by our tables; Supabase gateway/Edge/Auth **logs** contain it; our limiter stores a keyed hash (**current prototype uses unsalted truncated SHA-256 — reversible; switch to HMAC, gap G8**) | Limiter rows ≤ 1 day (prototype; purge must be scheduled); platform logs 1/7 days | `service_role`/owner | Aged out | HMAC pepper, purge job | ⚖ Yes (IP is generally personal data; COPPA lists persistent identifiers) |
| Wallet balances | Show/spend gems | `gem.wallets` | Life of account | Owner via RLS | Retained or deleted per deletion policy ⚖ | RLS, no client writes | Linked to identifier ⚖ |
| Transaction records | Fulfilment, refunds, accounting | `gem.store_purchases`, `wallet_ledger` | Statutory accounting period (**counsel / tax advice**, typically years) | Own rows via RLS (hash columns excluded) | Cannot be fully deleted if legal retention applies ⚖ | Append-only, unique keys | ⚖ Yes (purchase history) |
| Purchase evidence | Verify purchases | **Raw token never stored**; hash only (`purchase_token_hash`, Apple transaction id, order id) | With the transaction | `service_role`/`gem_edge` | With transaction | Hashed, memory-only raw proof | ⚖ Pseudonymous order identifiers |
| Audit logs (`purchase_verification_attempts`, `recovery_attempts`, `signup_attempts`) | Abuse detection/forensics | `gem` | 30–90 days (proposal; owner/counsel) | service only | Purge job | Hashed keys | ⚖ Origin keys are personal if IP-derived |
| Refund records | Adjustments | `gem.refund_records`, ledger rows | With transaction | service only | With transaction | Append-only | ⚖ |
| Age range (existing, local) | Disable Play Games for under-13 | Device only | — | — | — | **Must stay out of the backend and out of ad logic** | Not transmitted today; keep it that way |

## Required changes to disclosures (to be drafted later, NOT in this pass; none published)
| Document | Required change | Review |
|---|---|---|
| Published privacy policy (`PrivacyPolicyText`, GitHub Pages copy) + `PRIVACY_AUDIT.md` | Replace "progress is local only / no accounts / no sync" for gems: describe the server wallet, pseudonymous account id, recovery code, purchase records, IP processing, retention, deletion, processors (Supabase, hosting region), children's rules; update "Last updated"; same change as the feature | ⚖ counsel |
| Google Play Data safety | Declare collected data (user IDs, purchase history, possibly IP via logs), purpose (app functionality, fraud prevention), encryption in transit, deletion option, Families policy conformance; AD_ID stays removed | ⚖ |
| Apple App Privacy | Data linked to the user: purchases, user ID; not used for tracking; no ATT | ⚖ (iOS also BLOCKED technically) |
| Account deletion policy | Google Play requires in-app and web deletion path for apps with accounts (**requirement details UNVERIFIED here**); Apple 5.1.1(v) applies to account creation; decide what "delete" means for retained financial records; a no-PII pseudo-account may still count as an account ⚖ | ⚖ |
| Children's privacy disclosures | Plain-language, parent-readable section; no behavioural advertising; parental contact method; deletion/review rights | ⚖ |
| Families Policy / COPPA | Persistent identifiers and IPs are "personal information" under COPPA unless the *support for internal operations* exception applies; verifiable parental consent may be required if data is collected for non-exempt purposes; third-party services must be Families-compliant (Supabase as processor); no CAPTCHA/attestation SDK without review | ⚖ counsel |
| India DPDP Act 2023 and Rules | Treats persons under 18 as children: verifiable parental consent for processing, no tracking/behavioural monitoring/targeted advertising directed at children (exemptions possible by rule), data-fiduciary duties, breach notification, retention limits, cross-border transfer position | ⚖ counsel (exact obligations and timelines **not determined here**) |
| Terms / purchase terms, refund wording | Virtual currency terms, refund/debt policy, regional consumer law | ⚖ |

## Privacy design rules for the build phase (proposals)
Collect nothing beyond what the rows above need; no analytics SDK; no third-party scripts; HMAC (not plain hash) for IP keys; scheduled purge for limiter/attempt tables; logs never carry tokens/codes/raw IPs from our code; staging uses synthetic data only; no production export to staging, ever; data-processing agreement and region decision recorded before production; breach-response contact defined.
