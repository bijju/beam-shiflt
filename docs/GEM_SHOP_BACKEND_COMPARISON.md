# Gem Shop - Backend Technology Comparison (M2B, planning only)

Nothing was provisioned. No vendor docs/pricing pages were fetched in this pass: every price, quota and product capability below is **[UNVERIFIED]** from memory and must be re-checked before M2C. Workload assumption: a tiny, write-light service (wallet + purchase verification), perhaps 10^3-10^5 monthly active players, bursts of a few requests/second at most.

> **Verified 2026-10-14** (`GEM_SHOP_M2B_VERIFICATION_REPORT.md` section 1): Edge Functions 2 s CPU / 150 s idle / 256 MB; Pro $25/month, PITR +$100/month, Free pauses after 1 week and has no backups; anonymous sign-in default 30/hour/IP; npm specifiers supported. Prices below that are not in this note remain UNVERIFIED.

## 1. Requirements that decide the choice
1. Strong uniqueness + multi-row atomic transactions (the "one credit per store transaction" invariant).
2. Server-side calls to Google Play Developer API (OAuth service-account JWT) and App Store Server API (ES256 JWT) and verification of Apple JWS chains.
3. Receive Google RTDN (Pub/Sub push) and Apple Server Notifications V2 (HTTPS webhook).
4. Anonymous sessions + optional linking; refresh-token rotation.
5. Works from Godot with plain `HTTPRequest` + JSON (no vendor SDK for Godot needed).
6. Backups/point-in-time recovery; low ops burden for a one/two-person team.
7. Respect project rules: **no Firebase / Google Sign-In without explicit approval.**

## 2. Options

**A - Supabase**: Postgres, Edge Functions (Deno/TypeScript), Auth (anonymous sign-ins, Apple ID-token sign-in, JWT/refresh handled), RLS, cron (`pg_cron`), Vault/secrets, logs.
**B - Firebase / Google Cloud**: Firebase Auth (anonymous, Apple), Cloud Functions or Cloud Run, Firestore (or Cloud SQL), Pub/Sub, Secret Manager.
**C - Custom**: Node.js/TypeScript (Fastify/Hono) on managed hosting (Fly.io / Render / Railway / Cloud Run) + managed PostgreSQL (Neon / Supabase-as-DB / RDS) + an identity layer (own JWT, or a managed IdP).

## 3. Matrix (1 = poor, 5 = excellent)

| Criterion | A Supabase | B Firebase/GCP | C Custom |
|---|:--:|:--:|:--:|
| Transaction consistency / uniqueness | **5** (real SQL, unique indexes, PL/pgSQL) | 4 (Firestore transactions + doc-id uniqueness work, no relational constraints; Cloud SQL option gives 5 but adds ops) | **5** (Postgres) |
| Security model | 4 (RLS + service role; misconfigured RLS is the classic footgun -> mitigate by deny-all RLS, access only through functions) | 4 (IAM + rules; mature) | 4 (fully ours; we own every mistake) |
| Android/iOS support | 5 (plain HTTPS) | 5 (also first-class SDKs, not needed) | 5 |
| Store API integration | 4 (Deno: WebCrypto signs both JWTs; no first-party Google client lib - use REST) | **5** (Google libs, same cloud as Pub/Sub for RTDN) | 5 (full Node ecosystem: `googleapis`, `@apple/app-store-server-library`) |
| Operating cost (small scale) | 4 (≈ USD 25/mo Pro; free tier unsuitable for prod) | 4 (Blaze pay-as-you-go, likely a few USD) | 3 (≈ USD 20-40/mo for app host + DB) |
| Free-tier limits | Free projects pause after inactivity and have no backups -> **staging only** | Spark has no Cloud Functions outbound networking on free tier; Blaze needed | Free tiers exist but sleep/limit; DB free tiers vary |
| Maintenance burden | **4** (managed DB/auth/functions) | 4 | 2 (patching, deploys, scaling, auth code, monitoring) |
| Account recovery / identity | 4 (anonymous + link built in; Play Games needs custom identity row) | 4 (anonymous + link built in; Play Games custom) | 2-3 (we build sessions, rotation, reuse detection) |
| Monitoring / alerting | 3-4 (dashboard logs, log drains; alerting via external tool) | **5** (Cloud Monitoring/Logging/Alerting) | 3 (add Sentry/Grafana/UptimeRobot) |
| Scalability | 4 (vertical DB scale, edge functions scale out) | **5** | 4 |
| Developer experience | **5** (SQL migrations, local CLI stack, one dashboard) | 4 | 3 |
| Compatibility with current Godot client | 5 | 5 | 5 |
| Vendor lock-in | 3 (Postgres is portable; Edge Function runtime + Auth glue are the lock-in) | **2** (Firestore + Functions + Auth are proprietary) | **5** (lowest) |
| Fit with project policy | 5 (not Firebase) | **1** (reintroduces Firebase/Google Cloud identity; needs explicit owner approval; CLAUDE.md forbids by default) | 5 |
| **Weighted summary** | **Best overall** | Technically fine, policy-blocked | Best control, highest burden |

