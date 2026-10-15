#!/usr/bin/env bash
# M2C-S2.1 full matrix (local only): S2 HTTP+S2.1, S1 on Supabase PostgreSQL 17, S1 on the original PostgreSQL 16.9.
cd "$(dirname "$0")/../.."; . s2/../env.sh; PY="$PWD/.venv/Scripts/python.exe"; R=reports
( cd s2 && supabase db reset >/dev/null 2>&1 ); sleep 20
( cd s2 && $PY -m pytest tests -p no:cacheprovider --no-header -q --junitxml=../$R/s21_final_s2.xml ) > $R/s21_final_s2.log 2>&1
( cd s2 && supabase db reset >/dev/null 2>&1 ); sleep 20
SPIKE_TARGET=supabase $PY -m pytest -q -p no:cacheprovider --no-header --junitxml=$R/s21_final_s1_supabase.xml > $R/s21_final_s1_supabase.log 2>&1
bash scripts/pg.sh start >/dev/null 2>&1
$PY -m pytest -q -p no:cacheprovider --no-header --junitxml=$R/s21_final_s1_pg16.xml > $R/s21_final_s1_pg16.log 2>&1
echo MATRIX_DONE > $R/s21_matrix.done
