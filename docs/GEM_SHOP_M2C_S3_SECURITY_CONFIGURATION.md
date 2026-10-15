# Gem Shop — M2C-S3 security configuration plan (2026-10-14) — PLANNING ONLY

**PROPOSALS, none approved, nothing configured.** Legend used everywhere: **LOCAL** = observed on the local CLI stack (S2/S2.1);
**DOCS** = stated in official docs (fetched 2026-10-14 where noted); **HOSTED-TBD** = must be tested on staging; **BLOCKED** = cannot proceed until demonstrated.
Local ≠ hosted: the CLI stack is a different deployment (e.g. its GoTrue rate-limit header is unset, its legacy secret is public).

## 1. Hosted Auth configuration checklist
| # | Setting | Proposed staging value | Basis | Hosted status |
|---|---|---|---|---|
| A1 | Public email sign-up (`enable_signup`) | **OFF** | LOCAL lockdown phase proved `register-device` still works with it off | HOSTED-TBD |
| A2 | Anonymous sign-ins | **OFF** if `register-device` model is adopted; ON only for the fallback model (§2 option B) | LOCAL | HOSTED-TBD |
| A3 | Email provider | ON (required: `register-device` signs in with a password grant) but sign-up closed; **email confirmations irrelevant** (users made with `email_confirm:true`, address `<uuid>@device.invalid`, no mail ever sent) | LOCAL | HOSTED-TBD (mail sending must be impossible: no SMTP configured) |
| A4 | Manual identity linking | OFF in S3 | provider linking is future design (S2.1 Review §D) | n/a |
| A5 | JWT algorithm / keys | Asymmetric (ES256) signing key active; legacy HS256 secret **revoked** (§3) | DOCS | HOSTED-TBD |
| A6 | Access-token lifetime | Default 3600 s (proposal: **900 s** if the read-after-logout window must shrink; costs more refresh traffic) | LOCAL residual R3 | owner decision |
| A7 | Refresh-token rotation | ON; reuse interval 10 s (default) | LOCAL measured | HOSTED-TBD |
| A8 | Session limits (inactivity timeout / max lifetime) | Not available on every plan (**UNVERIFIED**); do not plan on it | — | HOSTED-TBD |
| A9 | Auth rate limits (sign-in, token refresh, verifications) | Keep defaults; **do not rely on the anonymous-user limit** | LOCAL: inert because `GOTRUE_RATE_LIMIT_HEADER` unset | HOSTED-TBD |
| A10 | CAPTCHA | Not planned (see §2: third-party script in a child-directed app needs counsel) | — | legal review |
| A11 | Redirect URLs / site_url | Staging placeholder; no OAuth providers enabled | — | — |
| A12 | Email templates / SMTP | None configured | — | confirm no outbound mail |
| A13 | Auth hooks | None | — | — |

### 1.1 Behaviour matrix (do not assume hosted = local)
| Topic | LOCAL observation (GoTrue v2.197.0, rotation on, reuse interval 10 s) | DOCS | HOSTED |
|---|---|---|---|
| Parent-of-active refresh token reuse | Returns the active child, **not time-limited** (+0 s and +12 s) | Same exception documented | TBD |
| Grandparent reuse | 400, **session not terminated**, active token still works | Docs say reuse terminates the session | TBD (differs locally; cause unknown) |
| 8 concurrent refreshes of one token | 8× 200, one distinct refresh token | — | TBD |
| Logout | Refresh token dead; access token still accepted by PostgREST reads until expiry; mutations blocked by `app.assert_session_valid()` | Docs: blocking a signed-out access token needs a `session_id` check | TBD |
| Account deletion | `on_auth_user_deleted` trigger removes the device link, retains money records | — | TBD (user deletion API + trigger firing) |
| Session recovery after DB/Auth restart | Sessions survive | — | TBD |
Consequence (unchanged from S2.1): treat the refresh token as a **long-lived bearer secret**; do not claim theft detection from family revocation.

## 2. Staging signup model — status: **BLOCKED until hosted proof**
Goal: no unrestricted anonymous sign-up; one controlled door. The local `register-device` prototype is **not sufficient evidence** for a hosted deployment.

