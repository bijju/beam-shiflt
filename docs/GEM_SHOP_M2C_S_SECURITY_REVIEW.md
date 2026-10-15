# Gem Shop — M2C-S Security Review (local spike, 2026-10-14)

Scope: the PostgreSQL model, privilege design, verification boundary and recovery codes in `experiments/gem_backend_spike/`.
Evidence = the 202-test local run (see `reports/M2C_S_SPIKE_RESULTS.md`). This is **not** a review of a production system, of
Supabase itself, of any store API, or of the Godot client. Everything labelled UNVERIFIED was not exercised.

## 1. Threats tested and outcome

| # | Threat | Control | Result |
|---|---|---|---|
| 1 | Forged purchase claim (token the store never issued) | Only a trusted verification `Decision` reaches the DB | REJECTED, nothing written |
| 2 | Token replay, same account | Unique token-hash / transaction id + wallet lock | duplicate returned, 1 credit (also 50-way concurrent) |
| 3 | Token replay by another account | Account binding check; DB `PURCHASE_OWNED_BY_OTHER_ACCOUNT` as backstop | blocked at both layers; 30 races × 10 accounts (Google + Apple): 0 cross-account credits |
| 4 | Account-id substitution in the request | Account comes only from the validated session; mismatching `account_id` rejected | REJECTED |
| 5 | Client-supplied gem quantity | No function takes a quantity; credit = `gem.products` row; mismatching `claimed_gems` rejected as tampering | HELD |
| 6 | Modified transaction identifier | A different id is a different (unissued) purchase → verification fails | REJECTED |
| 7 | Direct table writes by a client | No DML grants; RLS; ledger immutable (trigger) | all 17 attempted statements denied |
| 8 | Calling privileged functions | `PUBLIC` EXECUTE revoked; `app.*` only to `service_role` | 11/11 denied |
| 9 | Cross-account read | RLS `account_id = auth.uid()`, column grants hide hashes | 0 rows; hash/server-only tables denied |
| 10 | `anon` role | no schema/table/function access | denied |
| 11 | Expired / forged / `alg:none` / wrong-role JWT | validation + clock | REJECTED (emulated provider) |
| 12 | Refresh-token theft/reuse | rotation + family revocation on reuse | HELD (emulated provider) |
| 13 | Recovery-code guessing | 160-bit code, per-client and global failure limits, uniform error | HELD; correct code refused to a throttled client |
| 14 | Recovery-code replay / dual use | single use + rotation; row lock | 1 of 20 concurrent redemptions succeeds |
| 15 | Plaintext secrets at rest | HMAC-peppered code hash; only SHA-256 of purchase tokens | pg_dump scan: no plaintext code, no raw token |
| 16 | Search-path / default-privilege traps | every `SECURITY DEFINER` pins `search_path`; function default privileges revoked | HELD (checked by catalog queries) |
| 17 | Money lost to partial writes | single transaction; fault injected at the last statement | full rollback; retry credits once |

## 2. Residual risks (unresolved — do not describe the system as "secure")

**R1 — Identity is only as strong as the layer that sets it.** `auth.uid()` reads a session setting. Anyone holding raw database
credentials can set it themselves (pinned by `test_residual_risk_raw_db_credentials…`). The model is safe only if clients never receive
DB credentials and reach Postgres solely through the (UNVERIFIED) PostgREST/Edge layer with verified JWTs.

**R2 — Hosted Supabase defaults differ from this model.** Supabase's `service_role` bypasses RLS and holds broad grants; this
spike deliberately gave it SELECT + `EXECUTE app.*` only. Reproducing that on hosted Supabase (explicit REVOKEs, non-exposed schemas, Data API settings) is
UNVERIFIED. A leaked service key on default grants could write the ledger directly.

**R3 — Store verification is a double.** Real Google/Apple response shapes, error semantics, pending/refund/voided flows,
OCSP and certificate rotation, and RTDN/ASSN delivery are UNVERIFIED. The binding mechanism (`obfuscatedExternalAccountId` / `appAccountToken`) must be proven on
real sandbox purchases; if a store cannot carry it reliably the cross-account guard falls back to the DB unique index only (which does
stop double credit but cannot tell *which* account should have been credited).

**R4 — Reward claims are unprovable.** Without an authoritative gameplay server the client can claim any valid first-clear key.
Bounded to 60/hour/account and 10 earned gems each, but anonymous accounts are free to create; farming yields only *earned* gems (no cash value, reduces hint/reset ad revenue).
Mitigations (rate limits on sign-up, device attestation) are UNVERIFIED. The two-bucket wallet keeps this from touching paid gems.

**R5 — Recovery-code trade-offs.** (a) A distributed attack can lock all recovery for an hour (global ceiling) — availability for security. (b) The per-client limiter is only as good as the `client_key` the
Edge layer derives (IP/device fingerprints are spoofable or shared behind carrier NAT). (c) The code is a bearer secret: whoever holds it owns the wallet; a child may lose or share it.
(d) A recovered account orphans the empty one created on reinstall. (e) Child-audience eligibility and the UX of showing/storing a code need privacy/legal review.

**R6 — Refund policy unresolved.** `debt` locks spending; `purchased_only` leaks unspent value to buy→spend→refund. No policy is approved.
Refund events arriving *before* the purchase is known return `PURCHASE_NOT_FOUND` (no tombstone) — a reorder race to design for.

**R7 — Failure modes not covered.** Backup restore / PITR (a restore can lose recent ledger rows while the store has already consumed the purchase → needs
store-report reconciliation), replica failover, pooler transaction mode, clock skew, partial regional outage. Isolation was READ COMMITTED only.

**R8 — Ledger-vs-wallet drift is detected, not prevented by constraint.** `wallet_consistency_violations()` found nothing in the run, but nothing stops a privileged
caller (owner/superuser) from editing a wallet row directly; a deferred constraint trigger or nightly job with alerting is needed.

**R9 — Gem cap.** A purchase that would push the purchased balance over 999,999,999 fails on the CHECK after the user paid; unreachable with the proposed packs but the failure path is not user-friendly.

**R10 — Supply chain.** PostgreSQL binaries used locally are unsigned (hash recorded); `app-store-server-library` and PyJWT are third-party code. Edge Function dependencies are UNVERIFIED.

**R11 — Client side is untouched.** Everything about the Godot client, the iOS plugin blocker, local-wallet trust (`SaveManager.gems` must never be treated as paid currency) and UI is out of scope and unchanged.

## 3. What this review does NOT clear

Production billing, any store registration, any privacy-policy/Data Safety/App Privacy statement about a server wallet, child-directed
(COPPA/Families) review of account creation and recovery, or any claim that the design is "secure" beyond the tested properties above.
