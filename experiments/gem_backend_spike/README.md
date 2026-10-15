# BeamShift M2C-S — local secure-backend technical spike (EXPERIMENTAL)

**Not production. Not wired to the game.** A proof of concept that a PostgreSQL-centred design (Supabase-shaped) can keep a
real-money gem wallet correct under concurrency, replay and failure. Local only, synthetic data only. No hosted Supabase, no
store API, no credentials, no billing, nothing in the Godot project reads or links to this folder.

Results: [`reports/M2C_S_SPIKE_RESULTS.md`](reports/M2C_S_SPIKE_RESULTS.md) ·
Security review: [`docs/GEM_SHOP_M2C_S_SECURITY_REVIEW.md`](../../docs/GEM_SHOP_M2C_S_SECURITY_REVIEW.md) ·
Go/no-go: [`docs/GEM_SHOP_M2C_S_DECISION_GATE.md`](../../docs/GEM_SHOP_M2C_S_DECISION_GATE.md)

## What ran, and what did not

| Component | Status |
|---|---|
| PostgreSQL 16.9 (portable EDB zip, localhost:54329) — schema, RLS, roles, plpgsql, real concurrent sessions, crash recovery | **RAN** |
| Google Play verification | **test double only** |
| Apple JWS/chain verification | official `app-store-server-library` 3.1.2 against a **synthetic** CA chain |
| Anonymous auth | **emulated** (`src/identity.py`) |
| **Supabase CLI / Docker / Supabase Auth / PostgREST / Edge Functions (Deno) / Vault / hosted runtime** | **UNVERIFIED — not available on this machine (no Docker, no Supabase CLI, no Node/Deno)** |

## Layout

```
supabase/migrations/0000_roles_bootstrap.sql  anon/authenticated/service_role/app_owner + two login roles (local passwords)
supabase/migrations/0001_core.sql             schema, constraints, functions, grants, RLS  (the whole backend model)
src/common.py                                 connections (3 roles), hashing, helpers
src/identity.py                               EMULATED anonymous sessions: JWT, expiry, refresh rotation + reuse detection
src/recovery/recovery.py                      recovery-code generation / peppered hashing / redeem service
src/verification/google_sim.py                Google Play simulator (12 scenarios) + verifier (retries, classification)
src/verification/apple_jws.py                 synthetic Apple chain/JWS + wrapper over the official library
src/fulfillment_service.py                    stand-in for the Edge Function: session -> verify -> record -> fulfil
tests/{unit,integration,concurrency,security} pytest suites (202 tests)
scripts/pg.sh                                 start | stop | restart | crash | reset | psql
reports/                                      metrics.json, junit.xml, M2C_S_SPIKE_RESULTS.md
```

## Setup (what was done, no admin rights, nothing system-wide)

Everything lives in git-ignored folders inside this directory (`.tools/`, `.data/`, `.venv/`).

```bash
# 1. PostgreSQL (portable): official EDB binaries zip, extracted WITHOUT pgAdmin/StackBuilder/docs (Windows MAX_PATH)
curl -L -o pg.zip https://get.enterprisedb.com/postgresql/postgresql-16.9-1-windows-x64-binaries.zip
#    sha256 of the file used: 304eb7dab70717015c4fd09986122e470d53a57a3a2b443d31e2c1d83d88db88
#    (binaries are NOT Authenticode-signed; integrity = HTTPS from EDB + recorded hash, not verified against a vendor-published hash)
python -I -c "import zipfile;z=zipfile.ZipFile('pg.zip');[z.extract(n,'.tools') for n in z.namelist() if not n.startswith(('pgsql/pgAdmin','pgsql/StackBuilder','pgsql/doc','pgsql/symbols'))]"
# 2. cluster (localhost only, scram-sha-256, throwaway password in .data/pw.txt)
.tools/pgsql/bin/initdb.exe -D .data/pg -U spike_admin --pwfile=.data/pw.txt -A scram-sha-256 -E UTF8 --locale=C
#    append to .data/pg/postgresql.conf:  listen_addresses='127.0.0.1'  port=54329  max_connections=120
# 3. Python deps
python -m venv .venv && .venv/Scripts/python.exe -m pip install "psycopg[binary]" pytest cryptography app-store-server-library
```

## Run

```bash
./scripts/pg.sh start            # start (no Windows service)
./.venv/Scripts/python.exe -m pytest -q --junitxml=reports/junit.xml     # ~3.6 min; recreates DB gem_spike each run
./scripts/pg.sh stop
```

`pg.sh crash` = `pg_ctl stop -m immediate` + start (WAL crash recovery); `pg.sh reset` rebuilds the DB from the migrations;
`SPIKE_SKIP_RESET=1` keeps the current DB (used for the mutation checks, `MIGRATION=<file>` swaps the schema).

## Rules this spike followed

No `supabase link/db push`, no cloud project, no real store call, no real credential, no change to any file outside
`experiments/gem_backend_spike/` and the documentation listed in the results report. Secrets in this folder
(`spike_*_local` passwords, JWT secret, recovery pepper) are throwaway local values.

## M2C-S2 addendum (2026-10-14): real local Supabase stack

The "UNVERIFIED - no Docker/Supabase CLI" row above is superseded: Docker Desktop 4.95.0 + Supabase CLI 2.120.0 were installed (per-user, no admin),
the migration was ported (`s2/tools/build_migration.py`), two Edge Functions were written, and **98 HTTP tests + the 202-test S1 suite
(`SPIKE_TARGET=supabase`) pass against the real stack**. Setup, deltas, run and tear-down: [`s2/README.md`](s2/README.md).
Report: [`docs/GEM_SHOP_M2C_S2_REPORT.md`](../../docs/GEM_SHOP_M2C_S2_REPORT.md). Hosted Supabase, real store APIs and devices remain UNVERIFIED.
