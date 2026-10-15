-- EXPERIMENTAL (M2C-S spike): server-authoritative gem wallet + purchase fulfilment. Synthetic data only.
-- Applied by spike_admin (member of app_owner); objects are OWNED by the non-superuser app_owner.
-- Clients and service roles get only what is granted at the bottom.
create schema gem;
create schema app;   -- privileged functions: service_role only
create schema api;   -- client-callable RPC surface: authenticated only
create schema emu_auth; -- EMULATION of Supabase Auth tables (NOT Supabase Auth)
set search_path = pg_catalog;


-- ---------- core tables ----------
create table gem.accounts (
  id uuid primary key,
  kind text not null default 'anonymous' check (kind in ('anonymous','linked')),
  status text not null default 'active' check (status in ('active','purchases_suspended','deleted')),
  created_at timestamptz not null default now()
);
create table gem.wallets (
  account_id uuid primary key references gem.accounts(id),
  earned_balance bigint not null default 0 check (earned_balance between 0 and 999999999),
  purchased_balance bigint not null default 0 check (purchased_balance between 0 and 999999999),
  debt bigint not null default 0 check (debt between 0 and 999999999),
  version bigint not null default 0,
  updated_at timestamptz not null default now()
);
create table gem.products (
  product_id text primary key check (product_id ~ '^beamshift_gems_[0-9]+$'),
  gems int not null check (gems > 0),
  active boolean not null default true
);
insert into gem.products values ('beamshift_gems_100',100,true),('beamshift_gems_300',300,true),
  ('beamshift_gems_750',750,true),('beamshift_gems_1600',1600,true);
create table gem.config (key text primary key, int_value int not null);
insert into gem.config values ('cost_hint',20),('cost_reset',30),('reward_first_clear',10),('reward_hourly_cap',60);

create table gem.store_purchases (
  id uuid primary key default gen_random_uuid(),
  account_id uuid not null references gem.accounts(id),
  store text not null check (store in ('google_play','app_store')),
  store_transaction_id text,           -- Apple transactionId (identity). Google orderId is informational only.
  order_id text,
  purchase_token_hash text,            -- Google identity: sha256(purchase token)
  product_id text not null references gem.products(product_id),
  gems int not null check (gems > 0),  -- copied from gem.products inside the function, never from the request
  environment text not null check (environment in ('production','sandbox','test')),
  store_state text not null default 'purchased' check (store_state in ('purchased','refunded')),
  status text not null check (status in ('verified','fulfilled','store_completed')),
  quantity int not null check (quantity = 1),
  binding_ok boolean not null check (binding_ok),
  created_at timestamptz not null default now(),
  fulfilled_at timestamptz,
  store_completed_at timestamptz,
  check ((store='google_play' and purchase_token_hash is not null and length(purchase_token_hash)=64)
      or (store='app_store' and store_transaction_id is not null and length(store_transaction_id)>0)),
  check (status='verified' or fulfilled_at is not null)
);
create unique index uq_purchase_apple_txn on gem.store_purchases(store, store_transaction_id)
  where store_transaction_id is not null and store='app_store';
create unique index uq_purchase_google_token on gem.store_purchases(store, purchase_token_hash)
  where purchase_token_hash is not null;
create index ix_purchases_account on gem.store_purchases(account_id, created_at desc);

create table gem.wallet_ledger (
  id bigserial primary key,
  account_id uuid not null references gem.accounts(id),
  entry_type text not null check (entry_type in ('reward','spend','purchase_credit','refund_debit','admin_adjustment')),
  earned_delta bigint not null default 0,
  purchased_delta bigint not null default 0,
  debt_delta bigint not null default 0,
  earned_after bigint not null check (earned_after >= 0),
  purchased_after bigint not null check (purchased_after >= 0),
  debt_after bigint not null check (debt_after >= 0),
  reason text not null,
  ref_id text,
  purchase_id uuid references gem.store_purchases(id),
  idempotency_key text not null check (length(idempotency_key) > 0),
  created_at timestamptz not null default now(),
  check (entry_type <> 'purchase_credit' or (purchase_id is not null and purchased_delta >= 0)),
  check (entry_type <> 'spend' or (earned_delta <= 0 and purchased_delta <= 0 and earned_delta + purchased_delta < 0))
);
create unique index uq_ledger_idem on gem.wallet_ledger(account_id, idempotency_key);
create unique index uq_one_credit_per_purchase on gem.wallet_ledger(purchase_id) where entry_type='purchase_credit';
create unique index uq_one_debit_per_refund on gem.wallet_ledger(ref_id) where entry_type='refund_debit';
create index ix_ledger_account on gem.wallet_ledger(account_id, id desc);