| Option | Description | Strengths | Weaknesses | Verdict |
|---|---|---|---|---|
| **A. `register-device` gate** (recommended direction) | Auth public sign-up closed; Edge Function applies a Postgres-backed limiter, creates a throwaway password user via the admin API, signs in, returns the session | Server-enforced; limiter exact under concurrency (LOCAL: 40-way → exactly 10 allowed); no PII; fails closed | Needs the privileged admin credential inside an **unauthenticated** (verify_jwt=false) function; still no attestation ⇒ distributed farming not stopped; users are `is_anonymous=false` pseudo-password users (privacy-statement impact); depends on hosted ability to close sign-up while admin create works | **BLOCKED** until tests S3-SU-1..6 pass on staging |
| B. Anonymous sign-ins + Auth's per-IP limit | Keep Auth anonymous users | Standard path, `is_anonymous` true | LOCAL: limit inert without the header setting; limit only as good as a header (HOSTED-TBD); no gate on abuse | Fallback only; same hosted proof needed |
| C. A or B **plus** device attestation (Play Integrity / App Attest) | Adds a platform-signed proof of a genuine app/device | The only real farming defence | Platform-specific, adds Google/Apple calls and data flows, needs privacy/legal review, iOS App Attest unreviewed, child-audience constraints | Future layer, separate decision |

Rules regardless of option:
* Never trust a **client-generated device ID** for anything but a non-authoritative hint. No hardware/advertising IDs (`CHILD_DIRECTED`, AD_ID stripped): the ID, if any, is a random install UUID.
* **An IP address does not identify a player** (CGNAT, school/family Wi-Fi, VPNs). It is one input to rate limiting only; limits must tolerate shared origins and never be the only control.
* **Replay protection**: a replayed `register-device` request has no value to protect (it only creates another account that counts against the limiters). Therefore the second line is **value-side**: new accounts cannot earn above a small cap, reward claims have per-account hourly/daily caps (LOCAL: 60/h), purchases are what create paid value, and paid value is bound to a store transaction. If attestation is later adopted, add a server nonce (single-use, 2-minute expiry) to bind the attestation to the request.
* Child-directed constraints: no third-party CAPTCHA/SDK, no persistent identifier beyond the account UUID, no age/DOB collected, and nothing here may alter `AdConfig.CHILD_DIRECTED` or `AgeGroup` behaviour.
* **Bypass test (mandatory, S3-SU-1)**: from a clean machine with only the publishable key, call `POST /auth/v1/signup` (anonymous body `{}`), `POST /auth/v1/signup` (email/password), `POST /auth/v1/token?grant_type=password` with guessed credentials, `POST /auth/v1/otp`, `POST /auth/v1/magiclink`, `POST /auth/v1/admin/users` with the publishable key and with a user JWT. **All must be 4xx and create zero `auth.users` rows.** Then call `register-device` 11+ times (limit 10) with forged `x-forwarded-for`, `x-real-ip`, `forwarded`, `cf-connecting-ip`; the 11th must be 429. If any direct Auth path creates a user, the model stays **BLOCKED**.
* Also prove `register-device` cannot be coerced into returning the password, creating admin users, or accepting attacker-chosen email/uid (inputs are ignored; response contains only tokens + user id).

## 3. JWT signing and the legacy shared secret — **recommendation: disable legacy acceptance for staging**
Why: S21-3/F4 — with the legacy HS256 secret anyone can mint tokens that Auth/PostgREST accept; locally a forged token could **read** a wallet and, with the victim's live `session_id`, mutate. In a hosted project the secret is private, but removing it eliminates the whole class and makes the staging test meaningful.

DOCS (fetched 2026-10-14, supabase.com/docs/guides/auth/signing-keys): "Migrate JWT secret" imports the legacy secret and creates a standby asymmetric key; before rotating, nothing may verify against the legacy secret and **"Verify JWT" must be off on Edge Functions that use it**; "Rotate keys" makes Auth sign with the new key; existing tokens stay valid; to revoke the legacy secret move it to "Previously used", then revoke, **wait ≥ 1 h 15 min for a 1 h expiry**; **before revoking, the legacy `anon` and `service_role` keys must be disabled** (they are JWTs signed by the legacy secret); they can be re-activated; publishable/secret keys can run alongside; the legacy secret cannot be deleted; state changes are throttled (~5 min).

