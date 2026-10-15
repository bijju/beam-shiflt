"""M2C-S4 test helpers. EXPERIMENTAL: local Supabase stack only (127.0.0.1), synthetic data, generated secrets.

The two API keys are the Supabase CLI's PUBLIC local-development defaults (identical on every machine, not secrets). Every real
secret (peppers, store/binding keys, gem_edge password) is generated per run by tools/provision_local.py into the git-ignored
supabase/functions/.env, which the tests read.
"""
import base64
import hashlib
import hmac
import json
import pathlib
import threading
import time
import uuid

import httpx
import psycopg

BASE = "http://127.0.0.1:54321"
PUB = "sb_publishable_ACJWlzQHlZjBrEguHvfOxg_3BJgxAaH"
_SPIKE_ROOT = pathlib.Path(__file__).resolve().parents[2]

def _local_secret_key(project_dir: pathlib.Path) -> str:
    """Local-stack secret API key: env BEAMSHIFT_LOCAL_SECRET_KEY, else `supabase status -o env`. Never printed."""
    import os, shutil, subprocess
    v = os.environ.get("BEAMSHIFT_LOCAL_SECRET_KEY", "").strip()
    if v:
        return v
    exe = shutil.which("supabase") or str(_SPIKE_ROOT / ".tools" / "supabase-cli" / "supabase.exe")
    try:
        out = subprocess.run([exe, "status", "-o", "env"], cwd=project_dir, capture_output=True, text=True, timeout=60).stdout
    except (OSError, subprocess.SubprocessError):
        out = ""
    for line in out.splitlines():
        if line.startswith("SECRET_KEY="):
            return line.split("=", 1)[1].strip().strip('"')
    raise RuntimeError("local Supabase secret key unavailable: start the local stack (supabase start) "
                       "or set BEAMSHIFT_LOCAL_SECRET_KEY")


def __getattr__(name):  # lazy: static tests import this module without a running stack
    if name == "SECRET":
        return _local_secret_key(pathlib.Path(__file__).resolve().parents[1] / "supabase")
    raise AttributeError(name)

LEGACY_JWT_SECRET = "super-secret-jwt-token-with-at-least-32-characters-long"   # CLI default; local only
ISS = "http://127.0.0.1:54321/auth/v1"
DB = dict(host="127.0.0.1", port=54322, dbname="postgres")
ROOT = pathlib.Path(__file__).resolve().parents[1]
ENV = dict(l.split("=", 1) for l in (ROOT / "supabase/functions/.env").read_text().splitlines() if "=" in l) \
    if (ROOT / "supabase/functions/.env").exists() else {}
METRICS: dict = {}
_client = httpx.Client(timeout=40, limits=httpx.Limits(max_connections=200))


def record(k, v):
    METRICS[k] = v


def write_metrics(name="s4_metrics.json"):
    p = ROOT.parent / "reports" / name
    old = json.loads(p.read_text()) if p.exists() else {}
    old.update(METRICS)
    p.write_text(json.dumps(old, indent=2, sort_keys=True, default=str))


def db(user="postgres", password="postgres", autocommit=False):
    return psycopg.connect(user=user, password=password, autocommit=autocommit, connect_timeout=10, **DB)


def edge_db():
    """Connect AS gem_edge (the Edge Functions' identity) from the host."""
    return psycopg.connect(user="gem_edge", password=ENV["GEM_DB_PASSWORD"], connect_timeout=10, **DB)


def dbq(sql, params=()):
    with db() as c:
        return c.execute(sql, params).fetchall()


def dbval(sql, params=()):
    r = dbq(sql, params)
    return r[0][0] if r else None


def dbx(sql, params=()):
    with db(autocommit=True) as c:
        c.execute(sql, params)


def hdr(token=None, key=PUB, profile=None, extra=None):
    h = {"apikey": key, "Content-Type": "application/json", "Authorization": f"Bearer {token if token else key}"}
    if profile:
        h["Content-Profile"] = profile
        h["Accept-Profile"] = profile
    if extra:
        h.update(extra)
    return h