create function gem.forbid_mutation() returns trigger language plpgsql as
$$ begin raise exception 'LEDGER_APPEND_ONLY'; end $$;
create trigger trg_ledger_append_only before update or delete on gem.wallet_ledger
  for each row execute function gem.forbid_mutation();
create trigger trg_ledger_no_truncate before truncate on gem.wallet_ledger
  for each statement execute function gem.forbid_mutation();

create table gem.purchase_verification_attempts (
  id bigserial primary key,
  account_id uuid references gem.accounts(id),
  store text not null,
  evidence_key text not null,          -- token hash / transaction id, never a raw token
  result text not null check (result in ('ok','pending','invalid','refunded','retryable_error','permanent_error')),
  error_code text,
  attempts int not null default 1,
  latency_ms int,
  requested_at timestamptz not null default now()
);
create table gem.reward_claims (
  account_id uuid not null references gem.accounts(id),
  reward_key text not null,
  amount int not null check (amount > 0),
  claimed_at timestamptz not null default now(),
  primary key (account_id, reward_key)
);
create table gem.refund_records (
  id uuid primary key default gen_random_uuid(),
  purchase_id uuid not null references gem.store_purchases(id),
  store text not null,
  store_event_id text not null,
  kind text not null check (kind in ('refund','revoke','chargeback')),
  policy text not null check (policy in ('debt','purchased_only','restrict')),
  gems int not null,
  debited int not null check (debited >= 0),
  shortfall int not null check (shortfall >= 0),
  received_at timestamptz not null default now(),
  unique (store, store_event_id),
  unique (purchase_id, kind)
);
create table gem.recovery_codes (
  id bigserial primary key,
  account_id uuid not null references gem.accounts(id),
  code_hash text not null unique,      -- HMAC-SHA256(pepper, code); plaintext is never stored
  created_at timestamptz not null default now(),
  redeemed_at timestamptz,
  revoked_at timestamptz
);
create unique index uq_one_active_recovery on gem.recovery_codes(account_id)
  where redeemed_at is null and revoked_at is null;
create table gem.recovery_attempts (
  id bigserial primary key,
  client_key text not null,
  success boolean not null,
  reason text not null,
  attempted_at timestamptz not null default now()
);
create index ix_recovery_attempts on gem.recovery_attempts(client_key, attempted_at);
create index ix_recovery_attempts_time on gem.recovery_attempts(attempted_at) where not success;

-- EMULATION of anonymous auth sessions (Supabase Auth itself is UNVERIFIED; this only exercises the contract)
create table emu_auth.sessions (
  refresh_hash text primary key,
  family_id uuid not null,
  account_id uuid not null references gem.accounts(id),
  issued_at timestamptz not null,
  expires_at timestamptz not null,
  used_at timestamptz,
  revoked_at timestamptz
);

-- ---------- privileged functions (service_role only) ----------
create function app.create_account(p_id uuid, p_kind text default 'anonymous') returns uuid
language plpgsql security definer set search_path = pg_catalog, gem as $$
begin
  insert into gem.accounts(id, kind) values (p_id, p_kind) on conflict (id) do nothing;
  insert into gem.wallets(account_id) values (p_id) on conflict (account_id) do nothing;
  return p_id;
end $$;

create function app.wallet_json(p_account uuid) returns jsonb
language sql security definer set search_path = pg_catalog, gem as $$
  select jsonb_build_object('earned', earned_balance, 'purchased', purchased_balance, 'debt', debt,
         'balance', earned_balance + purchased_balance, 'version', version)
  from gem.wallets where account_id = p_account $$;

