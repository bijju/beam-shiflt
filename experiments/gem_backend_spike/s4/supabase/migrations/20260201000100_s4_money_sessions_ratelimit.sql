-- M2C-S4 STAGING CANDIDATE 2/4 — money core, session validity, keyed rate-limit primitives.
-- Function hygiene (reviewed, enforced by tests/test_s4_package.py):
--   * every function is SECURITY DEFINER with `set search_path = pg_catalog, pg_temp` and fully schema-qualified references
--     (pg_temp is explicit and LAST so a session cannot shadow anything);
--   * ownership = the migration role (`postgres`); no function is owned by a superuser-only role we create;
--   * EXECUTE is revoked from PUBLIC in migration 4 and granted per function, never per schema.
set search_path = pg_catalog;

create function app.wallet_json(p_account uuid) returns jsonb
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select jsonb_build_object('earned', earned_balance, 'purchased', purchased_balance, 'debt', debt,
         'balance', earned_balance + purchased_balance, 'version', version)
  from gem.wallets where account_id = p_account $$;

create function app.product_gems(p_product text) returns int
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select gems from gem.products where product_id = p_product and active $$;

-- ---------- session validity (no "direct SQL" bypass: claims are always required) ----------
create function app.session_is_live(p_uid uuid, p_sid uuid) returns boolean
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select exists (select 1 from auth.sessions s where s.id = p_sid and s.user_id = p_uid and (s.not_after is null or s.not_after > now()))
     and not exists (select 1 from gem.revoked_auth_users r where r.auth_uid = p_uid) $$;

-- PostgREST verifies only signature/expiry. The JWT carries `session_id`; a local lookup makes logout / revoke-others immediate
-- and refuses tokens that carry no session (e.g. forged with a shared secret) for EVERY api function, reads included.
create function app.assert_session_valid() returns uuid
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
declare v_raw text := current_setting('request.jwt.claims', true); v_uid uuid; v_sid uuid;
begin
  v_uid := auth.uid();
  if v_uid is null then raise exception 'UNAUTHENTICATED'; end if;
  begin v_sid := nullif(v_raw::jsonb ->> 'session_id', '')::uuid; exception when others then v_sid := null; end;
  if v_sid is null then raise exception 'SESSION_REQUIRED' using errcode = '28000'; end if;
  if exists (select 1 from gem.revoked_auth_users where auth_uid = v_uid) then raise exception 'DEVICE_REVOKED' using errcode = '28000'; end if;
  if not app.session_is_live(v_uid, v_sid) then raise exception 'SESSION_REVOKED' using errcode = '28000'; end if;
  return v_uid;
end $$;

create function app.resolve_account(p_uid uuid) returns uuid
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $$
begin
  if exists (select 1 from gem.revoked_auth_users where auth_uid = p_uid) then return null; end if;
  return coalesce((select account_id from gem.account_links where auth_uid = p_uid), p_uid);
end $$;

-- ---------- accounts ----------
create function app.create_account(p_id uuid, p_kind text default 'anonymous') returns uuid
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
begin
  insert into gem.accounts(id, kind) values (p_id, p_kind) on conflict (id) do nothing;
  insert into gem.wallets(account_id) values (p_id) on conflict (account_id) do nothing;
  return p_id;
end $$;

-- ---------- purchases ----------
create function app.fulfill_purchase(
  p_account uuid, p_store text, p_txn text, p_token_hash text, p_order_id text,
  p_product text, p_env text, p_quantity int, p_binding_ok boolean) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare
  v_gems int; v_w gem.wallets; v_ex gem.store_purchases; v_id uuid; v_settle bigint; v_acct_status text;