Safe configuration sequence (to be executed only under runbook step 4, after approval):
1. Create new publishable + secret API keys (they run alongside legacy keys).
2. Switch **our code** to them: client uses the publishable key; functions use the secret key for admin calls (resolves gap G4; behaviour of auto-injected `SUPABASE_*` env vars afterwards is HOSTED-TBD — pass the secret explicitly).
3. Confirm functions have `verify_jwt=false` and verify tokens in code (already the design: `/auth/v1/user` + live-session lookup). Plan to add JWKS-based local verification (`getClaims`-style) to remove the extra hop; the session lookup stays.
4. Migrate JWT secret → standby asymmetric key; rotate; wait ≥ 1 h 15 min.
5. Check the dashboard's "last used" indicator for the legacy `anon`/`service_role` keys; when unused, disable them.
6. Revoke the legacy secret. Run S3-JWT-1..6 (forged HS256 with the old secret, with/without `session_id`, `alg:none`, expired, swapped `sub`, legacy anon/service keys as bearers) — all must be rejected at Auth, PostgREST and the functions.
**Rollback**: re-activate the legacy `anon`/`service_role` keys (DOCS says reactivation is possible); if the secret itself was already revoked, whether it can be un-revoked is **UNVERIFIED** — therefore rehearse the whole sequence first on a **throwaway** project, and for staging stop before step 6 until the rehearsal confirms recoverability or the owner accepts a fresh-project rollback (staging data is synthetic, so recreate-and-redeploy is the guaranteed rollback).
I changed no signing configuration in this pass.

## 4. Account recovery design (baseline: S2.1 `app.redeem_and_link`)
Properties already proven LOCAL (20 tests): atomic eligibility+consume+rotate+link; refusals return `consumed:false` and do not burn the code; 8-way concurrent redemption → one winner; killed backend mid-transaction → no partial state, same code still works; crossing redemptions don't deadlock (wallets locked in ascending id; wallet → code order matches issue); only the verified token's uid can be linked.

