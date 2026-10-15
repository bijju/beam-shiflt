-- M2C-S4 STAGING CANDIDATE 3/4 — identity triggers, separated recovery flows, sign-up gate, retention cleanup.
set search_path = pg_catalog;

-- ---------- link immutability + auth lifecycle ----------
create function app.account_links_guard() returns trigger language plpgsql set search_path = pg_catalog, pg_temp as $$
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

-- Provision the wallet in GoTrue's own transaction. A device registered through register-device is an 'anonymous' account (no identity).
create function app.on_auth_user_created() returns trigger language plpgsql security definer
set search_path = pg_catalog, pg_temp as $$
begin
  perform app.create_account(new.id, case when coalesce(new.is_anonymous, false) or coalesce(new.email, '') like '%@device.invalid'
                                          then 'anonymous' else 'linked' end);
  return new;
end $$;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function app.on_auth_user_created();

-- Auth-user deletion: the device link disappears, the wallet/ledger/purchases are retained (financial records).
create function app.on_auth_user_deleted() returns trigger language plpgsql security definer
set search_path = pg_catalog, pg_temp as $$
begin
  delete from gem.account_links where auth_uid = old.id;
  delete from gem.revoked_auth_users where auth_uid = old.id;
  update gem.recovery_codes set revoked_at = now()
   where account_id = old.id and redeemed_at is null and revoked_at is null
     and not exists (select 1 from gem.account_links l where l.account_id = old.id);
  return old;
end $$;
create trigger on_auth_user_deleted after delete on auth.users
  for each row execute function app.on_auth_user_deleted();

-- ---------- sign-up gate (state only; enforcement is the register-device Edge Function) ----------
-- Three independent dimensions, ALL must allow; a denied request writes nothing (no flood amplification, no window extension).
-- Fixed lock order (device, global, origin) so concurrent callers cannot deadlock; exact under concurrency.
create function app.signup_gate(p_origin text, p_device text default null,
   p_origin_max int default 10, p_device_max int default 5, p_global_max int default 300,
   p_window_s int default 3600, p_device_window_s int default 86400) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare r jsonb;
begin
  if coalesce(p_origin,'') = '' then raise exception 'ORIGIN_REQUIRED'; end if;
  if p_device is not null then perform app.rl_lock('signup_device', p_device); end if;
  perform app.rl_lock('signup_global', '*');
  perform app.rl_lock('signup_origin', p_origin);
  if p_device is not null then
    r := app.rl_hit('signup_device', p_device, p_device_max, p_device_window_s, false);
    if not (r->>'allowed')::boolean then return jsonb_build_object('allowed', false, 'reason', 'device_limit', 'retry_after_s', r->'retry_after_s'); end if;
  end if;
  r := app.rl_hit('signup_global', '*', p_global_max, p_window_s, false);
  if not (r->>'allowed')::boolean then return jsonb_build_object('allowed', false, 'reason', 'global_limit', 'retry_after_s', r->'retry_after_s'); end if;
  r := app.rl_hit('signup_origin', p_origin, p_origin_max, p_window_s, false);
  if not (r->>'allowed')::boolean then return jsonb_build_object('allowed', false, 'reason', 'origin_limit', 'retry_after_s', r->'retry_after_s'); end if;
  if p_device is not null then perform app.rl_add('signup_device', p_device, p_device_window_s); end if;
  perform app.rl_add('signup_global', '*', p_window_s);
  perform app.rl_add('signup_origin', p_origin, p_window_s);
  return jsonb_build_object('allowed', true);
end $$;

-- ---------- recovery: issuing ----------
-- lost_device : pre-issued by a working, authorised device; long-lived; redeeming it REVOKES other devices by default.
-- add_device  : issued by a working device that may EXPLICITLY consent to keeping the other sessions; short-lived.
create function app.issue_recovery_code(p_account uuid, p_uid uuid, p_purpose text, p_hash text,
                                        p_ttl_s int default null, p_allow_keep boolean default false) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare v_ttl int; r jsonb;
