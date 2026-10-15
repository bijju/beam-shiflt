# Controlled hosted diagnostics (template, NOT deployable by default)

Purpose: the ONE measurement the staging plan needs that cannot be done locally - which `X-Forwarded-For` hop (if any) the hosted gateway sets
trustworthily. Everything else is read from the dashboard.

Never deploy a function that echoes authorization headers, cookies, tokens, keys or the caller's address. `header_probe/index.ts` echoes none of them.

## Procedure (hosted staging only, after explicit owner approval - nothing here is run in M2C-S4)
1. Generate `DIAG_TOKEN` (>= 32 random bytes, hex) and `DIAG_EXPIRES_AT` (= now + 3600 s). Set both as function secrets. Never in the repo.
2. Copy `header_probe/` to `supabase/functions/header-probe/` in a **scratch branch/worktree** (never on the main package), `verify_jwt = false`.
3. Deploy ONLY that function. Call it from (a) home Wi-Fi, (b) a mobile hotspot, each sending `{"my_ip": "<your public IP>"}`, with and without a forged `X-Forwarded-For`.
4. Record the observed rule (hop index from the right, header shape) in `GEM_SHOP_M2C_S4_AUTH_SECURITY.md` with the date.
5. **Mandatory removal**: delete the function from the project, unset both secrets, delete the scratch copy, and verify with `supabase functions list`
   (and an unauthenticated call returning 404) that it is gone. A leftover probe expires on its own (`DIAG_EXPIRES_AT`) and answers 404, but removal is still required.
6. Encode the recorded rule in `originKey()` (`_shared/common.ts`) and add a startup self-test that fails closed if the shape changes.
