#!/usr/bin/env bash
# M2C-S2.1: close Auth's public sign-up/anonymous endpoints, run the lockdown tests, ALWAYS restore config.toml and restart.
# Also times every readiness phase of the full-stack cold start. Local only.
set -u
cd "$(dirname "$0")/.."; . ../env.sh
CFG=supabase/config.toml; BAK=supabase/config.toml.s21bak
cp "$CFG" "$BAK"
restore() { mv -f "$BAK" "$CFG"; }
start_all() {
  t0=$(date +%s); supabase start >/dev/null 2>&1; t1=$(date +%s)
  (nohup supabase functions serve --env-file supabase/functions/.env > ../.data_fn_serve.log 2>&1 &); sleep 2
  ../.venv/Scripts/python.exe -I - <<PY
import sys,time; sys.path.insert(0,'tests'); import lib21 as L
t=time.time(); print('READINESS after supabase start (s):', L.wait_stack(240), 'start cmd took', $t1-$t0)
PY
}
supabase stop >/dev/null 2>&1; taskkill //F //IM supabase.exe >/dev/null 2>&1
sed -i '177s/true/false/;179s/true/false/' "$CFG"
trap restore EXIT
start_all
S21_LOCKDOWN=1 ../.venv/Scripts/python.exe -m pytest -q tests/test_s21_zz_lockdown.py -p no:cacheprovider --no-header 2>&1 | tail -15
supabase stop >/dev/null 2>&1; restore; trap - EXIT
start_all