begin
  if p_store is null or p_store not in ('google_play','app_store') then raise exception 'INVALID_STORE'; end if;
  if p_store = 'google_play' and coalesce(p_token_hash,'') = '' then raise exception 'MISSING_TRANSACTION_IDENTITY'; end if;
  if p_store = 'app_store' and coalesce(p_txn,'') = '' then raise exception 'MISSING_TRANSACTION_IDENTITY'; end if;
  if p_store = 'google_play' and p_token_hash !~ '^[0-9a-f]{64}$' then raise exception 'MISSING_TRANSACTION_IDENTITY'; end if;
  if p_quantity is distinct from 1 then raise exception 'INVALID_QUANTITY'; end if;
  if not coalesce(p_binding_ok, false) then raise exception 'ACCOUNT_BINDING_FAILED'; end if;
  if p_env is null or p_env not in ('production','sandbox','test') then raise exception 'INVALID_ENVIRONMENT'; end if;
  select gems into v_gems from gem.products where product_id = p_product and active;
  if v_gems is null then raise exception 'UNKNOWN_PRODUCT'; end if;

  select * into v_w from gem.wallets where account_id = p_account for update;   -- serialises every operation on one wallet
  if not found then raise exception 'ACCOUNT_NOT_FOUND'; end if;

  select * into v_ex from gem.store_purchases
   where store = p_store and ((p_store='google_play' and purchase_token_hash = p_token_hash)
                           or (p_store='app_store' and store_transaction_id = p_txn));
  if not found then
    select status into v_acct_status from gem.accounts where id = p_account;
    if v_acct_status <> 'active' then raise exception 'PURCHASES_SUSPENDED'; end if;
    begin
      insert into gem.store_purchases(account_id, store, store_transaction_id, order_id, purchase_token_hash,
          product_id, gems, environment, status, quantity, binding_ok)
      values (p_account, p_store, p_txn, p_order_id, p_token_hash, p_product, v_gems, p_env, 'verified', 1, true)
      returning id into v_id;
    exception when unique_violation then
      select * into v_ex from gem.store_purchases
       where store = p_store and ((p_store='google_play' and purchase_token_hash = p_token_hash)
                               or (p_store='app_store' and store_transaction_id = p_txn));
      if not found then raise exception 'UNIQUE_VIOLATION_UNRESOLVED'; end if;
    end;
  end if;

  if v_ex.id is not null then
    if v_ex.account_id <> p_account then raise exception 'PURCHASE_OWNED_BY_OTHER_ACCOUNT'; end if;
    if v_ex.product_id <> p_product then raise exception 'PURCHASE_EVIDENCE_MISMATCH'; end if;
    return jsonb_build_object('purchase_id', v_ex.id, 'status', v_ex.status, 'store_state', v_ex.store_state,
      'gems', v_ex.gems, 'duplicate', true, 'wallet', app.wallet_json(p_account));
  end if;

  v_settle := least(v_w.debt, v_gems);
  insert into gem.wallet_ledger(account_id, entry_type, purchased_delta, debt_delta, earned_after, purchased_after,
      debt_after, reason, purchase_id, idempotency_key)
  values (p_account, 'purchase_credit', v_gems - v_settle, -v_settle, v_w.earned_balance,
      v_w.purchased_balance + v_gems - v_settle, v_w.debt - v_settle, 'pack:' || p_product, v_id, 'purchase:' || v_id);
  update gem.wallets set purchased_balance = purchased_balance + v_gems - v_settle, debt = debt - v_settle,
      version = version + 1, updated_at = now() where account_id = p_account;
  update gem.store_purchases set status = 'fulfilled', fulfilled_at = now() where id = v_id;
  return jsonb_build_object('purchase_id', v_id, 'status', 'fulfilled', 'store_state', 'purchased', 'gems', v_gems,
    'debt_settled', v_settle, 'duplicate', false, 'wallet', app.wallet_json(p_account));
end $$;

create function app.mark_store_completed(p_purchase uuid) returns void
language sql security definer set search_path = pg_catalog, pg_temp as $$
  update gem.store_purchases set status='store_completed', store_completed_at=now()
   where id = p_purchase and status = 'fulfilled' $$;

create function app.record_verification_attempt(p_account uuid, p_store text, p_evidence text, p_result text,
   p_error text, p_attempts int, p_latency int) returns void
language sql security definer set search_path = pg_catalog, pg_temp as $$
  insert into gem.purchase_verification_attempts(account_id, store, evidence_key, result, error_code, attempts, latency_ms)
  values (p_account, p_store, p_evidence, p_result, p_error, p_attempts, p_latency) $$;

