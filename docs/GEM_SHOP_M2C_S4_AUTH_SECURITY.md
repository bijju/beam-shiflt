# Gem Shop — M2C-S4 authentication, sign-up and rate-limit security (2026-10-14) — LOCAL EVIDENCE ONLY

**Status: findings, not approval.** All results are from the local Supabase CLI 2.120.0 stack (GoTrue, PostgREST, Kong 2.8.1, Edge Runtime 1.77.4). **Hosted behaviour is UNVERIFIED** and is listed in §6.
Test ids refer to `experiments/gem_backend_spike/s4/tests/`; numbers are in `reports/s4_metrics.json` and `GEM_SHOP_M2C_S4_LOCAL_TEST_REPORT.md`.

## 1. Modern authentication model (what changed vs S2.1)
| Layer | S2.1 | S4 candidate |
|---|---|---|
| Client key | publishable key (already) | publishable key only; treated as **public** (tests prove it grants nothing alone) |
| Privileged key | `SUPABASE_SERVICE_ROLE_KEY` (legacy HS256 JWT) in `register-device` | **`GEM_SECRET_KEY` (`sb_secret_…`) function secret, read only by `register-device`**, only for the Auth admin API |
| Edge request auth | `/auth/v1/user` (accepts legacy HS256 w/o session) + `session_is_live` | **Local JWKS verification, ES256/RS256 only** (`jose`), issuer + audience + exp, `role=authenticated`, then `session_is_live(uid, sid)`; no extra hop; HS256/`none` can never be accepted by an Edge Function |
| DB-level auth | `assert_session_valid` on spend/claim only; had a "no claims → return" branch | on **every** `api.*` function including `get_wallet`; the bypass branch is removed |
| Edge → DB | `gem_edge` member of `service_role` with `svc_read_*` policies | `gem_edge` standalone, zero table privileges, 11 EXECUTE grants |
| JWT used by the app | ES256 from Auth (JWKS) | same; Edge refuses anything else |

No secret is placed in Godot resources, exported files or client scripts: the repo scan test (`test_no_secret_or_token_material_committed`) checks the package for JWT-shaped strings, `sb_secret_…` and private keys; peppers, store/binding keys and the `gem_edge` password are generated into the git-ignored `functions/.env`.
(The scan covers the deployable package: functions, migrations, config. The CLI's local default publishable/secret keys appear only in the dev tooling `tools/provision_local.py` and `tests/lib4.py`; they are the CLI's **public, identical-on-every-machine development defaults**, not hosted keys, and must never be reused for a hosted project.)

## 2. Token tests (all PASS locally) — `test_s4_auth.py`
| Attack | PostgREST (`api.*`) | Edge Functions |
|---|---|---|
| HS256 forged with the legacy secret, **no** `session_id` | 403 `SESSION_REQUIRED` on read, spend, claim | 401 |
| HS256 forged, random `session_id` | 403 `SESSION_REVOKED` | 401 |
| HS256 forged **with the victim's real `session_id`** | **accepted (200)** — *documented LOCAL residual R1* | **401 — Edge never accepts HS256** |
| `alg:none`, ES256 signed by a foreign key (with/without the real `kid`), wrong audience, empty, garbage, truncated | all 401/403 | all 401 |
| Valid signature header + swapped `sub` payload | 401/403 | 401 |
| Expired token | 401/403 | 401 |
| Publishable / secret key used as the bearer | 401/403 | 401 |
| Logged-out session (global logout) | read/spend/claim 403 | issue/purchase 401; refresh token dead |
| Session row deleted | 403 `SESSION_REVOKED` (the **database**, not the signature, refuses) | 401 |
| Revoked device (recovery) | 403 `DEVICE_REVOKED` | 401 / 403 |
| Another account's id in any parameter/body | rejected (400/404/422) / 403 `ACCOUNT_ID_MISMATCH` | — |
| `app.*`/`gem.*` as REST profiles; tables via REST; GraphQL | unreachable (400/403/404/406); GraphQL leaks nothing | — |
| Non-JSON, array body, 5 KB body, wrong content-type, GET | — | 400 / 400 / 413 / 415 / 405 |

**R1 (open, hosted-dependent):** while PostgREST still trusts the legacy symmetric key, an attacker who knows the legacy secret **and** a victim's live `session_id` (not public) can call `api.*` as the victim. Locally the secret is the CLI's public default; on a hosted project it is private and the sequence in `GEM_SHOP_M2C_S3_SECURITY_CONFIGURATION.md` §3 (migrate → rotate → disable legacy `anon`/`service_role` → revoke) removes the class. The Edge path is already immune. **Must be proven hosted (S3-JWT-1..7).**

