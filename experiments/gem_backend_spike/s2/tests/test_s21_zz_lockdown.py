"""M2C-S2.1 lockdown phase. Runs ONLY with S21_LOCKDOWN=1 against a stack started with public sign-up + anonymous sign-in
DISABLED (tools/lockdown_phase.sh does the config swap and restores it). Proves the register-device gate is the only door."""
import os

import httpx
import pytest

import lib
import lib21 as L
from lib import fn, rpc, dbval

pytestmark = pytest.mark.skipif(os.environ.get("S21_LOCKDOWN") != "1", reason="lockdown phase only")


def test_direct_auth_signup_paths_are_closed():
    h = {"apikey": lib.PUB, "Content-Type": "application/json"}
    codes = {
        "anonymous": httpx.post(f"{lib.BASE}/auth/v1/signup", headers=h, json={}, timeout=20).status_code,
        "email": httpx.post(f"{lib.BASE}/auth/v1/signup", headers=h, json={"email": "x@example.invalid", "password": "abcdef123"}, timeout=20).status_code,
    }
    lib.record("lockdown_direct_signup_status", codes)
    assert all(c in (400, 403, 422) for c in codes.values()), codes


def test_gate_is_the_only_door_and_new_accounts_work():
    with lib.db() as c:
        c.execute("delete from gem.signup_attempts"); c.commit()
    r = fn("register-device", {}, token=None, key=lib.PUB)
    assert r.status_code == 200, r.text
    s = r.json()
    assert rpc("claim_level_reward", {"p_key": "p|1|3"}, token=s["access_token"]).status_code == 200
    assert fn("recovery", {"action": "issue"}, token=s["access_token"]).status_code == 200
    assert dbval("select count(*) from gem.wallets where account_id=%s", (s["user"]["id"],)) == 1
    out = lib.run_parallel(25, lambda i: fn("register-device", {}, token=None, key=lib.PUB).status_code)
    sts = sorted(v for k, v in out if k == "ok")
    assert sts.count(200) == 9 and sts.count(429) == 16, sts      # 1 + 9 = the per-origin limit of 10