begin
  if p_purpose not in ('lost_device','add_device') then raise exception 'INVALID_PURPOSE'; end if;
  if p_hash is null or p_hash !~ '^[0-9a-f]{64}$' then raise exception 'INVALID_HASH'; end if;
  if p_account is null or p_uid is null then raise exception 'ACCOUNT_REQUIRED'; end if;
  -- the caller must be a live (non-revoked) device of exactly this account
  if app.resolve_account(p_uid) is distinct from p_account then raise exception 'DEVICE_REVOKED'; end if;
  v_ttl := coalesce(p_ttl_s, case p_purpose when 'add_device' then 900 else 365 * 86400 end);
  if p_purpose = 'add_device' and v_ttl not between 60 and 3600 then raise exception 'INVALID_TTL'; end if;
  if p_purpose = 'lost_device' and v_ttl not between 30 * 86400 and 400 * 86400 then raise exception 'INVALID_TTL'; end if;
  if p_allow_keep and p_purpose <> 'add_device' then raise exception 'CONSENT_NOT_APPLICABLE'; end if;
  r := app.rl_hit('issue_account', p_account::text, 10, 86400);
  if not (r->>'allowed')::boolean then return jsonb_build_object('ok', false, 'error', 'RATE_LIMITED', 'retry_after_s', r->'retry_after_s'); end if;
  perform 1 from gem.wallets where account_id = p_account for update;       -- serialise rotation per account
  update gem.recovery_codes set revoked_at = now()
   where account_id = p_account and purpose = p_purpose and redeemed_at is null and revoked_at is null;
  insert into gem.recovery_codes(account_id, purpose, code_hash, expires_at, allow_keep_sessions, issued_by_uid)
  values (p_account, p_purpose, p_hash, now() + make_interval(secs => v_ttl), p_allow_keep, p_uid);
  return jsonb_build_object('ok', true, 'expires_in_s', v_ttl);
end $$;

-- ---------- recovery: redeeming ----------
-- Records a refused attempt and counts it on the three failure dimensions. Called only from app.redeem_recovery.
create function app.rec_fail(p_origin text, p_uid uuid, p_purpose text, p_reason text, p_account uuid) returns void
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
begin
  insert into gem.recovery_attempts(origin_hmac, subject, account_id, purpose, success, reason)
  values (p_origin, p_uid, p_account, p_purpose, false, p_reason);
  perform app.rl_add('rec_origin', p_origin, 900);
  perform app.rl_add('rec_uid', p_uid::text, 3600);
  perform app.rl_add('rec_global', '*', 3600);
end $$;

-- Expected refusals RETURN {ok:false,error,consumed:false} (so counters/audit rows persist) and never touch the code.
-- Unexpected failures RAISE and roll back everything (code, rotation, link, revocations, attempt rows).
-- Lock order (all paths): rate-limit locks -> wallets (ascending account id) -> code row. issue_recovery_code takes its own
-- rate lock first and then the wallet, matching.
create function app.redeem_recovery(p_purpose text, p_hash text, p_new_hash text, p_origin text, p_uid uuid,
   p_keep_sessions boolean, p_ack boolean) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare
  v_pre gem.recovery_codes; v_c gem.recovery_codes; v_cur uuid; v_n bigint; r jsonb; v_revoke boolean; v_revoked int := 0;
