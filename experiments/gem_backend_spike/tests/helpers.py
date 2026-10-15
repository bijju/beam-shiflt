import json
import pathlib
import threading
import time
import uuid

import psycopg

from common import ROOT, connect, err_code

METRICS: dict = {}


def record(name, value):
    METRICS[name] = value


def write_metrics():
    p = ROOT / "reports" / "metrics.json"
    old = json.loads(p.read_text()) if p.exists() else {}
    old.update(METRICS)
    p.write_text(json.dumps(old, indent=2, sort_keys=True))


def new_account() -> uuid.UUID:
    a = uuid.uuid4()
    with connect("service") as c:
        c.execute("select app.create_account(%s)", (a,))
        c.commit()
    return a


def new_token(prefix="tok") -> str:
    return f"{prefix}-{uuid.uuid4()}"


def wallet(acct) -> dict:
    with connect("service") as c:
        return c.execute("select app.wallet_json(%s)", (acct,)).fetchone()[0]


def count(sql, params=()):
    with connect("admin") as c:
        return c.execute(sql, params).fetchone()[0]


def ledger_rows(acct, entry_type=None):
    if entry_type:
        return count("select count(*) from gem.wallet_ledger where account_id=%s and entry_type=%s", (acct, entry_type))
    return count("select count(*) from gem.wallet_ledger where account_id=%s", (acct,))


def purchase_rows(acct):
    return count("select count(*) from gem.store_purchases where account_id=%s", (acct,))


def violations():
    with connect("service") as c:
        return c.execute("select account_id, detail from app.wallet_consistency_violations()").fetchall()


def run_parallel(fn, n, role="service"):
    """Run fn(i, conn) in n threads, each with its OWN PostgreSQL session (separate backend process), released together
    by a barrier so the statements genuinely overlap. Returns [("ok", value) | ("err", code) | ("exc", repr)]."""
    barrier, out = threading.Barrier(n, timeout=60), [None] * n

    def work(i):
        try:
            c = connect(role)
        except Exception as e:  # pragma: no cover
            out[i] = ("exc", repr(e))
            barrier.abort()
            return
        try:
            barrier.wait()
            out[i] = ("ok", fn(i, c))
        except psycopg.Error as e:
            out[i] = ("err", err_code(e))
        except Exception as e:
            out[i] = ("exc", repr(e))
        finally:
            c.close()

    ts = [threading.Thread(target=work, args=(i,)) for i in range(n)]
    [t.start() for t in ts]
    [t.join(120) for t in ts]
    return out


def oks(res):
    return [v for k, v in res if k == "ok"]


def errs(res):
    return [v for k, v in res if k != "ok"]