create function app.fulfill_purchase(
  p_account uuid, p_store text, p_txn text, p_token_hash text, p_order_id text,
  p_product text, p_env text, p_quantity int, p_binding_ok boolean) returns jsonb
language plpgsql security definer set search_path = pg_catalog, gem as $$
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

  -- wallet lock first: serialises every operation on one wallet
  select * into v_w from gem.wallets where account_id = p_account for update;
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
      -- race loser (typically a different account holding another wallet lock): re-read the winner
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
language sql security definer set search_path = pg_catalog, gem as $$
  update gem.store_purchases set status='store_completed', store_completed_at=now()
   where id = p_purchase and status = 'fulfilled' $$;

create function app.spend_gems(p_account uuid, p_key text, p_reason text, p_cost int) returns jsonb
language plpgsql security definer set search_path = pg_catalog, gem as $$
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
language plpgsql security definer set search_path = pg_catalog, gem as $$
declare v_w gem.wallets; v_amt int; v_n int; v_ok boolean := false; v_lvl int;
begin
  -- format + range validation only. There is no authoritative gameplay server, so this cannot prove the level was played.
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
returns jsonb language plpgsql security definer set search_path = pg_catalog, gem as $$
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

create function app.record_verification_attempt(p_account uuid, p_store text, p_evidence text, p_result text,
   p_error text, p_attempts int, p_latency int) returns void
language sql security definer set search_path = pg_catalog, gem as $$
  insert into gem.purchase_verification_attempts(account_id, store, evidence_key, result, error_code, attempts, latency_ms)
  values (p_account, p_store, p_evidence, p_result, p_error, p_attempts, p_latency) $$;

create function app.create_recovery_code(p_account uuid, p_hash text) returns void
language plpgsql security definer set search_path = pg_catalog, gem as $$
begin
  if p_hash !~ '^[0-9a-f]{64}$' then raise exception 'INVALID_HASH'; end if;
  perform 1 from gem.wallets where account_id = p_account for update;   -- serialise rotation per account
  update gem.recovery_codes set revoked_at = now() where account_id = p_account and redeemed_at is null and revoked_at is null;
  insert into gem.recovery_codes(account_id, code_hash) values (p_account, p_hash);
end $$;

-- Returns a result (never raises on a bad code) so failed attempts persist for rate limiting.
create function app.redeem_recovery_code(p_hash text, p_new_hash text, p_client_key text,
   p_max_fail int default 5, p_window interval default '15 minutes', p_global_max int default 200) returns jsonb
language plpgsql security definer set search_path = pg_catalog, gem as $$
declare v_c gem.recovery_codes; v_fail int; v_gfail int;
begin
  select count(*) into v_fail from gem.recovery_attempts
   where client_key = p_client_key and not success and attempted_at > now() - p_window;
  select count(*) into v_gfail from gem.recovery_attempts
   where not success and attempted_at > now() - interval '1 hour';
  if v_fail >= p_max_fail then
    insert into gem.recovery_attempts(client_key, success, reason) values (p_client_key, false, 'blocked_client');
    return jsonb_build_object('ok', false, 'error', 'RATE_LIMITED');
  end if;
  if v_gfail >= p_global_max then
    insert into gem.recovery_attempts(client_key, success, reason) values (p_client_key, false, 'blocked_global');
    return jsonb_build_object('ok', false, 'error', 'RATE_LIMITED');
  end if;
  if p_hash !~ '^[0-9a-f]{64}$' or p_new_hash !~ '^[0-9a-f]{64}$' then
    insert into gem.recovery_attempts(client_key, success, reason) values (p_client_key, false, 'malformed');
    return jsonb_build_object('ok', false, 'error', 'INVALID_CODE');
  end if;
  select * into v_c from gem.recovery_codes where code_hash = p_hash for update;
  if not found then
    insert into gem.recovery_attempts(client_key, success, reason) values (p_client_key, false, 'unknown');
    return jsonb_build_object('ok', false, 'error', 'INVALID_CODE');
  end if;
  if v_c.redeemed_at is not null or v_c.revoked_at is not null then
    insert into gem.recovery_attempts(client_key, success, reason)
      values (p_client_key, false, case when v_c.redeemed_at is not null then 'replay' else 'revoked' end);
    return jsonb_build_object('ok', false, 'error', 'INVALID_CODE');
  end if;
  update gem.recovery_codes set redeemed_at = now() where id = v_c.id;          -- single use
  insert into gem.recovery_codes(account_id, code_hash) values (v_c.account_id, p_new_hash);  -- rotation
  insert into gem.recovery_attempts(client_key, success, reason) values (p_client_key, true, 'ok');
  return jsonb_build_object('ok', true, 'account_id', v_c.account_id);
