"""S4 restart / interruption behaviour on the local stack (disposable synthetic data)."""
import threading
import time

import lib4 as lib
from lib4 import dbval, fn, make_user, purchase, rpc, wallet
import shutil
import os
import subprocess

DOCKER = shutil.which("docker") or os.path.expandvars(r"%LOCALAPPDATA%\Programs\DockerDesktop\resources\bin\docker.exe")
DB_CONTAINER = "supabase_db_s4"


def wait_stack(timeout=180):
    t0 = time.time()
    while time.time() - t0 < timeout:
        try:
            with lib.db() as c:
                c.execute("select 1")
            break
        except Exception:
            time.sleep(0.5)
    while time.time() - t0 < timeout:
        try:
            if rpc("get_wallet", token=make_user()["access"]).status_code == 200 and fn("recovery", {"action": "x"}, token=make_user()["access"]).status_code == 400:
                return round(time.time() - t0, 1)
        except Exception:
            pass
        time.sleep(1)
    raise AssertionError("stack did not recover")


def test_purchase_interrupted_mid_transaction_credits_nothing_and_retry_credits_once():
    u = make_user()
    rc = lib.make_receipt(lib.account_of(u))
    res = {}
    with lib.fault("pslow", "gem.wallet_ledger", when="before insert", sleep=4):
        t = threading.Thread(target=lambda: res.setdefault("r", fn("fulfill-purchase", {"receipt": rc["receipt"]}, token=u["access"])))
        t.start()
        time.sleep(1.5)
        killed = dbval("select count(pg_terminate_backend(pid)) from pg_stat_activity where usename='gem_edge' and pid<>pg_backend_pid() and state='active'")
        t.join(40)
    assert killed >= 1 and res["r"].status_code in (422, 500, 502, 503)
    assert wallet(u)["purchased"] == 0 and dbval("select count(*) from gem.store_purchases where account_id=%s", (u["uid"],)) == 0
    r = fn("fulfill-purchase", {"receipt": rc["receipt"]}, token=u["access"])
    assert r.status_code == 200 and wallet(u)["purchased"] == 300
    assert lib.violations() == []


def test_database_container_restart_preserves_state_and_service_resumes():
    u = make_user()
    assert purchase(u, product="beamshift_gems_100")[0].status_code == 200
    w0 = wallet(u)
    code = lib.issue(u)
    t0 = time.time()
    subprocess.run([DOCKER, "restart", DB_CONTAINER], capture_output=True, timeout=180)
    recovered = wait_stack()
    lib.record("db_restart_recovery_seconds", {"wait_stack_s": recovered, "total_s": round(time.time() - t0, 1)})
    assert wallet(u) == w0, "committed state survives; user session still valid"
    b = make_user()
    assert lib.redeem(b, code).status_code == 200 and wallet(b) == w0
    assert lib.violations() == []


def test_edge_connections_killed_between_requests_are_transparently_replaced():
    u = make_user()
    assert fn("recovery", {"action": "issue_lost_device"}, token=u["access"]).status_code == 200
    n = dbval("select count(pg_terminate_backend(pid)) from pg_stat_activity where usename='gem_edge' and pid<>pg_backend_pid()")
    lib.record("edge_backends_terminated_between_requests", n)
    ok = False
    for _ in range(6):
        if fn("recovery", {"action": "issue_lost_device"}, token=u["access"]).status_code == 200:
            ok = True
            break
        time.sleep(1)
    assert ok, "pool never recovered from terminated backends"