def rpc(name, body=None, token=None, key=PUB, profile="api", extra=None, client=None):
    return (client or _client).post(f"{BASE}/rest/v1/rpc/{name}", headers=hdr(token, key, profile, extra), json=body or {})


def fn(name, body=None, token=None, key=PUB, extra=None, client=None, raw=None, ctype="application/json"):
    h = {"apikey": key, "Content-Type": ctype}
    if token:
        h["Authorization"] = f"Bearer {token}"
    if extra:
        h.update(extra)
    c = client or _client
    return c.post(f"{BASE}/functions/v1/{name}", headers=h, content=raw) if raw is not None \
        else c.post(f"{BASE}/functions/v1/{name}", headers=h, json=body or {})


def _admin() -> dict:
    k = _local_secret_key(ROOT / "supabase")
    return {"apikey": k, "Authorization": f"Bearer {k}", "Content-Type": "application/json"}


def make_user() -> dict:
    """Create a device-style user DIRECTLY through the Auth admin API (secret key) + password sign-in. This is what register-device does
    internally, minus the gate, so ordinary tests do not consume the sign-up limiter. The gate itself is tested through register-device."""
    email, pw = f"{uuid.uuid4()}@device.invalid", uuid.uuid4().hex + uuid.uuid4().hex
    r = _client.post(f"{BASE}/auth/v1/admin/users", headers=_admin(), json={"email": email, "password": pw, "email_confirm": True})
    assert r.status_code == 200, r.text
    uid = r.json()["id"]
    t = _client.post(f"{BASE}/auth/v1/token?grant_type=password", headers={"apikey": PUB}, json={"email": email, "password": pw})
    assert t.status_code == 200, t.text
    j = t.json()
    return {"uid": uid, "access": j["access_token"], "refresh": j["refresh_token"], "email": email, "password": pw, "raw": j}


def refresh(refresh_token):
    return _client.post(f"{BASE}/auth/v1/token?grant_type=refresh_token", headers={"apikey": PUB}, json={"refresh_token": refresh_token})


def logout(user, scope="global"):
    return _client.post(f"{BASE}/auth/v1/logout?scope={scope}", headers={"apikey": PUB, "Authorization": f"Bearer {user['access']}"})


def admin_delete_user(uid):
    return _client.delete(f"{BASE}/auth/v1/admin/users/{uid}", headers=_admin())


def wallet(user) -> dict:
    r = rpc("get_wallet", token=user["access"])
    assert r.status_code == 200, r.text
    return r.json()


def _b64u(b: bytes) -> str:
    return base64.urlsafe_b64encode(b).decode().rstrip("=")


def b64d(s):
    return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))


def claims(token):
    return json.loads(b64d(token.split(".")[1]))


def account_of(user):
    return dbval("select app.resolve_account(%s::uuid)", (user["uid"],))


def binding_for(account_id) -> str:
    return hmac.new(ENV["BINDING_KEY"].encode(), str(account_id).encode(), hashlib.sha256).hexdigest()[:32]


def make_receipt(account_id, *, token=None, product="beamshift_gems_300", state="PURCHASED", quantity=1, binding=None, order=None,
                 secret=None) -> dict:
    token = token or "tok-" + str(uuid.uuid4())
    payload = {"token": token, "product_id": product, "binding": binding if binding is not None else binding_for(account_id),
               "order_id": order or "GPA.syn-" + uuid.uuid4().hex[:12], "quantity": quantity, "state": state}
    p64 = _b64u(json.dumps(payload).encode())
    sig = hmac.new((secret or ENV["FAKE_STORE_SECRET"]).encode(), p64.encode(), hashlib.sha256).hexdigest()
    return {"receipt": f"{p64}.{sig}", "token": token, "payload": payload}


def purchase(user, **kw):
    rc = make_receipt(account_of(user), **kw)
    r = fn("fulfill-purchase", {"receipt": rc["receipt"], "product_id": rc["payload"]["product_id"]}, token=user["access"])
    return r, rc