end $$;

-- Cross-check: every wallet must equal the sum of its ledger. Returns offending accounts.
create function app.wallet_consistency_violations() returns table(account_id uuid, detail text)
language sql security definer set search_path = pg_catalog, gem as $$
  select w.account_id, 'earned/purchased/debt != ledger sum'::text
  from gem.wallets w left join (
     select l.account_id, sum(earned_delta) e, sum(purchased_delta) p, sum(debt_delta) d
       from gem.wallet_ledger l group by 1) l on l.account_id = w.account_id
  where w.earned_balance <> coalesce(l.e,0) or w.purchased_balance <> coalesce(l.p,0) or w.debt <> coalesce(l.d,0)
$$;


-- ---------- S2 additions (real Supabase Auth) ----------
create table gem.account_links (
  auth_uid uuid primary key,                 -- auth.users.id of a device/session
  account_id uuid not null references gem.accounts(id),
  linked_at timestamptz not null default now()
);
alter table gem.account_links enable row level security;
create policy svc_read_links on gem.account_links for select to service_role using (true);

create function app.resolve_account(p_uid uuid) returns uuid language sql stable security definer
set search_path = pg_catalog, gem as $$
  select coalesce((select account_id from gem.account_links where auth_uid = p_uid), p_uid) $$;

create function api.current_account() returns uuid language sql stable security definer
set search_path = pg_catalog, gem, auth, app as $$ select app.resolve_account(auth.uid()) $$;

-- Supabase Auth creates the user; this provisions the wallet in the same transaction (coupling risk: see report).
create function app.on_auth_user_created() returns trigger language plpgsql security definer
set search_path = pg_catalog, gem, app as $$
begin
  perform app.create_account(new.id, case when coalesce(new.is_anonymous, false) then 'anonymous' else 'linked' end);
  return new;
end $$;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function app.on_auth_user_created();

-- Recovery: attach the CURRENT auth user (a fresh install) to an existing account. Refuses to orphan real activity.
create function app.link_auth_user(p_uid uuid, p_account uuid) returns jsonb language plpgsql security definer
set search_path = pg_catalog, gem, app as $$
declare v_cur uuid; v_n bigint;
begin
  perform 1 from gem.accounts where id = p_account;
  if not found then raise exception 'ACCOUNT_NOT_FOUND'; end if;
  select account_id into v_cur from gem.account_links where auth_uid = p_uid;
  if found then
    if v_cur = p_account then return jsonb_build_object('linked', true, 'already', true, 'account_id', p_account); end if;
    raise exception 'AUTH_USER_ALREADY_LINKED';
  end if;
  if p_uid <> p_account then
    perform 1 from gem.wallets where account_id = p_uid for update;
    select count(*) into v_n from gem.wallet_ledger where account_id = p_uid;
    if v_n > 0 then raise exception 'ACCOUNT_NOT_EMPTY'; end if;
  end if;
  insert into gem.account_links(auth_uid, account_id) values (p_uid, p_account);
  return jsonb_build_object('linked', true, 'already', false, 'account_id', p_account);
end $$;

