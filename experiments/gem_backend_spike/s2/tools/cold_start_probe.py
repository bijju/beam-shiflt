"""M2C-S2.1 cold-start characterisation (EXPERIMENTAL, local only). Separates the readiness phases and then fires the same
50-connection barrier the S1 concurrency test uses, immediately after each cold start.

  python -I tools/cold_start_probe.py supabase 5     # restart supabase_db_s2 five times
  python -I tools/cold_start_probe.py pg16 8         # restart the portable PostgreSQL 16.9 (S1 target) eight times
"""
import json
import os
import pathlib
import subprocess
import sys
import threading
import time

import psycopg

ROOT = pathlib.Path(__file__).resolve().parents[2]
DOCKER = os.path.expandvars(r"%LOCALAPPDATA%\Programs\DockerDesktop\resources\bin\docker.exe")
mode, n = sys.argv[1], int(sys.argv[2])


def conn_args():
    if mode == "supabase":
        return dict(host="127.0.0.1", port=54322, dbname="postgres", user="postgres", password="postgres", connect_timeout=10)
    pw = (ROOT / ".data/pw.txt").read_text().strip()
    return dict(host="127.0.0.1", port=54329, dbname="gem_spike", user="spike_admin", password=pw, connect_timeout=10)


def cold_restart():
    t = time.time()
    if mode == "supabase":
        subprocess.run([DOCKER, "restart", "supabase_db_s2"], capture_output=True, timeout=180)
    else:
        subprocess.run(["bash", "scripts/pg.sh", "restart"], cwd=ROOT, capture_output=True, timeout=180)
    return time.time() - t


def first_select():
    t0 = time.time()
    while time.time() - t0 < 120:
        try:
            with psycopg.connect(**conn_args()) as c:
                c.execute("select 1")
            return time.time() - t0
        except Exception:
            time.sleep(0.2)
    return None


def burst(k=50, barrier_timeout=60):
    barrier, res = threading.Barrier(k, timeout=barrier_timeout), [None] * k

    def go(i):
        t = time.time()
        try:
            c = psycopg.connect(**conn_args())
            res[i] = ("ok", time.time() - t)
            barrier.wait()
            c.execute("select 1"); c.close()
        except Exception as e:  # noqa
            res[i] = ("err", repr(e)[:80])
    ts = [threading.Thread(target=go, args=(i,)) for i in range(k)]
    t0 = time.time()
    [t.start() for t in ts]; [t.join(120) for t in ts]
    ok = [r[1] for r in res if r and r[0] == "ok"]
    return {"connected": len(ok), "errors": [r[1] for r in res if r and r[0] == "err"][:3], "wall_s": round(time.time() - t0, 2),
            "p50_connect_s": round(sorted(ok)[len(ok) // 2], 2) if ok else None, "max_connect_s": round(max(ok), 2) if ok else None}


runs = []
for i in range(n):
    r = {"run": i + 1, "restart_cmd_s": round(cold_restart(), 2)}
    r["first_select_after_restart_s"] = round(first_select() or -1, 2)
    r["burst_immediately"] = burst()
    r["burst_warm"] = burst()
    runs.append(r)
    print(json.dumps(r), flush=True)
summary = {"mode": mode, "runs": n, "burst_failures": sum(1 for r in runs if r["burst_immediately"]["connected"] < 50),
           "max_immediate_wall_s": max(r["burst_immediately"]["wall_s"] for r in runs),
           "max_immediate_connect_s": max(r["burst_immediately"]["max_connect_s"] or 0 for r in runs)}
print("SUMMARY", json.dumps(summary))
out = ROOT / "reports" / f"s21_cold_start_{mode}.json"
out.write_text(json.dumps({"summary": summary, "runs": runs}, indent=2))