Hosted validation plan (all synthetic; nothing real created in this pass): `app.redeem_and_link` through the pooler; code generation (160-bit) and HMAC hashing with the staging pepper; code rotation; concurrent redemption (transaction-mode pooler + advisory locks); session revocation (`revoke_others`); account isolation (guessing uids/account ids as codes, spoofed body fields); DB interruption (`pg_terminate_backend`; hosted restarts are not available — use the dashboard's restart only on staging); reinstall (fresh `register-device` user redeems onto the old wallet).

**Separate flows (design, G12):**
| | 1. Recover a lost device | 2. Add another device |
|---|---|---|
| Who is the actor | The player on the *new* device; the old device is gone/untrusted | The player holding the *old* device |
| Code issued | Must exist **before** the loss (printed/saved) — a lost device cannot issue one. Honest limitation: children rarely save codes, so lost-device recovery will often be unavailable without a provider identity (13+ optional Play Games/Apple, future) | Issued now from the working device, short expiry (e.g. 15 min), `purpose='add_device'` |
| `revoke_others` | **Default true** (proposal): all earlier devices lose spend/claim/issue/purchase (`DEVICE_REVOKED`) | Default **false**; sessions preserved only when the user explicitly confirms the multi-device choice |
| Risk | A found/stolen device holding the code could take the wallet | A shared tablet could expose the wallet to siblings (intended) |
| Confirmation UX | "This signs out your old device." + typed confirmation | "Both devices will share these gems." |
The deprecated recovery of an *old* revoked device is never re-linkable by code alone.

**Child-friendly UX requirements (not implemented):** no account/e-mail/password language; the code is shown once with a "save a screenshot or write it down" prompt, large grouped characters (e.g. 5×4), copy/read-aloud-friendly alphabet without 0/O/1/I; a parent-gate before showing or entering a code in a child-directed build (counsel to decide whether required); clear failure text that never says "someone else's gems"; rate-limit lockout explained as "try again in N minutes"; no leaderboard/social exposure; code lifetime and what happens after expiry explained; a "what if I lose this" help screen. All wording needs legal/Families review.
Open: who may see/issue the code for a child account (parent vs child) — owner + legal.

## 5. Database security validation plan (hosted)
Schema review result (source read): every `gem.*` table has `enable row level security` (12 tables incl. `emu_auth.sessions`, `signup_attempts`, `revoked_auth_users` via later migration — verify the later two are covered: the hardening migration enables RLS on `signup_attempts`; confirm `revoked_auth_users` and `account_links` in S3-RLS-1). All functions `security definer` with fixed `search_path = pg_catalog, <schemas>`; `account_links_guard` immutability trigger; `trg_ledger_append_only` + no-truncate trigger on the ledger.

**`service_role` bypasses RLS** (hosted role attribute) and has broad Supabase default privileges in `public`; therefore: (a) nothing sensitive lives in `public`; (b) the service key exists only as a function secret; (c) our functions use the *non-bypass*, write-less `gem_edge` login role (LOCAL: cannot UPDATE/INSERT/DELETE/TRUNCATE any gem table, only SELECT + EXECUTE on `app.*`), never the superuser/`postgres` or the bypass role for routine calls; (d) the admin-capable secret key is used only by `register-device` for the Auth admin API.

| Check | Expected | Test id |
|---|---|---|
| RLS enabled on every table in `gem` (query `pg_class.relrowsecurity`) | all true | S3-RLS-1 |
| Default privileges: no new object in `gem/app/api` is granted to `anon`/`authenticated`/`public` | none | S3-RLS-2 |
| `anon` can reach nothing; `authenticated` reads own wallet/ledger/purchases only, no hash columns | pass | S3-RLS-3 |
| `authenticated` cannot `EXECUTE` any `app.*` function; PostgREST cannot call `app.*`; extra params (`p_cost`, `p_account`) rejected | pass | S3-RLS-4 |
| Ordinary client cannot directly credit gems: direct `INSERT/UPDATE` on wallets/ledger via REST and via every exposed RPC fails | permission denied | S3-DB-1 |
| Ordinary client cannot call `fulfill_purchase`, `apply_refund`, `create_account`, `redeem_and_link` | denied | S3-DB-2 |
| `search_path` of every `security definer` function is fixed (`pg_proc.proconfig`) | all | S3-DB-3 |
| Wallet creation trigger on `auth.users` idempotent; 40 concurrent sign-ups → 40 wallets | pass | S3-DB-4 |
| `account_links` immutable even for the owner (guard trigger) | pass | S3-DB-5 |
| Purchase-token hash unique; Apple transaction-id unique; same txn from two accounts → `PURCHASE_OWNED_BY_OTHER_ACCOUNT` | pass | S3-TX-* |
| Ledger append-only (UPDATE/DELETE/TRUNCATE refused) | pass | S3-DB-6 |
| `app.wallet_consistency_violations()` empty after mixed load | empty | S3-TX-8 |
| `gem_edge` is not superuser, not bypassrls, cannot touch `auth.*` | pass | S3-DB-7 |

## 6. Edge Function security design (staging)
| Aspect | Design |
|---|---|
| Request authentication | `verify_jwt=false` at the gateway (required for new signing keys); in code: bearer present → Auth `/auth/v1/user` (revocation-aware) **and** token's `session_id` is a live session of that same user (`app.session_is_live`, local DB lookup). Fixes S21-1. After key migration, add local JWKS verification (fewer hops) but keep the session lookup |
| Live-session validation | Required for `recovery` (issue/redeem) and `fulfill-purchase`; `api.spend_gems`/`api.claim_level_reward` run `app.assert_session_valid()` inside the DB |
| Input validation | JSON only, `content-length` ≤ 8 KB, strict field allow-list, types and lengths checked; unknown fields ignored (never used as identifiers). Recovery code format regex before any DB call. Gem quantity fields from the client are **never used**; a mismatch with the catalog is treated as tampering (LOCAL) |
| Request size / method | POST only (405 otherwise); reject missing/incorrect content-type |
| Rate limiting | Per-origin, per-auth-user, per-account, global (§8). Fail **closed** (503) if the limiter DB is unreachable |
| Error handling | Uniform public errors (`INVALID_CODE`, `RECOVERY_FAILED`, `UNAUTHENTICATED`); no stack traces, SQL text or internal ids; unexpected exceptions roll back and return `consumed:false` |
| Timeouts | Per-request deadline (e.g. 8 s) with `AbortController` on outbound calls; DB statement timeout; client treats 5xx/PGRST001 as retryable with backoff |
| Retry / idempotency | Fulfilment keyed by store transaction (token hash / Apple txn id) → at-most-once credit under any retry; spends keyed by client `p_key`; recovery redeem not blindly retryable (use the response) |
| Secrets | Function secrets only; never echoed; no `Deno.env` dump |
| Least-privilege DB access | `gem_edge` only; no direct table writes |
| Audit logging | DB rows (above), not request logs; `purchase_verification_attempts` stores a hash of evidence, never the raw token |
| Safe response format | Fixed JSON schema per function; never reflect request bodies/headers |
| Deployment hygiene | Only the three functions; no `probe-headers`; function list compared against an allow-list in the smoke test (S3-EF-9) |

### 6.1 Threat model
| Threat | Primary control(s) | Residual / hosted-TBD | Test |
|---|---|---|---|
| Forged JWT (legacy secret, alg none, swapped sub) | Asymmetric keys + legacy revoked; session_id live check at Edge and DB | Pre-revocation window; key rotation timing | S3-JWT-1..6 |
| Forged JWT **plus arbitrary session id** | `session_is_live(uid, sid)` requires the sid to belong to **the same uid** in `auth.sessions` | Attacker needs the secret *and* a victim's live sid; with legacy secret revoked: impossible | S3-JWT-7 (mint token for victim uid with a random sid and with a *different* user's live sid → 401/`SESSION_REVOKED`) |
| Stolen refresh token / session id | Treat as bearer; `revoke_others` recovery; short access expiry; logout revokes mutations | Reads until expiry; family revocation not relied upon | S3-SE-* |
| Replayed purchase evidence | Unique token hash / txn id; replay returns the same fulfilment; account binding | Real-store binding fields untested (M3/M4) | S3-TX-1..4 |
| Unauthorized wallet operations | Identity only from verified token; RPC accepts no account/price parameters; RLS; session check | — | S3-DB-1,2 |
| Privileged secret leakage | Secrets only in function secrets; log hygiene; gem_edge ≠ service role | Human error (owner vault) | S3-EF-8 (grep deployed source + logs) |
| Cross-account access | `app.resolve_account` from token uid; RLS on `current_account()`; link immutability | — | S3-DB-3,5 |
| Duplicate fulfilment | DB uniqueness + row locks | Pooler transaction-mode lock behaviour (HOSTED-TBD) | S3-TX-5..7 |
| Malicious recovery (guessing, brute force, DoS) | 160-bit codes, per-origin/user/global/account limits, uniform errors, no consume-on-refusal | Global limit can be tripped by a distributed attacker (DoS, never takeover) — accepted S21-6 | S3-RL-* |
| Account farming | Gate + value-side caps | No attestation ⇒ not stopped (R4) | S3-SU-* |
| Poisoned ledger by a bad migration | Append-only triggers; reconciliation job | — | S3-TX-8 |