begin
  if p_uid is null then raise exception 'UID_REQUIRED'; end if;
  if coalesce(p_origin,'') = '' then raise exception 'ORIGIN_REQUIRED'; end if;
  if p_purpose not in ('lost_device','add_device') then raise exception 'INVALID_PURPOSE'; end if;
  perform app.rl_lock('rec_origin', p_origin);           -- exact (not approximate) per-origin limits under concurrency
  -- (1) failure limits; a blocked attempt is logged but does NOT extend the window
  if not (app.rl_hit('rec_origin', p_origin, 5, 900, false)->>'allowed')::boolean
     or not (app.rl_hit('rec_uid', p_uid::text, 10, 3600, false)->>'allowed')::boolean
     or not (app.rl_hit('rec_global', '*', 200, 3600, false)->>'allowed')::boolean then
    insert into gem.recovery_attempts(origin_hmac, subject, purpose, success, reason) values (p_origin, p_uid, p_purpose, false, 'blocked');
    return jsonb_build_object('ok', false, 'error', 'RATE_LIMITED', 'consumed', false);
  end if;
  -- (2) lost-device redemption needs EXPLICIT acknowledgement that other devices will be signed out (unless kept)
  if p_purpose = 'lost_device' and not coalesce(p_ack, false) then
    return jsonb_build_object('ok', false, 'error', 'ACK_REQUIRED', 'consumed', false);
  end if;
  -- (3) format
  if p_hash !~ '^[0-9a-f]{64}$' or (p_purpose = 'lost_device' and coalesce(p_new_hash, '') !~ '^[0-9a-f]{64}$') then
    perform app.rec_fail(p_origin, p_uid, p_purpose, 'malformed', null);
    return jsonb_build_object('ok', false, 'error', 'INVALID_CODE', 'consumed', false);
  end if;
  -- (4) resolve WITHOUT locking, to learn the source account
  select * into v_pre from gem.recovery_codes where code_hash = p_hash;
  if not found then
    perform app.rec_fail(p_origin, p_uid, p_purpose, 'unknown', null);
    return jsonb_build_object('ok', false, 'error', 'INVALID_CODE', 'consumed', false);
  end if;
  -- (5) wallets in a global order (deadlock-free), then the code row, then re-validate
  perform 1 from gem.wallets where account_id in (v_pre.account_id, p_uid) order by account_id for update;
  select * into v_c from gem.recovery_codes where code_hash = p_hash for update;
  if v_c.purpose <> p_purpose or v_c.redeemed_at is not null or v_c.revoked_at is not null or v_c.expires_at <= now() then
    perform app.rec_fail(p_origin, p_uid, p_purpose,
      case when v_c.purpose <> p_purpose then 'wrong_purpose' when v_c.redeemed_at is not null then 'replay'
           when v_c.revoked_at is not null then 'revoked' else 'expired' end, null);
    return jsonb_build_object('ok', false, 'error', 'INVALID_CODE', 'consumed', false);          -- uniform to the caller
  end if;
  -- (6) destination eligibility: every refusal leaves the code untouched
  if exists (select 1 from gem.revoked_auth_users where auth_uid = p_uid) then
    perform app.rec_fail(p_origin, p_uid, p_purpose, 'revoked_device', v_c.account_id);
    return jsonb_build_object('ok', false, 'error', 'DEVICE_REVOKED', 'consumed', false);          -- a revoked device is never re-linkable by a code alone
  end if;
  if not exists (select 1 from gem.wallets where account_id = p_uid) then
    perform app.rec_fail(p_origin, p_uid, p_purpose, 'no_wallet', v_c.account_id);
    return jsonb_build_object('ok', false, 'error', 'ACCOUNT_MISSING', 'consumed', false);
  end if;
  select account_id into v_cur from gem.account_links where auth_uid = p_uid;
  if found then
    perform app.rec_fail(p_origin, p_uid, p_purpose,
      case when v_cur = v_c.account_id then 'already_linked_same' else 'already_linked_other' end, v_c.account_id);
    return jsonb_build_object('ok', false, 'consumed', false,
      'error', case when v_cur = v_c.account_id then 'ALREADY_LINKED' else 'AUTH_USER_ALREADY_LINKED' end);
  end if;
  if p_uid = v_c.account_id then
    perform app.rec_fail(p_origin, p_uid, p_purpose, 'same_account', v_c.account_id);
    return jsonb_build_object('ok', false, 'error', 'ALREADY_LINKED', 'consumed', false);
  end if;
  -- no wallet merging: the destination must be a pristine device account
  select count(*) into v_n from gem.wallet_ledger where account_id = p_uid;
  if v_n = 0 then select count(*) into v_n from gem.store_purchases where account_id = p_uid; end if;
  if v_n = 0 then select count(*) into v_n from gem.reward_claims where account_id = p_uid; end if;
  if v_n = 0 then select count(*) into v_n from gem.wallets where account_id = p_uid
                   and (earned_balance <> 0 or purchased_balance <> 0 or debt <> 0); end if;
  if v_n = 0 then select count(*) into v_n from gem.account_links where account_id = p_uid; end if;     -- other devices share it
  if v_n > 0 then
    perform app.rec_fail(p_origin, p_uid, p_purpose, 'ineligible', v_c.account_id);
    return jsonb_build_object('ok', false, 'error', 'ACCOUNT_NOT_EMPTY', 'consumed', false);
  end if;
  -- (7) session policy. lost_device: revoke others unless the redeemer EXPLICITLY keeps them. add_device: other sessions survive
  --     only when the AUTHORISED existing device consented at issue time AND the redeemer asks for it.
  v_revoke := not coalesce(p_keep_sessions, false);
  if p_purpose = 'add_device' and coalesce(p_keep_sessions, false) and not v_c.allow_keep_sessions then
    perform app.rec_fail(p_origin, p_uid, p_purpose, 'consent_missing', v_c.account_id);
    return jsonb_build_object('ok', false, 'error', 'CONSENT_REQUIRED', 'consumed', false);
  end if;
  -- (8) per-account success cap
  r := app.rl_hit('rec_acct_ok', v_c.account_id::text, 10, 86400, false);
  if not (r->>'allowed')::boolean then
    insert into gem.recovery_attempts(origin_hmac, subject, account_id, purpose, success, reason)
      values (p_origin, p_uid, v_c.account_id, p_purpose, false, 'account_daily_cap');
    return jsonb_build_object('ok', false, 'error', 'RATE_LIMITED', 'consumed', false);
  end if;
  -- (9) commit-together block: consume, rotate (lost_device), link, retire the destination's own codes, revoke
  update gem.recovery_codes set redeemed_at = now() where id = v_c.id;
  insert into gem.account_links(auth_uid, account_id) values (p_uid, v_c.account_id);
  update gem.recovery_codes set revoked_at = now() where account_id = p_uid and redeemed_at is null and revoked_at is null;
  if p_purpose = 'lost_device' then
    -- anything the lost device could have issued (e.g. a pending add_device code) is now untrustworthy
    update gem.recovery_codes set revoked_at = now()
     where account_id = v_c.account_id and redeemed_at is null and revoked_at is null;
    insert into gem.recovery_codes(account_id, purpose, code_hash, expires_at, issued_by_uid)
      values (v_c.account_id, 'lost_device', p_new_hash, now() + interval '365 days', p_uid);
  end if;
  if v_revoke then
    with ins as (
      insert into gem.revoked_auth_users(auth_uid, reason)
      select u, p_purpose || '_revoke_others' from (
        select auth_uid as u from gem.account_links where account_id = v_c.account_id and auth_uid <> p_uid
        union select v_c.account_id where exists (select 1 from auth.users where id = v_c.account_id)) x
      where u <> p_uid on conflict do nothing returning 1)
    select count(*) into v_revoked from ins;
  end if;
  insert into gem.recovery_attempts(origin_hmac, subject, account_id, purpose, success, reason)
    values (p_origin, p_uid, v_c.account_id, p_purpose, true, 'ok');
  perform app.rl_add('rec_acct_ok', v_c.account_id::text, 86400);
  return jsonb_build_object('ok', true, 'account_id', v_c.account_id, 'consumed', true, 'purpose', p_purpose,
                            'revoked_devices', v_revoked, 'kept_sessions', not v_revoke);
