-- M2C-S2.1 hardening (EXPERIMENTAL, local only). Applied ON TOP of 20260101000000_gem_core.sql (non-destructive).

-- ============ 1. recovery: expiry + attempt subjects ============
alter table gem.recovery_codes add column expires_at timestamptz not null default (now() + interval '365 days');
alter table gem.recovery_attempts add column subject text;        -- 'uid:<auth uid>' of the redeeming session
alter table gem.recovery_attempts add column account_id uuid;     -- target account of a valid-code attempt
create index ix_recovery_attempts_subject on gem.recovery_attempts(subject, attempted_at) where not success;
create index ix_recovery_attempts_account on gem.recovery_attempts(account_id, attempted_at) where success;

-- ============ 2. links: immutable, no self link, cleanup only through auth-user deletion ============
alter table gem.account_links add constraint account_links_no_self check (auth_uid <> account_id);
create function app.account_links_guard() returns trigger language plpgsql
set search_path = pg_catalog as $$
begin
  if tg_op = 'UPDATE' then raise exception 'LINK_IMMUTABLE'; end if;
  if tg_op = 'TRUNCATE' then raise exception 'LINK_DELETE_FORBIDDEN'; end if;
  if tg_op = 'DELETE' and pg_trigger_depth() < 2 then raise exception 'LINK_DELETE_FORBIDDEN'; end if;  -- only via the auth.users delete trigger
  if tg_op = 'DELETE' then return old; end if;
  return new;
end $$;
create trigger account_links_guard before update or delete on gem.account_links
  for each row execute function app.account_links_guard();
create trigger account_links_no_truncate before truncate on gem.account_links
  for each statement execute function app.account_links_guard();

create table gem.revoked_auth_users (
  auth_uid uuid primary key,
  revoked_at timestamptz not null default now(),
  reason text not null
);
alter table gem.revoked_auth_users enable row level security;
create policy svc_read_revoked on gem.revoked_auth_users for select to service_role using (true);

create or replace function app.resolve_account(p_uid uuid) returns uuid language plpgsql stable security definer
set search_path = pg_catalog, gem as $$
begin
  if exists (select 1 from gem.revoked_auth_users where auth_uid = p_uid) then return null; end if;
  return coalesce((select account_id from gem.account_links where auth_uid = p_uid), p_uid);
end $$;

-- Auth-user deletion: the device link disappears, the wallet/ledger/purchases are retained (financial records).
create function app.on_auth_user_deleted() returns trigger language plpgsql security definer
set search_path = pg_catalog, gem as $$
begin
  delete from gem.account_links where auth_uid = old.id;
  delete from gem.revoked_auth_users where auth_uid = old.id;
  -- an account with no remaining device cannot be recovered through a code that only its deleted owner could see
  update gem.recovery_codes set revoked_at = now()
   where account_id = old.id and redeemed_at is null and revoked_at is null
     and not exists (select 1 from gem.account_links l where l.account_id = old.id);
  return old;
end $$;
create trigger on_auth_user_deleted after delete on auth.users
  for each row execute function app.on_auth_user_deleted();

-- The non-atomic S2 link path is gone; redeem_and_link below is the only way a link is created.
drop function app.link_auth_user(uuid, uuid);

-- ============ 3. atomic recovery: eligibility + redeem + rotate + link in ONE transaction ============
-- Expected rejections RETURN {ok:false,error} (so rate-limit rows persist) and never consume the code.
-- Unexpected failures RAISE and roll back everything (code, rotation, link, attempt row).
-- Lock order (all paths): wallets (ascending account id) -> code row. create_recovery_code locks the wallet first too.
create function app.redeem_and_link(p_hash text, p_new_hash text, p_client_key text, p_uid uuid,
   p_revoke_others boolean default false, p_max_fail int default 5, p_window interval default '15 minutes',
   p_global_max int default 200, p_uid_max int default 10, p_account_daily_max int default 10) returns jsonb
