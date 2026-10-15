"""M2C-S4 local provisioning (EXPERIMENTAL, local stack only): the un-versioned step the migrations deliberately do NOT contain.

1. generates FRESH random secrets (never reused across runs unless --keep),
2. enables the gem_edge login with a generated password (the migration creates the role NOLOGIN, with no password),
3. writes supabase/functions/.env (git-ignored) for `supabase functions serve --env-file`.

Run:  ../.venv/Scripts/python.exe -I tools/provision_local.py [--keep]
Hosted equivalent: the same three secrets are set as Supabase function secrets / Vault by the OWNER; nothing is committed.
"""
import pathlib
import secrets
import sys

import psycopg

ROOT = pathlib.Path(__file__).resolve().parents[1]
ENV = ROOT / "supabase" / "functions" / ".env"
# The Supabase CLI's PUBLIC local-development API keys (identical on every machine; not secrets).
PUB = "sb_publishable_ACJWlzQHlZjBrEguHvfOxg_3BJgxAaH"


def local_secret_key() -> str:
    """Local-stack secret API key: env BEAMSHIFT_LOCAL_SECRET_KEY, else `supabase status -o env`. Never printed."""
    import os, shutil, subprocess
    v = os.environ.get("BEAMSHIFT_LOCAL_SECRET_KEY", "").strip()
    if v:
        return v
    exe = shutil.which("supabase") or str(ROOT.parents[0] / ".tools" / "supabase-cli" / "supabase.exe")
    try:
        out = subprocess.run([exe, "status", "-o", "env"], cwd=ROOT / "supabase", capture_output=True, text=True, timeout=60).stdout
    except (OSError, subprocess.SubprocessError):
        out = ""
    for line in out.splitlines():
        if line.startswith("SECRET_KEY="):
            return line.split("=", 1)[1].strip().strip('"')
    sys.exit("local Supabase secret key unavailable: start the local stack (supabase start) or set BEAMSHIFT_LOCAL_SECRET_KEY")


def main() -> None:
    keep = "--keep" in sys.argv and ENV.exists()
    if keep:
        old = dict(l.split("=", 1) for l in ENV.read_text().splitlines() if "=" in l)
        vals = {k: old[k] for k in ("ORIGIN_PEPPER", "RECOVERY_PEPPER", "FAKE_STORE_SECRET", "BINDING_KEY", "GEM_DB_PASSWORD")}
    else:
        vals = {k: secrets.token_hex(24) for k in ("ORIGIN_PEPPER", "RECOVERY_PEPPER", "FAKE_STORE_SECRET", "BINDING_KEY", "GEM_DB_PASSWORD")}
    with psycopg.connect(host="127.0.0.1", port=54322, dbname="postgres", user="postgres", password="postgres", autocommit=True) as c:
        c.execute(f"alter role gem_edge login password '{vals['GEM_DB_PASSWORD']}' connection limit 30")
    lines = {
        "GEM_PUBLISHABLE_KEY": PUB,
        "GEM_SECRET_KEY": local_secret_key(),                                  # local default secret key; hosted: owner-created secret key
        "GEM_JWT_ISSUER": "http://127.0.0.1:54321/auth/v1",           # hosted: https://<ref>.supabase.co/auth/v1
        "GEM_DB_URL": f"postgresql://gem_edge:{vals['GEM_DB_PASSWORD']}@db:5432/postgres",
        **vals,
    }
    ENV.write_text("\n".join(f"{k}={v}" for k, v in lines.items()) + "\n")
    print("provisioned:", ", ".join(sorted(lines)), "(values not printed)")


if __name__ == "__main__":
    main()
