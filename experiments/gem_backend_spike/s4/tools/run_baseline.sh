#!/usr/bin/env bash
# M2C-S4: re-run the ORIGINAL 556-test baseline (S2+S2.1 HTTP, S1 on Supabase PG17, S1 on PG16.9) against the UNCHANGED s2 stack.
# Same as s2/tools/run_matrix.sh but writes reports/s4_baseline_* so the S2.1 evidence files are not overwritten.
cd "$(dirname "$0")/../.."; . ./env.sh; PY="$PWD/.venv/Scripts/python.exe"; R=reports
( cd s2 && supabase db reset >/dev/null 2>&1 ); sleep 25
( cd s2 && $PY -m pytest tests -p no:cacheprovider --no-header -q --junitxml=../$R/s4_baseline_s2.xml ) > $R/s4_baseline_s2.log 2>&1
( cd s2 && supabase db reset >/dev/null 2>&1 ); sleep 25
SPIKE_TARGET=supabase $PY -m pytest -q -p no:cacheprovider --no-header --junitxml=$R/s4_baseline_s1_supabase.xml > $R/s4_baseline_s1_supabase.log 2>&1
bash scripts/pg.sh start >/dev/null 2>&1
$PY -m pytest -q -p no:cacheprovider --no-header --junitxml=$R/s4_baseline_s1_pg16.xml > $R/s4_baseline_s1_pg16.log 2>&1
echo BASELINE_DONE > $R/s4_baseline.done
