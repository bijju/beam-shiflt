"""M2C-S2 test helpers. EXPERIMENTAL: local Supabase stack only (127.0.0.1), synthetic data, throwaway keys.

Keys below are the Supabase CLI's PUBLIC local-development defaults (identical on every machine), not secrets.
The fake-store / binding / pepper values equal s2/supabase/functions/.env (local throwaway).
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

LEGACY_JWT_SECRET = "super-secret-jwt-token-with-at-least-32-characters-long"
DB = dict(host="127.0.0.1", port=54322, dbname="postgres")
FAKE_STORE_SECRET = "s2-fake-store-secret-local-only-0123456789"
BINDING_KEY = "s2-binding-key-local-only"
RECOVERY_PEPPER = "s2-recovery-pepper-local-only"
ROOT = pathlib.Path(__file__).resolve().parents[2]

METRICS: dict = {}


def record(k, v):
    METRICS[k] = v


def write_metrics():
    p = ROOT / "reports" / "s2_metrics.json"
    old = json.loads(p.read_text()) if p.exists() else {}
    old.update(METRICS)
    p.write_text(json.dumps(old, indent=2, sort_keys=True))


def db(user="postgres", password="postgres", autocommit=False):
    return psycopg.connect(user=user, password=password, autocommit=autocommit, connect_timeout=10, **DB)


def dbq(sql, params=()):
    with db() as c:
        return c.execute(sql, params).fetchall()


def dbval(sql, params=()):
    r = dbq(sql, params)
    return r[0][0] if r else None


def hdr(token=None, key=PUB, profile=None, extra=None):
    h = {"apikey": key, "Content-Type": "application/json"}
    h["Authorization"] = f"Bearer {token if token else key}"
    if profile:
        h["Content-Profile"] = profile
        h["Accept-Profile"] = profile
    if extra:
        h.update(extra)
    return h


_client = httpx.Client(timeout=30, limits=httpx.Limits(max_connections=200))


def signup() -> dict:
    r = _client.post(f"{BASE}/auth/v1/signup", headers={"apikey": PUB, "Content-Type": "application/json"}, json={})
    assert r.status_code == 200, r.text
    j = r.json()
    return {"uid": j["user"]["id"], "access": j["access_token"], "refresh": j["refresh_token"], "raw": j}


def refresh(refresh_token):
    return _client.post(f"{BASE}/auth/v1/token?grant_type=refresh_token", headers={"apikey": PUB},
                        json={"refresh_token": refresh_token})


def rpc(name, body=None, token=None, key=PUB, profile="api", client=None, extra=None):
    return (client or _client).post(f"{BASE}/rest/v1/rpc/{name}", headers=hdr(token, key, profile, extra), json=body or {})


def fn(name, body=None, token=None, key=PUB, extra=None, client=None, timeout=None):
    h = {"apikey": key, "Content-Type": "application/json"}
    if token or key:
        h["Authorization"] = f"Bearer {token or key}"
    if extra:
        h.update(extra)
    kw = {"timeout": timeout} if timeout else {}
    return (client or _client).post(f"{BASE}/functions/v1/{name}", headers=h, json=body or {}, **kw)


def wallet(user) -> dict:
    r = rpc("get_wallet", token=user["access"])
    assert r.status_code == 200, r.text
    return r.json()


def _b64u(b: bytes) -> str:
    return base64.urlsafe_b64encode(b).decode().rstrip("=")


def binding_for(account_id) -> str:
    return hmac.new(BINDING_KEY.encode(), str(account_id).encode(), hashlib.sha256).hexdigest()[:32]


def make_receipt(account_id, *, token=None, product="beamshift_gems_300", state="PURCHASED", quantity=1, binding=None,
                 order=None, secret=FAKE_STORE_SECRET) -> dict:
    token = token or "tok-" + str(uuid.uuid4())
    payload = {"token": token, "product_id": product, "binding": binding if binding is not None else binding_for(account_id),
               "order_id": order or "GPA.syn-" + uuid.uuid4().hex[:12], "quantity": quantity, "state": state}
    p64 = _b64u(json.dumps(payload).encode())
    sig = hmac.new(secret.encode(), p64.encode(), hashlib.sha256).hexdigest()
    return {"receipt": f"{p64}.{sig}", "token": token, "payload": payload, "p64": p64, "sig": sig}


def purchase(user, **kw):
    """Submit a freshly-bound synthetic receipt for `user` through the real Edge Function."""
    rc = make_receipt(account_of(user), **kw)
    r = fn("fulfill-purchase", {"receipt": rc["receipt"], "product_id": rc["payload"]["product_id"]}, token=user["access"])
    return r, rc


def account_of(user):
    return dbval("select app.resolve_account(%s::uuid)", (user["uid"],))


def run_parallel(n, work, *, same_client=False):
    """Run work(i) in n threads released together; returns [("ok", value) | ("exc", repr)]."""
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
    with db() as c:
        return c.execute("select account_id, detail from app.wallet_consistency_violations()").fetchall()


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