## 3. Sign-up security — the model stays **BLOCKED**
Local result (config: public sign-up and anonymous sign-ins **closed**, email provider on) — `test_s4_signup.py`; HTTP status of each direct Auth path, all closed, **0 `auth.users` rows created** (checked by row count before/after):
anonymous `/signup` 422 · email `/signup` 422 · phone `/signup` 422 · password login guess 400 · `/otp` (create_user true/default) 422 · `/magiclink` 422 · phone OTP 400 · `id_token` apple 400 · `pkce` 404 · `web3` 422 · `/verify` random hash 403 · `/sso` 404 · `/authorize?provider=apple` closed · `/recover` unknown email 200 (generic, creates nothing; a device address is never echoed) ·
`/admin/users` POST/GET, `/invite`, `/admin/generate_link`, `/admin/users/{id}` DELETE/PUT with the publishable key, a user JWT or nothing → 401/403.
`register-device` (the only door): returns exactly `{access_token, refresh_token, expires_in, user:{id}}`; email is always a generated `<uuid>@device.invalid` regardless of a hostile body (`email`, `password`, `id`, `role`, `is_anonymous` ignored); no password in any response; account `kind='anonymous'`; `Cache-Control: no-store`.
Limits (exact): 30 concurrent requests with forged `X-Forwarded-For`/`X-Real-IP`/`Forwarded`/`CF-Connecting-IP`/`True-Client-IP` → **exactly 10 allowed, 20 × 429, 10 users created** (every forged header ignored; the gateway-appended hop is the key). A denied request writes nothing and never extends the window. Replays (identical body + install-id) are bounded by the install-id dimension (5/day) and the origin dimension (10/h); replay of a *request* has no value to protect, so each one is simply counted. 40 concurrent callers of the gate function from 40 origins vs a global limit of 25 → **exactly 25 admitted**. Limiter unavailable → **503 and zero accounts created** (fail closed).

**Why it stays BLOCKED:** (1) the proof is local; GoTrue behind a hosted gateway may expose different paths/config (the local Kong is not the hosted edge); (2) the origin key depends on the hosted `X-Forwarded-For` shape (UNVERIFIED, §5); (3) no attestation — distributed account farming is **not stopped**, only bounded per origin/global and by value-side caps (reward 60 claims/h per account; purchases need real store evidence); (4) `register-device` holds the admin-capable secret key inside an unauthenticated function. No secure hosted-compatible registration design is *established*, so the status is retained: **BLOCKED until S3-SU-1..6 pass on a hosted staging project.**
**Entry points that must be disabled or protected on hosted** (do not assume one switch closes all of them; verify each with the §3 bypass list): *Allow new users to sign up* OFF · *Allow anonymous sign-ins* OFF · *Confirm email* irrelevant (admin-confirmed) · phone, SMS, Web3, SSO, OAuth/social providers all OFF · magic-link/OTP only reachable for existing users (confirm `create_user` is refused) · password sign-in must stay enabled **only** because `register-device` uses it · Auth admin routes reachable only with the secret key · Data API exposed schemas = `api` only (and `graphql_public` not exposed) · hosted *Auth rate limits* configured (they are a second line; local ones were inert without the header setting). Capacity alternative to evaluate on hosted: replace the password grant with `admin/generate_link` + `verify` so no password ever exists (not tested here).

