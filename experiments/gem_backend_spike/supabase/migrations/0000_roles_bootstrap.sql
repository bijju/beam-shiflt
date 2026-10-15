-- EXPERIMENTAL (M2C-S spike). Run once as the cluster superuser. Emulates Supabase's role model
-- (anon / authenticated / service_role) on plain local PostgreSQL. Local-only throwaway passwords.
do $$ begin
  if not exists (select 1 from pg_roles where rolname='anon') then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname='authenticated') then create role authenticated nologin; end if;
  if not exists (select 1 from pg_roles where rolname='service_role') then create role service_role nologin; end if;
  if not exists (select 1 from pg_roles where rolname='app_owner') then create role app_owner nologin; end if;
  if not exists (select 1 from pg_roles where rolname='spike_service') then create role spike_service login password 'spike_service_local' in role service_role; end if;
  if not exists (select 1 from pg_roles where rolname='spike_client') then create role spike_client login password 'spike_client_local' in role authenticated; end if;
end $$;
grant app_owner to spike_admin;