language plpgsql security definer set search_path = pg_catalog, gem, auth, app as $$
declare
  v_subject text := 'uid:' || coalesce(p_uid::text, 'none');
  v_c gem.recovery_codes; v_pre gem.recovery_codes; v_cur uuid; v_n bigint; v_fail int; v_gfail int; v_ufail int; v_day int;
begin
  if p_uid is null then raise exception 'UID_REQUIRED'; end if;
  perform pg_advisory_xact_lock(hashtext('beamshift_recovery_rl:' || p_client_key));   -- exact (not approximate) limits per origin under concurrency
  -- (1) rate limits (failures only; all counted from persisted rows)
  select count(*) into v_fail from gem.recovery_attempts where client_key = p_client_key and not success and attempted_at > now() - p_window;
  select count(*) into v_gfail from gem.recovery_attempts where not success and attempted_at > now() - interval '1 hour';
  select count(*) into v_ufail from gem.recovery_attempts where subject = v_subject and not success and attempted_at > now() - interval '1 hour';
  if v_fail >= p_max_fail or v_gfail >= p_global_max or v_ufail >= p_uid_max then
    insert into gem.recovery_attempts(client_key, subject, success, reason) values (p_client_key, v_subject, false,
      case when v_fail >= p_max_fail then 'blocked_client' when v_gfail >= p_global_max then 'blocked_global' else 'blocked_uid' end);
    return jsonb_build_object('ok', false, 'error', 'RATE_LIMITED', 'consumed', false);
  end if;
  -- (2) format
  if p_hash !~ '^[0-9a-f]{64}$' or p_new_hash !~ '^[0-9a-f]{64}$' then
    insert into gem.recovery_attempts(client_key, subject, success, reason) values (p_client_key, v_subject, false, 'malformed');
    return jsonb_build_object('ok', false, 'error', 'INVALID_CODE', 'consumed', false);
  end if;
  -- (3) resolve the code WITHOUT locking, to learn the source account
  select * into v_pre from gem.recovery_codes where code_hash = p_hash;
  if not found then
    insert into gem.recovery_attempts(client_key, subject, success, reason) values (p_client_key, v_subject, false, 'unknown');
    return jsonb_build_object('ok', false, 'error', 'INVALID_CODE', 'consumed', false);
  end if;
  -- (4) lock source + destination wallets in a global order (deadlock-free), then the code row, then re-validate
  perform 1 from gem.wallets where account_id in (v_pre.account_id, p_uid) order by account_id for update;
  select * into v_c from gem.recovery_codes where code_hash = p_hash for update;
  if v_c.redeemed_at is not null or v_c.revoked_at is not null or v_c.expires_at <= now() then
    insert into gem.recovery_attempts(client_key, subject, success, reason) values (p_client_key, v_subject, false,
      case when v_c.redeemed_at is not null then 'replay' when v_c.revoked_at is not null then 'revoked' else 'expired' end);
    return jsonb_build_object('ok', false, 'error', 'INVALID_CODE', 'consumed', false);   -- uniform to the caller
  end if;
  -- (5) destination eligibility (all rejections leave the code untouched)
  if not exists (select 1 from gem.wallets where account_id = p_uid) then
    insert into gem.recovery_attempts(client_key, subject, success, reason, account_id) values (p_client_key, v_subject, false, 'no_wallet', v_c.account_id);
    return jsonb_build_object('ok', false, 'error', 'ACCOUNT_MISSING', 'consumed', false);
  end if;
  select account_id into v_cur from gem.account_links where auth_uid = p_uid;
  if found then
    insert into gem.recovery_attempts(client_key, subject, success, reason, account_id) values (p_client_key, v_subject, false,
      case when v_cur = v_c.account_id then 'already_linked_same' else 'already_linked_other' end, v_c.account_id);
    return jsonb_build_object('ok', false, 'consumed', false,
      'error', case when v_cur = v_c.account_id then 'ALREADY_LINKED' else 'AUTH_USER_ALREADY_LINKED' end);
  end if;
  if p_uid = v_c.account_id then
    insert into gem.recovery_attempts(client_key, subject, success, reason, account_id) values (p_client_key, v_subject, false, 'same_account', v_c.account_id);
    return jsonb_build_object('ok', false, 'error', 'ALREADY_LINKED', 'consumed', false);
  end if;
  select count(*) into v_n from gem.wallet_ledger where account_id = p_uid;
  if v_n = 0 then select count(*) into v_n from gem.store_purchases where account_id = p_uid; end if;
  if v_n = 0 then select count(*) into v_n from gem.reward_claims where account_id = p_uid; end if;
  if v_n = 0 then select count(*) into v_n from gem.wallets where account_id = p_uid
                   and (earned_balance <> 0 or purchased_balance <> 0 or debt <> 0); end if;
  if v_n = 0 then select count(*) into v_n from gem.account_links where account_id = p_uid; end if;   -- other devices share it
  if v_n > 0 then
    insert into gem.recovery_attempts(client_key, subject, success, reason, account_id) values (p_client_key, v_subject, false, 'ineligible', v_c.account_id);
    return jsonb_build_object('ok', false, 'error', 'ACCOUNT_NOT_EMPTY', 'consumed', false);
  end if;
  select count(*) into v_day from gem.recovery_attempts where account_id = v_c.account_id and success and attempted_at > now() - interval '24 hours';
  if v_day >= p_account_daily_max then
    insert into gem.recovery_attempts(client_key, subject, success, reason, account_id) values (p_client_key, v_subject, false, 'account_daily_cap', v_c.account_id);
    return jsonb_build_object('ok', false, 'error', 'RATE_LIMITED', 'consumed', false);
  end if;
  -- (6) commit-together block: consume, rotate, link, retire the destination's own codes, optionally revoke other devices
  update gem.recovery_codes set redeemed_at = now() where id = v_c.id;
  insert into gem.recovery_codes(account_id, code_hash) values (v_c.account_id, p_new_hash);
  insert into gem.account_links(auth_uid, account_id) values (p_uid, v_c.account_id);
  update gem.recovery_codes set revoked_at = now() where account_id = p_uid and redeemed_at is null and revoked_at is null;
  if p_revoke_others then
    insert into gem.revoked_auth_users(auth_uid, reason)
      select u, 'recovery_revoke_others' from (
        select auth_uid as u from gem.account_links where account_id = v_c.account_id and auth_uid <> p_uid
        union select v_c.account_id where exists (select 1 from auth.users where id = v_c.account_id)) x
      where u <> p_uid on conflict do nothing;
  end if;
  insert into gem.recovery_attempts(client_key, subject, success, reason, account_id) values (p_client_key, v_subject, true, 'ok', v_c.account_id);
  return jsonb_build_object('ok', true, 'account_id', v_c.account_id, 'consumed', true);
