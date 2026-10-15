"""Failure/recovery on the real stack: DB restart and hard kill under load, backend termination, retry convergence.
Run LAST (it restarts the database container). Local stack only."""
import os
import shutil
import subprocess
import threading
import time

import pytest

import lib
from lib import PUB, db, dbval, fn, make_receipt, rpc, signup, wallet

DOCKER = shutil.which("docker") or os.path.expandvars(r"%LOCALAPPDATA%\Programs\DockerDesktop\resources\bin\docker.exe")
DB_CONTAINER = "supabase_db_s2"


def docker(*args, timeout=120):
    return subprocess.run([DOCKER, *args], capture_output=True, text=True, timeout=timeout)


def wait_db(timeout=120):
    t0 = time.time()
    while time.time() - t0 < timeout:
        try:
            with db() as c:
                c.execute("select 1")
            return round(time.time() - t0, 1)
        except Exception:
            time.sleep(1)
    raise AssertionError("db did not come back")


def wait_api(user, timeout=120):
    t0 = time.time()
    while time.time() - t0 < timeout:
        try:
            if rpc("get_wallet", token=user["access"]).status_code == 200:
                return round(time.time() - t0, 1)
        except Exception:
            pass
        time.sleep(1)
    raise AssertionError("api did not recover")


def _load(users, rcs, results, stop):
    def one(i):
        while not stop.is_set():
            try:
                r = fn("fulfill-purchase", {"receipt": rcs[i]["receipt"]}, token=users[i]["access"], timeout=10)
                results[i].append(r.status_code)
            except Exception as e:  # noqa
                results[i].append(type(e).__name__)
            time.sleep(0.05)
    ts = [threading.Thread(target=one, args=(i,)) for i in range(len(users))]
    [t.start() for t in ts]
    return ts


def _converge(users, rcs):
    """Client retry loop: resubmit until the call succeeds, as the real client would."""
    for u, rc in zip(users, rcs):
        for _ in range(30):
            r = fn("fulfill-purchase", {"receipt": rc["receipt"]}, token=u["access"], timeout=15)
            if r.status_code == 200:
                break
            time.sleep(1)
        else:
            raise AssertionError("did not converge")


def _assert_exactly_once(users):
    for u in users:
        assert wallet(u)["purchased"] == 300, (u["uid"], wallet(u))
        assert dbval("select count(*) from gem.wallet_ledger where account_id=%s and entry_type='purchase_credit'", (u["uid"],)) == 1
        assert dbval("select count(*) from gem.store_purchases where account_id=%s", (u["uid"],)) == 1
    assert lib.violations() == []


@pytest.mark.parametrize("how", ["terminate_backends", "restart", "kill9"])
def test_purchases_converge_to_exactly_once_after_failure(how):
    users = [signup() for _ in range(12)]
    rcs = [make_receipt(u["uid"]) for u in users]
    results, stop = [[] for _ in users], threading.Event()
    ts = _load(users, rcs, results, stop)
    time.sleep(1.0)
    t0 = time.time()
    if how == "terminate_backends":
        for _ in range(6):                                     # repeatedly cut the Edge function's DB sessions mid-flight
            with db() as c:
                c.execute("select pg_terminate_backend(pid) from pg_stat_activity where usename='gem_edge'")
                c.commit()
            time.sleep(0.4)
        recovery_s = 0.0
    elif how == "restart":
        docker("restart", DB_CONTAINER)
        recovery_s = wait_db()
    else:
        docker("kill", "-s", "KILL", DB_CONTAINER)
        docker("start", DB_CONTAINER)
        recovery_s = wait_db()
    time.sleep(1.0)
    stop.set()
    [t.join(60) for t in ts]
    if how != "terminate_backends":
        wait_api(users[0])
    _converge(users, rcs)
    errors = sum(1 for r in results for s in r if s != 200)
    lib.record(f"resilience_{how}_failed_requests_during_fault", errors)
    lib.record(f"resilience_{how}_db_back_s", recovery_s)
    lib.record(f"resilience_{how}_total_s", round(time.time() - t0, 1))
    _assert_exactly_once(users)


def test_api_surface_recovers_after_db_restart():
    u = signup()
    docker("restart", DB_CONTAINER)
    wait_db()
    lib.record("postgrest_recovery_after_db_restart_s", wait_api(u))
    assert rpc("claim_level_reward", {"p_key": "p|1|1"}, token=u["access"]).status_code == 200
    assert wallet(u)["earned"] == 10


def test_auth_recovers_after_db_restart():
    docker("restart", DB_CONTAINER)
    wait_db()
    t0 = time.time()
    for _ in range(90):
        try:
            u = signup()
            break
        except Exception:
            time.sleep(1)
    else:
        raise AssertionError("auth did not recover")
    lib.record("auth_signup_recovery_after_db_restart_s", round(time.time() - t0, 1))
    assert dbval("select count(*) from gem.accounts where id=%s", (u["uid"],)) == 1


def test_committed_data_survives_hard_kill():
    u = signup()
    r, rc = lib.purchase(u)
    assert r.status_code == 200
    docker("kill", "-s", "KILL", DB_CONTAINER)
    docker("start", DB_CONTAINER)
    wait_db()
    assert dbval("select purchased_balance from gem.wallets where account_id=%s", (u["uid"],)) == 300
    assert lib.violations() == []
