#!/usr/bin/env bash
# Start/stop the local throwaway PostgreSQL (127.0.0.1:54329). No services, no admin rights.
cd "$(dirname "$0")/.."; PG=.tools/pgsql/bin; D="$(pwd)/.data/pg"
case "$1" in
  start) $PG/pg_ctl.exe -D "$D" -l .data/pg.log -w start >/dev/null 2>&1 </dev/null; echo started;;
  stop) $PG/pg_ctl.exe -D "$D" -m fast stop;;
  restart) $PG/pg_ctl.exe -D "$D" -m fast -l .data/pg.log -w restart >/dev/null 2>&1 </dev/null; echo restarted;;
  crash) $PG/pg_ctl.exe -D "$D" -m immediate stop >/dev/null 2>&1 </dev/null; $PG/pg_ctl.exe -D "$D" -l .data/pg.log -w start >/dev/null 2>&1 </dev/null; echo crashed-and-recovered;;
  psql) shift; PGPASSWORD=$(cat .data/pw.txt) $PG/psql.exe -h 127.0.0.1 -p 54329 -U spike_admin "$@";;
  reset) # drop and recreate the gem_spike database from the migrations
    ./scripts/pg.sh psql -d postgres -q -c "drop database if exists gem_spike with (force)" -c "create database gem_spike" || exit 1
    ./scripts/pg.sh psql -d postgres -q -f supabase/migrations/0000_roles_bootstrap.sql || exit 1
    ./scripts/pg.sh psql -d gem_spike -q -v ON_ERROR_STOP=1 -c "grant create on database gem_spike to app_owner" \
        -f "${MIGRATION:-supabase/migrations/0001_core.sql}" || exit 1
    echo reset-ok;;
  *) echo "usage: pg.sh start|stop|restart|crash|reset|psql";;
esac