## 4. Notes per option

### A - Supabase
* Pros: the central invariant is a Postgres unique index + one SQL function; migrations are plain SQL (portable); anonymous auth and Apple ID-token verification exist; one dashboard for DB/logs/functions; local dev via CLI.
* Cons: Edge Functions run Deno with time/memory limits **[UNVERIFIED limits]**, so store API calls must be quick and idempotent; no first-party Play Games provider; Google/Apple signing done by hand in TypeScript (small, testable code); must discipline RLS (deny-all on every table, all access through functions with the service role); free tier pausing is unacceptable for production; outage of the platform = shop unavailable (gameplay unaffected).
* Mitigation of lock-in: keep all business logic in SQL functions + a thin TypeScript layer; the same code can move to Node/Cloud Run + any Postgres.

### B - Firebase / Google Cloud
* Best store-API story for Google (same cloud, Pub/Sub for RTDN, Secret Manager) and best monitoring. Firestore uniqueness can be enforced by using the transaction id as the document id with `create()` semantics; multi-doc atomic writes are available.
* **Blocked by policy**: the project deliberately removed Firebase and Google Sign-In (2026-10-01). Re-adding any Firebase component requires an explicit owner decision plus privacy-policy changes. Cloud Run + Cloud SQL (no Firebase Auth) would be a *Custom* variant on Google Cloud, not Option B.
* Higher lock-in; weaker fit for relational accounting/audit queries (refund reports, reconciliation).

### C - Custom (Node/TS + Postgres)
* Maximum control and portability; the Apple official server library and `googleapis` are first-class there. Needs us to own session security (rotation, reuse detection, hashing) - security-sensitive code written from scratch, which is the main reason not to prefer it for a team this size.
* Two moving parts to run (host + DB) and to monitor; cold starts or sleeping instances on cheap tiers hurt the shop UX.
* Reasonable fallback if Supabase's function runtime proves limiting in the M2C spike.

## 5. Recommendation
**Option A, Supabase (Pro plan for production, separate free project for staging), with all money-affecting logic in SQL functions + a thin TypeScript Edge Function layer, and RLS deny-all on every table.** Reasons: the hard requirement is relational atomicity (satisfied natively), operations burden is the lowest of the policy-compliant choices, costs are near-fixed and small, and the escape hatch to Option C is cheap because the schema and SQL functions are portable.

**M2C go/no-go spike (1-2 days, before committing):** from an Edge Function (a) sign a Google service-account JWT and read a test purchase, (b) sign an App Store Server API JWT and read a sandbox transaction, (c) verify an Apple JWS x5c chain, (d) receive a Pub/Sub push, (e) measure p95 latency and function limits, (f) prove the fulfilment function under 50 concurrent identical requests. If any of (a)-(f) fails, switch to Option C on Cloud Run/Fly + Postgres with the same schema.

## 6. Cost estimate (assumptions, all [UNVERIFIED])
| Item | Monthly (USD) |
|---|---:|
| Supabase Pro (prod, includes DB, auth, functions within quotas, daily backups) | ~25 |
| Supabase Free (staging; pauses when idle) | 0 |
| Google Cloud project for Pub/Sub RTDN + service account | ~0 (within free quota at this scale) |
| Apple/Google developer accounts | already paid |
| Log/uptime monitoring (free tier of an external service) | 0-10 |
| Optional PITR add-on | +~100 if ever needed (probably not at launch) |
| **Total, launch** | **≈ 25-35** |
Custom alternative: ≈ 20-40 (app host 5-15 + managed Postgres 10-25). Firebase: likely < 10 but policy-blocked. At 100k MAU assumptions change (egress, function invocations): re-estimate in M5.