## 7. (reserved) — Proxy section is §8.

## 8. Trusted proxy and rate-limiting
LOCAL (Kong 2.8.1): `x-real-ip` overwritten by the gateway; `x-forwarded-for` has the real peer **appended as the last hop**; `forwarded`, `cf-connecting-ip`, `true-client-ip` pass through. **None of this may be assumed for hosted.** A hosted request probably traverses at least a CDN/edge hop before the gateway (**UNVERIFIED**); if so, "last hop" may be the proxy for *everyone* ⇒ one shared bucket (self-DoS), or if "first hop" were used, attacker-controlled.

Establish before relying on it (runbook step 10a, separately approved, temporary): deploy a header-echo function to staging for ≤ 1 hour, then **delete it and verify deletion**. Measure with: no header; single forged XFF; multi-hop forged XFF; forged `x-real-ip`/`forwarded`/`cf-connecting-ip`/`true-client-ip`; IPv4 and IPv6 sources (if reachable); two different real egress IPs (home Wi-Fi, mobile hotspot). Derive the rule "client key = header H, hop N, validated by experiments E1..En" and write it into this doc with date; encode the rule as a startup self-test that fails closed if the observed shape changes (e.g. XFF hop count differs from the recorded value).

Key hierarchy (proposal): never a single key.
1. **Origin key** = `HMAC(ORIGIN_PEPPER, measured-client-ip)` (not unsalted truncated SHA-256; gap G8). Used for sign-up and recovery origin limits. Shared NAT/carrier IPs are expected to share a bucket ⇒ thresholds must be tolerant and refusals must not consume codes.
2. **Per auth-user** (recovery 10/h) — independent of headers.
3. **Per account** (successful recoveries 10/day; purchases/claims by existing caps).
4. **Global** (sign-up 300/h, recovery 200/h LOCAL values): a circuit breaker, not an identity; trips ⇒ legitimate users temporarily refused (DoS trade-off, accepted).
5. Optional future: attestation-derived key.
Tests (S3-RL-1..9): forged headers (see above); multiple hops; shared carrier NAT simulation (≥ 5 distinct users from one origin within threshold succeed); distributed sign-up (40 origins vs global 25 → exactly 25); recovery brute force (20 concurrent wrong guesses → exactly 5×400 + 15×429, LOCAL-proven); concurrent limiter requests (exactness under the **pooler**); global abuse (trip then recovery after window); persistence of counters across function cold starts; refused attempts do not extend the ban.
Thresholds are proposals (decision-gate row 11).