-- ---------- client RPC surface (authenticated): identity comes ONLY from auth.uid(); no amounts accepted ----------
create function api.get_wallet() returns jsonb language sql stable security definer
set search_path = pg_catalog, gem, auth, app as $$ select app.wallet_json(api.current_account()) $$;
create function api.spend_gems(p_key text, p_reason text) returns jsonb language plpgsql security definer
set search_path = pg_catalog, gem, auth, app as $$
declare v_cost int;
begin
  if auth.uid() is null then raise exception 'UNAUTHENTICATED'; end if;
  select int_value into v_cost from gem.config
   where key = case p_reason when 'hint' then 'cost_hint' when 'reset' then 'cost_reset' end;
  if v_cost is null then raise exception 'INVALID_REASON'; end if;
  return app.spend_gems(api.current_account(), p_key, p_reason, v_cost);
end $$;
create function api.claim_level_reward(p_key text) returns jsonb language plpgsql security definer
set search_path = pg_catalog, gem, auth, app as $$
begin
  if auth.uid() is null then raise exception 'UNAUTHENTICATED'; end if;
  return app.claim_reward(api.current_account(), p_key);
end $$;

-- ---------- privileges ----------
-- Functions default to EXECUTE for PUBLIC: remove it everywhere, then grant narrowly.
revoke all on all functions in schema app, api, gem from public;
revoke all on all tables in schema gem, emu_auth from public;
grant usage on schema app to service_role;
grant execute on all functions in schema app to service_role;
grant usage on schema api to authenticated;
grant execute on all functions in schema api to authenticated;
grant usage on schema gem to authenticated, service_role;
grant select on gem.account_links to service_role;
-- service_role: read-only on tables (writes only through app.* functions); emu_auth session store is the one exception
grant select on all tables in schema gem to service_role;
grant usage on schema emu_auth to service_role;
grant select, insert, update on emu_auth.sessions to service_role;
-- authenticated: read own rows only (RLS); hash columns excluded
grant select on gem.wallets, gem.wallet_ledger to authenticated;
grant select (id, account_id, store, product_id, gems, environment, store_state, status, created_at, fulfilled_at)
  on gem.store_purchases to authenticated;
grant select on gem.products to authenticated;
alter table gem.accounts enable row level security;
alter table gem.wallets enable row level security;
alter table gem.wallet_ledger enable row level security;
alter table gem.store_purchases enable row level security;
alter table gem.purchase_verification_attempts enable row level security;
alter table gem.reward_claims enable row level security;
alter table gem.refund_records enable row level security;
alter table gem.recovery_codes enable row level security;
alter table gem.recovery_attempts enable row level security;
alter table gem.products enable row level security;
alter table gem.config enable row level security;
alter table emu_auth.sessions enable row level security;
create policy own_wallet on gem.wallets for select to authenticated using (account_id = api.current_account());
create policy own_ledger on gem.wallet_ledger for select to authenticated using (account_id = api.current_account());
create policy own_purchases on gem.store_purchases for select to authenticated using (account_id = api.current_account());
create policy products_read on gem.products for select to authenticated, service_role using (true);
-- service_role is NOT bypassrls here, so its reads need policies. Hosted Supabase's service_role bypasses RLS (UNVERIFIED).
create policy svc_read_wallets on gem.wallets for select to service_role using (true);
create policy svc_read_ledger on gem.wallet_ledger for select to service_role using (true);
create policy svc_read_purchases on gem.store_purchases for select to service_role using (true);
create policy svc_read_accounts on gem.accounts for select to service_role using (true);
create policy svc_read_attempts on gem.purchase_verification_attempts for select to service_role using (true);
create policy svc_read_refunds on gem.refund_records for select to service_role using (true);
create policy svc_read_rewards on gem.reward_claims for select to service_role using (true);
create policy svc_read_ratt on gem.recovery_attempts for select to service_role using (true);
create policy svc_read_rcodes on gem.recovery_codes for select to service_role using (true);
create policy svc_sessions on emu_auth.sessions for all to service_role using (true) with check (true);

do $$ begin
  if not exists (select 1 from pg_roles where rolname='spike_service') then
    create role spike_service login password 'spike_service_local' in role service_role; end if;
  if not exists (select 1 from pg_roles where rolname='spike_client') then
    create role spike_client login password 'spike_client_local' in role authenticated; end if;
  if not exists (select 1 from pg_roles where rolname='gem_edge') then
    create role gem_edge login password 'gem_edge_local' in role service_role; end if;
end $$;
