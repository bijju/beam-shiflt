# Gem Shop — M2C-S Decision Gate (2026-10-14)

D143/D144 remain **proposals**; this gate records *spike findings*, not owner approvals. A local spike does not authorize production
billing and does not prove live store compatibility.

## Verdict: **CONDITIONAL GO** to a *staging-only* M2C backend foundation. iOS gem purchases: **BLOCKED**. Production billing: **NOT authorized**.

Rationale: the hard part that the plan stood on — *one verified store transaction ⇒ at most one durable credit, under concurrency,
replay, failure and crash* — held in 202 local tests and survived a mutation check. What was **not** proven is everything that needs
Docker/Supabase, real stores, or a device.

## Exit criteria

| # | Criterion | Class | Evidence / condition |
|---|---|---|---|
| 1 | Local PostgreSQL atomic fulfilment works | **PASS** | 39 tests; fault injected at last statement rolls back fully |
| 2 | Concurrent duplicate purchases cannot double-credit | **PASS** | 50-way ×11 rounds; 30 cross-account races of 10 accounts each; mutant M1 shows the unique index is load-bearing. Local, READ COMMITTED, single node only |
| 3 | Client identities cannot directly credit gems | **PASS** (local role model) | 17 write statements + 11 function calls denied. **Condition:** hosted Supabase grants/`service_role` defaults UNVERIFIED (R2); raw-DB-credential spoofing is an accepted architectural assumption (R1) |
| 4 | Wallet operations enforce account isolation | **PASS** | RLS + RPC without account parameter; tested read and write paths |
| 5 | Recovery codes not trivially replayed or guessed | **CONDITIONAL** | 160-bit, single-use, rotated, rate-limited, uniform errors — but recovery-DoS trade-off, spoofable client key, bearer-secret UX and child/legal review open (R5) |
| 6 | Failed transactions roll back cleanly | **PASS** | rollback, killed backends, restart, immediate-stop crash |
| 7 | Synthetic purchase verification cannot be bypassed | **CONDITIONAL** | cannot be bypassed *by the double*; real Google/Apple behaviour, binding fields and OCSP UNVERIFIED (R3) |
| 8 | Retry/recovery flows preserve ledger consistency | **PASS** | ledger==wallet after every scenario; restore/PITR/failover NOT tested (R7) |
| 9 | No production credentials or services used | **PASS** | localhost only; throwaway secrets; no store/cloud call |
| 10 | Critical tests pass with no unresolved security failure | **PASS** | 202/202; residual risks listed in the security review are *unresolved designs*, not failing tests |
| — | Supabase Auth / PostgREST / Edge Functions / Vault / hosted runtime | **UNVERIFIED** | no Docker, no Supabase CLI, no Deno on the machine |
| — | Apple server verification (library level) | **PASS** (synthetic) / real Apple **UNVERIFIED** | official library accepts a conforming synthetic chain |
| — | iOS consumable purchase flow | **BLOCKED** | godot-store-kit v1.5.0 hides consumables and finishes before verification; unaffected by this spike |

## Conditions before any M2C code is trusted

1. **Run the same migration + suite on a real local Supabase stack** (Docker + Supabase CLI; needs your approval to install) and fix whatever hosted defaults change (R2). Until then "Supabase" is an assumption; plain Postgres is the only thing proven.
2. Owner decisions still open (unchanged from D143/D144): Supabase vs alternative, wallet-only exception to "no cloud/sync", migration (recommend none), refund policy (spike recommends `purchased_only` → `restrict` on repeats, no debt), catalog, recovery-code UX for children.
3. Privacy policy, `PRIVACY_AUDIT.md`, Play Data safety, App Privacy and Families/COPPA review **in the same change** as any server wallet (D144 finding).
4. A separate plugin/device investigation resolves the iOS consumable blocker (patched plugin or notification-driven fulfilment).
5. Real sandbox/test-track proof of the account-binding fields and pending/refund flows (Android first).
6. Add before staging: ledger/wallet drift alert, store-completion sweeper, reconciliation against store reports, sign-up rate limiting, refund-before-purchase tombstone, deletion/retention policy.

## Proposed next milestone (not started)

**M2C-S2 — Supabase-stack parity run.** With approval to install Docker + Supabase CLI: apply `0001_core.sql` through `supabase start`,
exercise it through PostgREST with real anonymous-auth JWTs, port `FulfillmentService` to a Deno Edge Function with fake verifiers, re-run the
suite, and report deltas (grants, RLS bypass, pooler, Edge cold-start/timeouts). Then, only with owner sign-off, **M2C** staging foundation (Android sandbox first).
Do not begin it without explicit approval.

---

## Addendum - M2C-S2 result (2026-10-14): Supabase-stack parity run DONE (local only)

Full report: [`GEM_SHOP_M2C_S2_REPORT.md`](GEM_SHOP_M2C_S2_REPORT.md). Verdict **unchanged**: CONDITIONAL GO (staging-only foundation), iOS BLOCKED, production billing NOT authorized.

| Earlier status | After S2 |
|---|---|
| Condition 1 - run the suite on a real local Supabase stack | **MET (local).** S1 suite 202/202 on Supabase Postgres 17; new 98-test HTTP suite 98/98 against real GoTrue, PostgREST, Kong and Edge Functions (Deno). |
| Supabase Auth / PostgREST / Edge Functions "UNVERIFIED" | **RAN locally.** Hosted behaviour still UNVERIFIED. |
| Criterion 3 condition R2 (hosted grants / `service_role` defaults) | **Resolved for local:** default privileges only touch `public`; real `service_role` has BYPASSRLS but still no write grants on gem tables. Hosted: UNVERIFIED. |
| Criterion 7 (synthetic verification) | Same: bypass-proof against the **double** only; the S2 receipt format is the spike's own HMAC double. |
| New open items (S2 findings F1-F6) | F1 refresh reuse detection not observed; F2 logout leaves the access token valid at PostgREST until `exp`; F3 anonymous sign-up throttle not observed; F4 legacy HS256 secret trusted locally; F5 recovery rate-limit key (spoofable header fixed, hosted header chain UNVERIFIED); F6 recovery code consumed before the non-empty-device refusal. |
| Design deltas | `sub` is Supabase's user id, so recovery needs an account-link table (`gem.account_links`); wallet provisioning moved to an `auth.users` trigger. |

Conditions 2-6 above are unchanged and still open. Still not authorized: any M2C implementation, hosted Supabase project, store API call, or gem-crediting code in the game.