-- ---------- spending / rewards / refunds ----------
create function app.spend_gems(p_account uuid, p_key text, p_reason text, p_cost int) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare v_w gem.wallets; v_e bigint; v_p bigint; v_old gem.wallet_ledger;
begin
  if p_cost is null or p_cost <= 0 then raise exception 'INVALID_COST'; end if;
  if coalesce(p_key,'') = '' then raise exception 'MISSING_IDEMPOTENCY_KEY'; end if;
  select * into v_w from gem.wallets where account_id = p_account for update;
  if not found then raise exception 'ACCOUNT_NOT_FOUND'; end if;
  select * into v_old from gem.wallet_ledger where account_id = p_account and idempotency_key = p_key;
  if found then
    if v_old.entry_type <> 'spend' or v_old.reason <> p_reason then raise exception 'IDEMPOTENCY_KEY_REUSED'; end if;
    return jsonb_build_object('replay', true, 'wallet', app.wallet_json(p_account));
  end if;
  if v_w.debt > 0 then raise exception 'DEBT_OUTSTANDING'; end if;
  if v_w.earned_balance + v_w.purchased_balance < p_cost then raise exception 'INSUFFICIENT_GEMS'; end if;
  v_e := least(v_w.earned_balance, p_cost); v_p := p_cost - v_e;       -- earned first
  insert into gem.wallet_ledger(account_id, entry_type, earned_delta, purchased_delta, earned_after, purchased_after,
      debt_after, reason, idempotency_key)
  values (p_account, 'spend', -v_e, -v_p, v_w.earned_balance - v_e, v_w.purchased_balance - v_p, v_w.debt, p_reason, p_key);
  update gem.wallets set earned_balance = earned_balance - v_e, purchased_balance = purchased_balance - v_p,
      version = version + 1, updated_at = now() where account_id = p_account;
  return jsonb_build_object('replay', false, 'wallet', app.wallet_json(p_account));
end $$;

create function app.claim_reward(p_account uuid, p_key text) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare v_w gem.wallets; v_amt int; v_n int; v_ok boolean := false; v_lvl int;
begin
  -- format + range validation only: there is no authoritative gameplay server, so this cannot prove a level was played.
  if p_key ~ '^p\|[1-9][0-9]{0,3}\|[1-6]$' then v_lvl := split_part(p_key,'|',2)::int; v_ok := v_lvl <= 4000;
  elsif p_key ~ '^c\|[1-9][0-9]{0,2}$' then v_lvl := split_part(p_key,'|',2)::int; v_ok := v_lvl <= 140; end if;
  if not v_ok then raise exception 'INVALID_REWARD_KEY'; end if;
  select * into v_w from gem.wallets where account_id = p_account for update;
  if not found then raise exception 'ACCOUNT_NOT_FOUND'; end if;
  if exists (select 1 from gem.reward_claims where account_id = p_account and reward_key = p_key) then
    return jsonb_build_object('credited', false, 'wallet', app.wallet_json(p_account));
  end if;
  select int_value into v_amt from gem.config where key = 'reward_first_clear';
  select count(*) into v_n from gem.wallet_ledger where account_id = p_account and entry_type='reward'
     and created_at > now() - interval '1 hour';
  if v_n >= (select int_value from gem.config where key='reward_hourly_cap') then raise exception 'RATE_LIMITED'; end if;
  insert into gem.reward_claims(account_id, reward_key, amount) values (p_account, p_key, v_amt);
  insert into gem.wallet_ledger(account_id, entry_type, earned_delta, earned_after, purchased_after, debt_after,
      reason, ref_id, idempotency_key)
  values (p_account, 'reward', v_amt, v_w.earned_balance + v_amt, v_w.purchased_balance, v_w.debt, 'first_clear', p_key, 'reward:' || p_key);
  update gem.wallets set earned_balance = earned_balance + v_amt, version = version + 1, updated_at = now()
   where account_id = p_account;
  return jsonb_build_object('credited', true, 'amount', v_amt, 'wallet', app.wallet_json(p_account));
end $$;

