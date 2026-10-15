-- M2C-S4 STAGING CANDIDATE 4/4 — the client RPC surface and the complete privilege model.
set search_path = pg_catalog;

-- ---------- api: the ONLY schema PostgREST exposes. Identity comes solely from the verified JWT + a LIVE session; no amounts,
-- account ids or prices are ever accepted from the caller. Reads check the session too (closes the S2.1 "forged token can read" residual).
create function api.get_wallet() returns jsonb language plpgsql security definer
set search_path = pg_catalog, pg_temp as $$
declare v_uid uuid := app.assert_session_valid();
begin
  return app.wallet_json(app.resolve_account(v_uid));
end $$;

create function api.spend_gems(p_key text, p_reason text) returns jsonb language plpgsql security definer
set search_path = pg_catalog, pg_temp as $$
declare v_uid uuid := app.assert_session_valid(); v_cost int;
begin
  select int_value into v_cost from gem.config
   where key = case p_reason when 'hint' then 'cost_hint' when 'reset' then 'cost_reset' end;
  if v_cost is null then raise exception 'INVALID_REASON'; end if;
  return app.spend_gems(app.resolve_account(v_uid), p_key, p_reason, v_cost);
end $$;

create function api.claim_level_reward(p_key text) returns jsonb language plpgsql security definer
set search_path = pg_catalog, pg_temp as $$
declare v_uid uuid := app.assert_session_valid();
begin
  return app.claim_reward(app.resolve_account(v_uid), p_key);
end $$;

-- ---------- privileges: deny by default, then grant the minimum, per function ----------
-- 1. nothing for PUBLIC / API roles anywhere in the three schemas
revoke all on schema gem, app, api from public;
revoke all on all tables in schema gem from public;
revoke all on all sequences in schema gem from public;
revoke all on all functions in schema gem, app, api from public;
alter default privileges in schema gem, app, api revoke all on tables from public;
alter default privileges in schema gem, app, api revoke all on sequences from public;
alter default privileges in schema gem, app, api revoke all on functions from public;
revoke all on schema gem, app, api from anon, authenticated, service_role;
revoke all on all tables in schema gem from anon, authenticated, service_role;
revoke all on all sequences in schema gem from anon, authenticated, service_role;
revoke all on all functions in schema gem, app, api from anon, authenticated, service_role;

-- 2. clients: three RPCs, nothing else (no table privilege at all)
grant usage on schema api to authenticated;
grant execute on function api.get_wallet(), api.spend_gems(text, text), api.claim_level_reward(text) to authenticated;

-- 3. gem_edge (Edge Functions): NO table privileges. Execute on exactly the reviewed functions it needs.
grant usage on schema app to gem_edge;
grant execute on function
  app.session_is_live(uuid, uuid), app.resolve_account(uuid), app.product_gems(text),
  app.fulfill_purchase(uuid, text, text, text, text, text, text, int, boolean),
  app.record_verification_attempt(uuid, text, text, text, text, int, int),
  app.mark_store_completed(uuid),
  app.signup_gate(text, text, int, int, int, int, int),
  app.rl_hit(text, text, int, int, boolean, int),
  app.issue_recovery_code(uuid, uuid, text, text, int, boolean),
  app.redeem_lost_device(text, text, text, uuid, boolean, boolean),
  app.redeem_add_device(text, text, uuid, boolean)
  to gem_edge;
-- NOT granted to any API/Edge role (owner / operator only): app.spend_gems, app.claim_reward, app.apply_refund, app.create_account,
-- app.redeem_recovery, app.rec_fail, app.rl_add, app.rl_lock, app.cleanup_expired, app.wallet_consistency_violations, app.assert_session_valid,
-- app.wallet_json, trigger functions.