end $$;

-- ============ 4. privileged client RPCs enforce a live Auth session ============
-- PostgREST validates only the JWT signature/expiry, so a logged-out access token stays valid for up to jwt_expiry. The JWT
-- carries `session_id`; a local lookup in auth.sessions (no HTTP hop) makes logout / "sign out everywhere" take effect at once.
-- A token WITHOUT session_id (e.g. one forged with the legacy shared secret) is refused for mutations.
create function app.assert_session_valid() returns void language plpgsql security definer
set search_path = pg_catalog, auth, gem as $$
declare v_raw text := current_setting('request.jwt.claims', true); v_sid uuid; v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'UNAUTHENTICATED'; end if;      -- same class/message as the S1 contract
  if coalesce(v_raw, '') = '' then return; end if;     -- not through PostgREST (direct SQL harness): there is no JWT to validate
  begin v_sid := nullif(v_raw::jsonb ->> 'session_id', '')::uuid; exception when others then v_sid := null; end;
  if v_sid is null then raise exception 'SESSION_REQUIRED' using errcode = '28000'; end if;
  perform 1 from auth.sessions s where s.id = v_sid and s.user_id = v_uid and (s.not_after is null or s.not_after > now());
  if not found then raise exception 'SESSION_REVOKED' using errcode = '28000'; end if;
  if exists (select 1 from gem.revoked_auth_users where auth_uid = v_uid) then raise exception 'DEVICE_REVOKED' using errcode = '28000'; end if;