def issue(user, action="issue_lost_device", **extra):
    r = fn("recovery", {"action": action, **extra}, token=user["access"])
    assert r.status_code == 200, r.text
    return r.json()["code"]


def redeem(user, code, action="redeem_lost_device", **extra):
    body = {"action": action, "code": code, **extra}
    if action == "redeem_lost_device":
        body.setdefault("acknowledge", True)
    return fn("recovery", body, token=user["access"])


def reset_limits():
    with db() as c:
        c.execute("delete from gem.rate_limit_counters")
        c.execute("delete from gem.recovery_attempts")
        c.commit()


def code_state(account, purpose=None):
    q = """select count(*) filter (where redeemed_at is not null), count(*) filter (where revoked_at is not null),
           count(*) filter (where redeemed_at is null and revoked_at is null and expires_at > now())
           from gem.recovery_codes where account_id=%s"""
    a = [account]
    if purpose:
        q += " and purpose=%s"; a.append(purpose)
    return tuple(dbq(q, a)[0])


def run_parallel(n, work):
    barrier, out = threading.Barrier(n, timeout=60), [None] * n

    def go(i):
        try:
            barrier.wait()
            out[i] = ("ok", work(i))
        except Exception as e:  # noqa
            out[i] = ("exc", repr(e))

    ts = [threading.Thread(target=go, args=(i,)) for i in range(n)]
    [t.start() for t in ts]
    [t.join(180) for t in ts]
    return out


def violations():
    return dbq("select account_id, detail from app.wallet_consistency_violations()")


def wait_http(url, headers, timeout=120):
    t0 = time.time()
    while time.time() - t0 < timeout:
        try:
            if httpx.get(url, headers=headers, timeout=5).status_code < 500:
                return True
        except Exception:
            pass
        time.sleep(2)
    return False


def forge_hs256(payload, secret=LEGACY_JWT_SECRET, header=None):
    h = header or {"alg": "HS256", "typ": "JWT"}
    p = _b64u(json.dumps(h).encode()) + "." + _b64u(json.dumps(payload).encode())
    return p + "." + _b64u(hmac.new(secret.encode(), p.encode(), hashlib.sha256).digest())


def forge_none(payload):
    return _b64u(json.dumps({"alg": "none", "typ": "JWT"}).encode()) + "." + _b64u(json.dumps(payload).encode()) + "."


def forge_es256_foreign_key(payload, kid=None):
    """A syntactically perfect ES256 token signed by a key Auth has never published."""
    import jwt
    from cryptography.hazmat.primitives.asymmetric import ec
    key = ec.generate_private_key(ec.SECP256R1())
    return jwt.encode(payload, key, algorithm="ES256", headers={"kid": kid} if kid else None)


def good_payload(user, **over):
    c = claims(user["access"])
    p = {"sub": c["sub"], "role": "authenticated", "aud": "authenticated", "iss": ISS, "session_id": c["session_id"],
         "exp": int(time.time()) + 600, "iat": int(time.time()), "is_anonymous": False}
    p.update(over)
    return p


import contextlib


@contextlib.contextmanager
def fault(name, table, when="before insert or update", sleep=None):
    """Temporarily attach a failing (or sleeping) trigger to a gem table; ALWAYS removed."""
    f = f"gem.s4_fault_{name}"
    act = f"perform pg_sleep({sleep});" if sleep else f"raise exception 'S4_FAULT_{name}';"
    with db(autocommit=True) as c:
        c.execute(f"create or replace function {f}() returns trigger language plpgsql as $$ begin {act} return new; end $$")
        c.execute(f"create trigger s4_fault_{name} {when} on {table} for each row execute function {f}()")
    try:
        yield
    finally:
        with db(autocommit=True) as c:
            c.execute(f"drop trigger if exists s4_fault_{name} on {table}")
            c.execute(f"drop function if exists {f}()")


def register(extra=None, body=None, key=PUB):
    return _client.post(f"{BASE}/functions/v1/register-device", headers={"apikey": key, "Content-Type": "application/json", **(extra or {})},
                        json=body or {})


def user_count():
    return dbval("select count(*) from auth.users")
