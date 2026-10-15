"""M2C-S2.1 helpers (EXPERIMENTAL, local only, synthetic data)."""
import base64
import contextlib
import hashlib
import hmac
import json
import os
import shutil
import subprocess
import time

import httpx

import lib
from lib import BASE, PUB, SECRET, db, dbq, dbval, fn, rpc, signup

DOCKER = shutil.which("docker") or os.path.expandvars(r"%LOCALAPPDATA%\Programs\DockerDesktop\resources\bin\docker.exe")
DB_CONTAINER = "supabase_db_s2"
ADMIN = {"apikey": SECRET, "Authorization": f"Bearer {SECRET}", "Content-Type": "application/json"}
_c = httpx.Client(timeout=30, limits=httpx.Limits(max_connections=200))


def docker(*args, timeout=180):
    return subprocess.run([DOCKER, *args], capture_output=True, text=True, timeout=timeout)


def wait_db(timeout=120):
    t0 = time.time()
    while time.time() - t0 < timeout:
        try:
            with db() as c:
                c.execute("select 1")
            return round(time.time() - t0, 1)
        except Exception:
            time.sleep(0.5)
    raise AssertionError("db did not come back")


def wait_stack(timeout=180):
    """Explicit readiness phases: DB accepts connections -> Auth health -> PostgREST answers -> Edge function answers."""
    t0, phases = time.time(), {}
    phases["db"] = wait_db(timeout)
    for name, url, hd in (("auth", f"{BASE}/auth/v1/health", {"apikey": PUB}),
                          ("rest", f"{BASE}/rest/v1/", {"apikey": PUB}),
                          ("edge", f"{BASE}/functions/v1/probe-headers", {"apikey": PUB})):
        ok = lib.wait_http(url, hd, timeout)
        assert ok, f"{name} not ready"
        phases[name] = round(time.time() - t0, 1)
    t = time.time()
    while time.time() - t < timeout:                    # real query path: PostgREST pool must have reconnected
        try:
            if rpc("get_wallet", token=signup()["access"]).status_code == 200:
                break
        except Exception:
            pass
        time.sleep(0.5)
    phases["rest_query"] = round(time.time() - t0, 1)
    return phases


def b64d(s):
    return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))


def claims(token):
    return json.loads(b64d(token.split(".")[1]))


def forge_hs256(payload, secret=lib.LEGACY_JWT_SECRET, header=None):
    h = header or {"alg": "HS256", "typ": "JWT"}
    p = lib._b64u(json.dumps(h).encode()) + "." + lib._b64u(json.dumps(payload).encode())
    return p + "." + lib._b64u(hmac.new(secret.encode(), p.encode(), hashlib.sha256).digest())


def logout(user, scope="global"):
    return _c.post(f"{BASE}/auth/v1/logout?scope={scope}", headers={"apikey": PUB, "Authorization": f"Bearer {user['access']}"})


def admin_delete_user(uid):
    return _c.delete(f"{BASE}/auth/v1/admin/users/{uid}", headers=ADMIN)


def refresh_with(token):
    return _c.post(f"{BASE}/auth/v1/token?grant_type=refresh_token", headers={"apikey": PUB}, json={"refresh_token": token})


@contextlib.contextmanager
def fault(name, table, when="before insert", body="raise exception 'S21_FAULT_%s'", sleep=None):
    """Temporarily attach a failing (or sleeping) trigger to a gem table; always removed."""
    fn_name = f"public.s21_fault_{name}"
    act = f"perform pg_sleep({sleep});" if sleep else (body % name) + ";"
    with db(autocommit=True) as c:
        c.execute(f"create or replace function {fn_name}() returns trigger language plpgsql as $$ begin {act} return new; end $$")
        c.execute(f"create trigger s21_fault_{name} {when} on {table} for each row execute function {fn_name}()")
    try:
        yield
    finally:
        with db(autocommit=True) as c:
            c.execute(f"drop trigger if exists s21_fault_{name} on {table}")
            c.execute(f"drop function if exists {fn_name}()")


def code_state(account):
    """(redeemed, revoked, active) counts of recovery codes for an account."""
    r = dbq("""select count(*) filter (where redeemed_at is not null), count(*) filter (where revoked_at is not null),
               count(*) filter (where redeemed_at is null and revoked_at is null) from gem.recovery_codes where account_id=%s""", (account,))
    return tuple(r[0])


def links_for(account):
    return dbval("select count(*) from gem.account_links where account_id=%s", (account,))


def attempts(reason=None, subject=None):
    q, a = "select count(*) from gem.recovery_attempts where true", []
    if reason:
        q += " and reason=%s"; a.append(reason)
    if subject:
        q += " and subject=%s"; a.append(subject)
    return dbval(q, a)


def clear_attempts():
    with db() as c:
        c.execute("delete from gem.recovery_attempts")
        c.commit()