end $$;

-- Used by the Edge Functions: GoTrue's /user accepts a legacy-secret HS256 token that has NO session, so the function must also
-- require the token's session_id to be a live session of that same user.
create function app.session_is_live(p_uid uuid, p_sid uuid) returns boolean language sql stable security definer
set search_path = pg_catalog, auth as $$
  select exists (select 1 from auth.sessions s where s.id = p_sid and s.user_id = p_uid and (s.not_after is null or s.not_after > now())) $$;

create or replace function api.spend_gems(p_key text, p_reason text) returns jsonb language plpgsql security definer
set search_path = pg_catalog, gem, auth, app as $$
declare v_cost int;
begin
  perform app.assert_session_valid();
  select int_value into v_cost from gem.config
   where key = case p_reason when 'hint' then 'cost_hint' when 'reset' then 'cost_reset' end;
  if v_cost is null then raise exception 'INVALID_REASON'; end if;
  return app.spend_gems(api.current_account(), p_key, p_reason, v_cost);
end $$;
create or replace function api.claim_level_reward(p_key text) returns jsonb language plpgsql security definer
set search_path = pg_catalog, gem, auth, app as $$
begin
  perform app.assert_session_valid();
  return app.claim_reward(api.current_account(), p_key);
end $$;

-- ============ 5. independent sign-up gate (state only; enforcement lives in the register-device Edge Function) ============
create table gem.signup_attempts (
  id bigserial primary key,
  client_key text not null,
  allowed boolean not null,
  reason text,
  attempted_at timestamptz not null default now()
);
create index ix_signup_attempts_key on gem.signup_attempts(client_key, attempted_at) where allowed;
create index ix_signup_attempts_time on gem.signup_attempts(attempted_at) where allowed;
alter table gem.signup_attempts enable row level security;
create policy svc_read_signups on gem.signup_attempts for select to service_role using (true);

-- Serialised by one advisory lock so the global limit is exact under concurrency (critical section = 2 counts + 1 insert).
create function app.signup_gate(p_client_key text, p_client_max int default 10, p_global_max int default 300,
   p_window interval default '1 hour') returns jsonb
language plpgsql security definer set search_path = pg_catalog, gem as $$
declare v_c int; v_g int; v_oldest timestamptz; v_reason text;
begin
  perform pg_advisory_xact_lock(hashtext('beamshift_signup_gate'));
  delete from gem.signup_attempts where attempted_at < now() - interval '1 day';
  select count(*), min(attempted_at) into v_c, v_oldest from gem.signup_attempts
   where client_key = p_client_key and allowed and attempted_at > now() - p_window;
  select count(*) into v_g from gem.signup_attempts where allowed and attempted_at > now() - p_window;
  if v_c >= p_client_max then v_reason := 'client_limit';
  elsif v_g >= p_global_max then
    v_reason := 'global_limit';
    select min(attempted_at) into v_oldest from gem.signup_attempts where allowed and attempted_at > now() - p_window;
  end if;
  if v_reason is not null then
    insert into gem.signup_attempts(client_key, allowed, reason) values (p_client_key, false, v_reason);
    return jsonb_build_object('allowed', false, 'reason', v_reason,
      'retry_after_s', greatest(1, ceil(extract(epoch from (v_oldest + p_window - now())))::int));
  end if;
  insert into gem.signup_attempts(client_key, allowed) values (p_client_key, true);
  return jsonb_build_object('allowed', true);
end $$;

-- ============ privileges for everything added here ============
revoke all on all functions in schema app, api, gem from public;
revoke all on all tables in schema gem from public;
grant execute on all functions in schema app to service_role;
grant execute on all functions in schema api to authenticated;
grant select on gem.account_links, gem.revoked_auth_users, gem.signup_attempts to service_role;