end $$;

create function app.redeem_lost_device(p_hash text, p_new_hash text, p_origin text, p_uid uuid,
                                       p_acknowledge boolean, p_keep_sessions boolean default false) returns jsonb
language sql security definer set search_path = pg_catalog, pg_temp as $$
  select app.redeem_recovery('lost_device', p_hash, p_new_hash, p_origin, p_uid, p_keep_sessions, p_acknowledge) $$;

create function app.redeem_add_device(p_hash text, p_origin text, p_uid uuid, p_keep_sessions boolean default false) returns jsonb
language sql security definer set search_path = pg_catalog, pg_temp as $$
  select app.redeem_recovery('add_device', p_hash, null, p_origin, p_uid, p_keep_sessions, true) $$;

-- ---------- retention cleanup ----------
-- Idempotent, bounded per call (p_limit rows per table), reads gem.retention_policy. NEVER touches: wallets, accounts,
-- wallet_ledger, store_purchases, refund_records, reward_claims, account_links, revoked_auth_users, products, config.
-- No hosted scheduler is created by this migration (pg_cron availability/cost is UNVERIFIED).
create function app.cleanup_expired(p_limit int default 5000) returns jsonb
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare v_keep interval; a int; b int; c int; d int;
begin
  if p_limit is null or p_limit < 1 or p_limit > 100000 then raise exception 'INVALID_LIMIT'; end if;
  select keep into v_keep from gem.retention_policy where table_name = 'rate_limit_counters';
  with x as (select ctid from gem.rate_limit_counters
              where window_start + make_interval(secs => window_s) + v_keep < now() limit p_limit)
  delete from gem.rate_limit_counters t using x where t.ctid = x.ctid;
  get diagnostics a = row_count;
  select keep into v_keep from gem.retention_policy where table_name = 'recovery_attempts';
  with x as (select id from gem.recovery_attempts where attempted_at < now() - v_keep limit p_limit)
  delete from gem.recovery_attempts t using x where t.id = x.id;
  get diagnostics b = row_count;
  select keep into v_keep from gem.retention_policy where table_name = 'purchase_verification_attempts';
  with x as (select id from gem.purchase_verification_attempts where requested_at < now() - v_keep limit p_limit)
  delete from gem.purchase_verification_attempts t using x where t.id = x.id;
  get diagnostics c = row_count;
  select keep into v_keep from gem.retention_policy where table_name = 'recovery_codes';
  with x as (select id from gem.recovery_codes
              where least(coalesce(redeemed_at, 'infinity'), coalesce(revoked_at, 'infinity'), expires_at) < now() - v_keep limit p_limit)
  delete from gem.recovery_codes t using x where t.id = x.id;
  get diagnostics d = row_count;
  return jsonb_build_object('rate_limit_counters', a, 'recovery_attempts', b, 'purchase_verification_attempts', c, 'recovery_codes', d);
end $$;