## 4. Keyed, privacy-safe rate limiting — `test_s4_ratelimit.py`
* **Subject = `"o1:" + HMAC-SHA256(ORIGIN_PEPPER, "ip|" + last-XFF-hop)`** computed inside the Edge Function. Test reproduced the stored subject from the gateway peer address with the pepper (and proved it differs from sha256(ip), truncated sha256 and a wrong-key HMAC). The pepper exists only as a function secret; `o1` is a version tag so a rotation can drop old subjects.
* **No raw network address is stored anywhere**: a regex sweep of every text cell of every `gem` table after sending forged addresses finds no IPv4; no column named ip/inet exists (static test).
* No trust in client-supplied forwarding headers: only the **last** hop (gateway-appended locally) is used; `Forwarded`, `CF-Connecting-IP`, `True-Client-IP`, a forged `X-Real-IP` and earlier XFF hops are ignored (30-way test above). A missing header maps to **one shared bucket** — fail closed, never unlimited. Hosted: UNVERIFIED (§5).
* Dimensions implemented: **origin** (sign-up 10/h; recovery failures 5/15 min), **install-id** (sign-up 5/day — *soft*), **session/uid** (recovery failures 10/h), **account** (code issuance 10/day, recovery successes 10/day, purchase attempts 60/h), **global** (sign-up 300/h, recovery failures 200/h).
* Correctness: fixed window per (dimension, subject), opened by the first counted hit, denied requests never extend or open one (test). 20 concurrent wrong recovery guesses from one origin → **exactly 5 × 400 + 15 × 429** (counter stays 5). `rl_hit` under 60-way concurrency admits **exactly the cap (17)**. Per-uid dimension trips from 10 different origins; global trips on its own; successes are not counted as failures; the account cap refuses with `consumed:false`.
* Fail closed: limiter write failure → sign-up 503 (no account), purchase 503, issue 500/503, recovery redemption rolls back whole (`consumed:false`, code usable afterwards).
* Retention: counters expire with their window and are deleted 2 days later by `app.cleanup_expired` (see the Recovery & Retention doc).

### 4.1 Evaluation of control dimensions and how identifiers can be forged or reset
| Control | Strength | How it is defeated | Decision |
|---|---|---|---|
| Per origin (IP HMAC) | stops one host hammering | VPN/rotating IPs; **shared carrier NAT (CGNAT), school/home Wi-Fi share a bucket** (self-lockout of families) | keep, tolerant values, `Retry-After`, never the only control |
| Per install-id | none against an adversary | the id is a client-chosen random UUID: trivially forged, reset by reinstall/clear-data | soft hint only (stops buggy retry loops); no hardware/advertising id (child-directed, AD_ID stripped) |
| Per session/uid | independent of headers | a fresh account resets it | covers account-reuse brute force |
| Per account | strong for money/recovery abuse | needs a valid account | caps issue/redeem/purchase attempts |
| Global | circuit breaker | a distributed attacker can trip it (DoS of recovery/sign-up, **never takeover**) | accepted trade-off, documented |
| Attestation (Play Integrity / App Attest) | the only real anti-farming control | — | **not built**; separate owner/legal decision |

## 5. Trusted-proxy state — hosted gateway header behaviour is UNVERIFIED
Local: Kong overwrites `x-real-ip`, **appends** the TCP peer to a client-supplied `x-forwarded-for`; other headers pass through. Hosted likely adds edge/CDN hops — if "last hop" is the CDN, everyone shares one bucket (self-DoS); if "first hop" were used, it is attacker-controlled. The deployed rule must be **measured**, with the controlled procedure in `s4/diagnostics/README.md` (a gated, self-expiring, value-free probe, deployed from a scratch copy for ≤ 1 h and then deleted and verified deleted). **No diagnostic function exists in the deployable package**; a static test fails if one appears; the template echoes no header value, cookie, token, key or IP (only counts, booleans, and the hop index of the tester's own known address).

## 6. Settings that CANNOT be validated until hosted staging (checklist, all UNVERIFIED)
Asymmetric signing key active and JWKS reachable by the Edge runtime with the publishable key header (the function fails closed with 503 otherwise) · exact issuer string (`GEM_JWT_ISSUER`) · legacy `anon`/`service_role` keys disabled and legacy secret revoked (rollback ability uncertain → rehearse on a throwaway project) · behaviour of auto-injected `SUPABASE_*` variables after legacy-key disable (S4 does not rely on them except `SUPABASE_URL`) · secret-key (`sb_secret_…`) acceptance by the Auth admin API behind the hosted gateway · email provider on / sign-up off combination · Auth rate limits · Data API exposed-schemas setting · pooler (transaction mode) behaviour of advisory locks and `prepare:false` (documented only) · statement/lock timeouts of a hosted `gem_edge` · whether `postgres` may create the role/triggers on `auth.users` in the hosted migration path · sign-in token lifetime vs `jwt_expiry` (local 3600 s; shorter is optional now that reads are session-checked) · logs retention (Free: 1 day) · CORS for Edge Functions (not needed for a native client).

## 7. Recovery-session revocation (summary; details in the Recovery doc)
Revoked devices fail all `api.*` calls with `DEVICE_REVOKED` and all Edge calls with 401/403; they cannot issue codes, cannot redeem (a revoked uid is refused with `DEVICE_REVOKED` at the database even if the Edge were bypassed) and cannot be re-linked by any code. Auth sessions themselves are not deleted (hosted Auth-side session purge is UNVERIFIED); the gem surface is what is revoked.
