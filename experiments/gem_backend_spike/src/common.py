"""Shared helpers for the M2C-S spike. EXPERIMENTAL: local PostgreSQL on 127.0.0.1:54329 only, synthetic data only."""
import hashlib
import hmac
import os
import pathlib
import shutil
import subprocess
import time
import uuid

import psycopg

# SPIKE_TARGET=supabase runs this same suite against the real local Supabase Postgres (M2C-S2); default = S1 plain PostgreSQL.
SUPABASE = os.environ.get("SPIKE_TARGET") == "supabase"
HOST, PORT, DBNAME = ("127.0.0.1", 54322, "postgres") if SUPABASE else ("127.0.0.1", 54329, "gem_spike")
DB_CONTAINER = "supabase_db_s2"
_DOCKER = shutil.which("docker") or os.path.expandvars("%LOCALAPPDATA%/Programs/DockerDesktop/resources/bin/docker.exe")
ROOT = pathlib.Path(__file__).resolve().parent.parent
_ADMIN_PW = (ROOT / ".data" / "pw.txt").read_text().strip() if (ROOT / ".data" / "pw.txt").exists() else ""

# Local throwaway values. Real secrets would live in a secret manager, never in source.
CREDS = {
    "service": ("spike_service", "spike_service_local"),
    "client": ("spike_client", "spike_client_local"),
    "admin": ("postgres", "postgres") if SUPABASE else ("spike_admin", _ADMIN_PW),
}
BINDING_KEY = b"spike-binding-key-local-only"
RECOVERY_PEPPER = b"spike-recovery-pepper-local-only"
JWT_SECRET = "spike-jwt-secret-local-only-0123456789abcdef"


def connect(role: str = "service", *, autocommit: bool = False, sub=None, dbname: str = DBNAME) -> psycopg.Connection:
    """Open a REAL separate PostgreSQL session (own backend process) as one of the three spike roles.
    `sub` emulates PostgREST setting request.jwt.claim.sub from a verified JWT (client role only)."""
    user, pw = CREDS[role]
    c = psycopg.connect(host=HOST, port=PORT, dbname=dbname, user=user, password=pw, autocommit=autocommit,
                        connect_timeout=10)
    if sub is not None:
        c.execute("select set_config('request.jwt.claim.sub', %s, false)", (str(sub),))
        c.commit()
    return c


def sha256_hex(s: str) -> str:
    return hashlib.sha256(s.encode()).hexdigest()


def account_binding(account_id) -> str:
    """Stand-in for Google's obfuscatedExternalAccountId / Apple's appAccountToken derivation."""
    return hmac.new(BINDING_KEY, str(account_id).encode(), hashlib.sha256).hexdigest()[:32]


def apple_account_token(account_id) -> str:
    return str(uuid.uuid5(uuid.NAMESPACE_URL, "beamshift-spike:" + str(account_id)))


def err_code(exc: BaseException) -> str:
    """The RAISE EXCEPTION message of a PostgreSQL error (our error codes), or the exception class name."""
    d = getattr(exc, "diag", None)
    if d is not None and d.message_primary:
        return d.message_primary
    return type(exc).__name__


def fulfill(c, account, *, store="google_play", txn=None, token=None, order=None, product="beamshift_gems_300",
            env="test", qty=1, binding=True, token_hash=None):
    """Call the privileged fulfilment function with a raw purchase token (hashed here, as the service layer would)."""
    th = token_hash if token_hash is not None else (sha256_hex(token) if token else None)
    return c.execute("select app.fulfill_purchase(%s,%s,%s,%s,%s,%s,%s,%s,%s)",
                     (account, store, txn, th, order, product, env, qty, binding)).fetchone()[0]


def pg_dump_data(*extra: str) -> str:
    """Data-only dump of the target database (used to prove no plaintext secrets are stored)."""
    if SUPABASE:
        return subprocess.run([_DOCKER, "exec", DB_CONTAINER, "pg_dump", "-U", "postgres", "-d", "postgres", "--data-only", *extra],
                              capture_output=True, text=True).stdout
    return subprocess.run([str(ROOT / ".tools/pgsql/bin/pg_dump.exe"), "-h", "127.0.0.1", "-p", "54329", "-U", "spike_admin",
                           "-d", "gem_spike", "--data-only", *extra], capture_output=True, text=True,
                          env={"PGPASSWORD": _ADMIN_PW, "SystemRoot": "C:/Windows"}).stdout


def pg_ctl(cmd: str) -> str:
    """start | stop | restart | crash for the active target. crash = immediate stop (no checkpoint) then start."""
    if SUPABASE:
        if cmd in ("restart",):
            subprocess.run([_DOCKER, "restart", DB_CONTAINER], capture_output=True, timeout=120)
        elif cmd == "crash":
            subprocess.run([_DOCKER, "kill", "-s", "KILL", DB_CONTAINER], capture_output=True, timeout=60)
            subprocess.run([_DOCKER, "start", DB_CONTAINER], capture_output=True, timeout=60)
        else:
            raise AssertionError("unsupported on supabase target: " + cmd)
        t0 = time.time()
        while time.time() - t0 < 120:
            try:
                psycopg.connect(host=HOST, port=PORT, dbname=DBNAME, user="postgres", password="postgres", connect_timeout=3).close()
                return "crashed-and-recovered" if cmd == "crash" else "restarted"
            except Exception:
                time.sleep(1)
        raise AssertionError("db did not come back")
    r = subprocess.run(["bash", "scripts/pg.sh", cmd], cwd=ROOT, capture_output=True, text=True, timeout=120)
    assert r.returncode == 0, r.stderr
    return r.stdout
