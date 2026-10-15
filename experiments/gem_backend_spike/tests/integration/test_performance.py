"""LOCAL measurements only (one laptop, one Postgres, loopback). Not evidence of hosted-Supabase capacity."""
import os
import platform
import statistics
import threading
import time

from common import connect, fulfill
from helpers import errs, new_account, new_token, oks, record, run_parallel, violations, wallet


def pct(xs, p):
    xs = sorted(xs)
    return xs[min(len(xs) - 1, int(len(xs) * p))]


def stats(ms):
    return {"n": len(ms), "p50_ms": round(statistics.median(ms), 2), "p95_ms": round(pct(ms, .95), 2),
            "max_ms": round(max(ms), 2)}


def test_environment_recorded():
    record("environment", {"platform": platform.platform(), "cpu_count": os.cpu_count(), "python": platform.python_version(),
                           "postgres": "16.9 (EDB portable, Windows x64)", "note": "single local node, loopback, default tuning"})


def test_sequential_fulfilment_and_wallet_read_latency():
    accts = [new_account() for _ in range(300)]
    lat = []
    with connect() as c:
        for a in accts:
            t = time.perf_counter()
            fulfill(c, a, token=new_token())
            c.commit()
            lat.append((time.perf_counter() - t) * 1000)
    record("fulfil_latency_sequential_warm_connection", stats(lat))
    reads = []
    with connect("client", sub=accts[0]) as c:
        for _ in range(500):
            t = time.perf_counter()
            c.execute("select api.get_wallet()").fetchone()
            reads.append((time.perf_counter() - t) * 1000)
    record("wallet_read_latency_rpc", stats(reads))
    cold = []
    for _ in range(20):
        t = time.perf_counter()
        with connect() as c:
            c.execute("select 1").fetchone()
        cold.append((time.perf_counter() - t) * 1000)
    record("new_connection_overhead_scram", stats(cold))
    assert violations() == []


def _sampler(stop, out):
    with connect("admin", autocommit=True) as c:
        while not stop.is_set():
            out.append(c.execute("select count(*) from pg_stat_activity where datname=current_database() and state is not null "
                                 "and pid <> pg_backend_pid()").fetchone()[0])
            time.sleep(0.05)


def test_concurrent_throughput_distinct_wallets_and_contended_wallet():
    workers, each = 16, 40
    accts = [new_account() for _ in range(workers)]
    shared = new_account()
    lat_d, lat_s = [], []

    def distinct(i, c):
        for _ in range(each):
            t = time.perf_counter()
            fulfill(c, accts[i], token=new_token())
            c.commit()
            lat_d.append((time.perf_counter() - t) * 1000)

    def contended(i, c):
        for _ in range(each):
            t = time.perf_counter()
            fulfill(c, shared, token=new_token())
            c.commit()
            lat_s.append((time.perf_counter() - t) * 1000)

    stop, conns = threading.Event(), []
    th = threading.Thread(target=_sampler, args=(stop, conns))
    th.start()
    t0 = time.perf_counter()
    res = run_parallel(distinct, workers)
    d_s = time.perf_counter() - t0
    t0 = time.perf_counter()
    res2 = run_parallel(contended, workers)
    c_s = time.perf_counter() - t0
    stop.set()
    th.join()
    n = workers * each
    assert errs(res) == [] and errs(res2) == []
    assert all(wallet(a)["purchased"] == 300 * each for a in accts)
    assert wallet(shared)["purchased"] == 300 * n and violations() == []
    record("throughput_distinct_wallets", {"workers": workers, "txns": n, "seconds": round(d_s, 2),
                                           "txn_per_s": round(n / d_s, 1), "latency": stats(lat_d), "errors": 0})
    record("throughput_single_contended_wallet", {"workers": workers, "txns": n, "seconds": round(c_s, 2),
                                                  "txn_per_s": round(n / c_s, 1), "latency": stats(lat_s), "errors": 0})
    record("db_connections_seen_during_load", {"max_active_backends": max(conns or [0]), "workers": workers})
