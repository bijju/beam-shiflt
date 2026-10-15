-- M2C-S4 rehearsal rollback. DESTRUCTIVE: drops every gem table INCLUDING the financial ledger.
-- For disposable local/staging databases with synthetic data ONLY. The production strategy is forward-only migrations
-- plus restore-from-backup; this file must never be run against a database holding real purchase records.
drop trigger if exists on_auth_user_created on auth.users;
drop trigger if exists on_auth_user_deleted on auth.users;
drop schema if exists api cascade;
drop schema if exists app cascade;
drop schema if exists gem cascade;   -- also removes every gem_edge privilege on these schemas
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'gem_edge') then
    execute 'drop role gem_edge';
  end if;
end $$;