create function app.apply_refund(p_store text, p_event_id text, p_txn text, p_token_hash text, p_kind text, p_policy text)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare v_p gem.store_purchases; v_w gem.wallets; v_r gem.refund_records; v_deb int; v_short int; v_rid uuid; v_dd int;
begin
  if coalesce(p_event_id,'') = '' then raise exception 'MISSING_EVENT_ID'; end if;
  if p_policy not in ('debt','purchased_only','restrict') then raise exception 'INVALID_POLICY'; end if;
  select * into v_p from gem.store_purchases where store = p_store and
     ((p_store='google_play' and purchase_token_hash = p_token_hash) or (p_store='app_store' and store_transaction_id = p_txn));
  if not found then raise exception 'PURCHASE_NOT_FOUND'; end if;
  select * into v_w from gem.wallets where account_id = v_p.account_id for update;
  select * into v_r from gem.refund_records where (store = p_store and store_event_id = p_event_id)
     or (purchase_id = v_p.id and kind = p_kind);
  if found then
    return jsonb_build_object('duplicate', true, 'debited', v_r.debited, 'shortfall', v_r.shortfall,
      'wallet', app.wallet_json(v_p.account_id));
  end if;
  if v_p.status = 'verified' then raise exception 'PURCHASE_NOT_FULFILLED'; end if;
  v_deb := least(v_w.purchased_balance, v_p.gems); v_short := v_p.gems - v_deb;
  v_dd := case when p_policy='debt' then v_short else 0 end;
  v_rid := gen_random_uuid();
  insert into gem.refund_records(id, purchase_id, store, store_event_id, kind, policy, gems, debited, shortfall)
  values (v_rid, v_p.id, p_store, p_event_id, p_kind, p_policy, v_p.gems, v_deb, v_short);
  insert into gem.wallet_ledger(account_id, entry_type, purchased_delta, debt_delta, earned_after, purchased_after, debt_after,
      reason, ref_id, purchase_id, idempotency_key)
  values (v_p.account_id, 'refund_debit', -v_deb, v_dd, v_w.earned_balance,
      v_w.purchased_balance - v_deb, v_w.debt + v_dd, 'refund:' || p_policy, v_rid::text, v_p.id, 'refund:' || v_rid);
  update gem.wallets set purchased_balance = purchased_balance - v_deb, debt = debt + v_dd,
      version = version + 1, updated_at = now() where account_id = v_p.account_id;
  update gem.store_purchases set store_state = 'refunded' where id = v_p.id;
  if p_policy = 'restrict' and v_short > 0 then
    update gem.accounts set status = 'purchases_suspended' where id = v_p.account_id;
  end if;
  return jsonb_build_object('duplicate', false, 'debited', v_deb, 'shortfall', v_short,
    'wallet', app.wallet_json(v_p.account_id));
end $$;

create function app.wallet_consistency_violations() returns table(account_id uuid, detail text)
language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select w.account_id, 'earned/purchased/debt != ledger sum'::text
  from gem.wallets w left join (
     select l.account_id, sum(earned_delta) e, sum(purchased_delta) p, sum(debt_delta) d
       from gem.wallet_ledger l group by 1) l on l.account_id = w.account_id
  where w.earned_balance <> coalesce(l.e,0) or w.purchased_balance <> coalesce(l.p,0) or w.debt <> coalesce(l.d,0)
$$;

-- ---------- keyed rate-limit primitives ----------
-- `subject` is always an HMAC (origin / install), an auth uid, an account id or '*'. Raw network addresses never reach the DB.
-- Fixed window per (dimension, subject) opened by the first counted hit; a denied request never extends or opens a window.
create function app.rl_lock(p_dim text, p_subject text) returns void
language sql security definer set search_path = pg_catalog, pg_temp as $$
  select pg_advisory_xact_lock(hashtextextended('beamshift_rl|' || p_dim || '|' || p_subject, 0)) $$;

create function app.rl_hit(p_dim text, p_subject text, p_max int, p_window_s int,
                           p_consume boolean default true, p_cost int default 1) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare v_row gem.rate_limit_counters; v_hits int := 0; v_start timestamptz := now();
begin
  if coalesce(p_dim,'') = '' or coalesce(p_subject,'') = '' or p_max < 1 or p_window_s < 1 or p_cost < 1 then
    raise exception 'RL_BAD_ARGS';
  end if;
  if p_consume then perform app.rl_lock(p_dim, p_subject); end if;      -- peeks are lock-free; the caller serialises when it needs exactness
  select * into v_row from gem.rate_limit_counters where dimension = p_dim and subject = p_subject;
  if found and v_row.window_start + make_interval(secs => v_row.window_s) > now() then
    v_hits := v_row.hits; v_start := v_row.window_start;
  end if;
  if v_hits + p_cost > p_max then
    return jsonb_build_object('allowed', false, 'hits', v_hits,
      'retry_after_s', greatest(1, ceil(extract(epoch from (v_start + make_interval(secs => p_window_s) - now())))::int));
  end if;
  if p_consume then
    insert into gem.rate_limit_counters(dimension, subject, window_start, window_s, hits)
    values (p_dim, p_subject, v_start, p_window_s, v_hits + p_cost)
    on conflict (dimension, subject) do update
      set window_start = excluded.window_start, window_s = excluded.window_s, hits = excluded.hits;
  end if;
  return jsonb_build_object('allowed', true, 'hits', v_hits + case when p_consume then p_cost else 0 end);
end $$;

-- Unconditional count (used for failure-only dimensions, after the peek said "allowed").
create function app.rl_add(p_dim text, p_subject text, p_window_s int) returns void
language sql security definer set search_path = pg_catalog, pg_temp as $$
  select app.rl_hit(p_dim, p_subject, 2147483647, p_window_s, true, 1) $$;
