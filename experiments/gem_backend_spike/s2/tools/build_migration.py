"""Derive the real-Supabase migration from the S1 plain-PostgreSQL one (EXPERIMENTAL, local only).
Every delta is listed in s2/README.md. Run: python -I s2/tools/build_migration.py"""
import pathlib

root = pathlib.Path(__file__).resolve().parents[2]
src = (root / "supabase/migrations/0001_core.sql").read_text()
out = root / "s2/supabase/migrations/20260101000000_gem_core.sql"


def sub(s, old, new, count=1):
    assert s.count(old) == count, (old, s.count(old))
    return s.replace(old, new)


s = src
# 1. Supabase owns `auth` (auth.uid(), auth.users). Objects are owned by `postgres` (the migration runner), not app_owner.
s = sub(s, "create schema gem authorization app_owner;", "create schema gem;")
s = sub(s, "create schema app authorization app_owner;", "create schema app;")
s = sub(s, "create schema api authorization app_owner;", "create schema api;")
s = sub(s, "create schema auth authorization app_owner;\n", "")
s = sub(s, "create schema emu_auth authorization app_owner;", "create schema emu_auth;")
s = sub(s, "set role app_owner;\n", "")
s = sub(s, "create function auth.uid() returns uuid language sql stable\nas $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;\n", "")
s = sub(s, "revoke all on all functions in schema app, api, auth from public;", "revoke all on all functions in schema app, api, gem from public;")
s = sub(s, "grant usage on schema auth to authenticated, service_role;\ngrant execute on function auth.uid() to authenticated, service_role;\n", "")
# 2. account indirection: Supabase Auth's `sub` is auth.users.id and cannot be chosen, so a recovered account is reached through a link.
s = sub(s, "select app.wallet_json(auth.uid())", "select app.wallet_json(api.current_account())")
s = sub(s, "return app.spend_gems(auth.uid(),", "return app.spend_gems(api.current_account(),")
s = sub(s, "return app.claim_reward(auth.uid(), p_key);", "return app.claim_reward(api.current_account(), p_key);")
s = s.replace("using (account_id = auth.uid())", "using (account_id = api.current_account())")
assert "using (account_id = auth.uid())" not in s

extra = r"""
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
"""
marker = "-- ---------- client RPC surface (authenticated)"
assert s.count(marker) == 1
s = s.replace(marker, extra + "\n" + marker)
s = sub(s, "grant usage on schema gem to authenticated, service_role;",
        "grant usage on schema gem to authenticated, service_role;\ngrant select on gem.account_links to service_role;")
# 3. Stand-in login roles for the SQL-level suite (direct connections). Real traffic uses PostgREST / the Edge Function.
s += r"""
do $$ begin
  if not exists (select 1 from pg_roles where rolname='spike_service') then
    create role spike_service login password 'spike_service_local' in role service_role; end if;
  if not exists (select 1 from pg_roles where rolname='spike_client') then
    create role spike_client login password 'spike_client_local' in role authenticated; end if;
  if not exists (select 1 from pg_roles where rolname='gem_edge') then
    create role gem_edge login password 'gem_edge_local' in role service_role; end if;
end $$;
"""
out.parent.mkdir(parents=True, exist_ok=True)
out.write_text(s)
print("wrote", out, len(s))
