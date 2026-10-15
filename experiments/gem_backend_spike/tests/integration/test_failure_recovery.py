"""Failure injection: lost responses, killed backends, a server restart and an immediate-stop crash (WAL recovery)."""
import subprocess
import threading
import time

import psycopg
import pytest

from common import ROOT, account_binding, connect, fulfill, pg_ctl, sha256_hex
from fulfillment_service import FulfillmentService
from google_sim import EXPECTED_PACKAGE, GooglePlaySimulator, GoogleVerifier
from helpers import count, ledger_rows, new_account, new_token, purchase_rows, record, violations, wallet
from identity import AnonAuth
from recovery import RecoveryService


def pg(cmd):
    return pg_ctl(cmd)


@pytest.fixture()
def env():
    auth, sim = AnonAuth(), GooglePlaySimulator()
    svc = FulfillmentService(auth, google_verifier=GoogleVerifier(sim))
    s = auth.sign_in_anonymous()
    return auth, sim, svc, s


def claim(tok, product="beamshift_gems_300"):
    return {"package_name": EXPECTED_PACKAGE, "product_id": product, "purchase_token": tok}


def test_timeout_before_commit_then_retry(env):
    auth, sim, svc, s = env
    tok = new_token()
    sim.register(tok, "valid", binding=account_binding(s["account_id"]))
    svc.hooks["before_commit"] = lambda: (_ for _ in ()).throw(TimeoutError("edge function timed out before COMMIT"))
    with pytest.raises(TimeoutError):
        svc.submit_google(s["access_token"], claim(tok))
    svc.hooks["before_commit"] = None
    assert purchase_rows(s["account_id"]) == 0 and ledger_rows(s["account_id"]) == 0 and wallet(s["account_id"])["balance"] == 0
    r = svc.submit_google(s["access_token"], claim(tok))
    assert r["fulfilled"] and not r["duplicate"] and wallet(s["account_id"])["purchased"] == 300


def test_timeout_after_commit_then_retry_cannot_double_credit(env):
    auth, sim, svc, s = env
    tok = new_token()
    sim.register(tok, "valid", binding=account_binding(s["account_id"]))
    svc.hooks["after_commit"] = lambda: (_ for _ in ()).throw(TimeoutError("response lost after COMMIT"))
    with pytest.raises(TimeoutError):
        svc.submit_google(s["access_token"], claim(tok))
    svc.hooks["after_commit"] = None
    assert wallet(s["account_id"])["purchased"] == 300                       # durable although the client saw a failure
    for _ in range(3):
        r = svc.submit_google(s["access_token"], claim(tok))
        assert r["duplicate"] is True and r["fulfilled"] is True
    assert wallet(s["account_id"])["purchased"] == 300 and ledger_rows(s["account_id"], "purchase_credit") == 1


def test_four_states_are_distinct(env):
    auth, sim, svc, s = env
    tok = new_token()
    sim.register(tok, "valid", binding=account_binding(s["account_id"]))
    r = svc.submit_google(s["access_token"], claim(tok))
    assert (r["verified"], r["fulfilled"], r["store_completed"], r["client_confirmed"]) == (True, True, False, False)
    pid = r["purchase_id"]
    assert count("select status from gem.store_purchases where id=%s", (pid,)) == "fulfilled"
    with connect() as c:                                 # what the sweeper would do AFTER a successful store consume/ack
        c.execute("select app.mark_store_completed(%s)", (pid,))
        c.commit()
    r2 = svc.submit_google(s["access_token"], claim(tok))
    assert r2["store_completed"] is True and r2["duplicate"] and wallet(s["account_id"])["purchased"] == 300
    assert count("select status from gem.store_purchases where id=%s", (pid,)) == "store_completed"


def test_store_completion_not_performed_leaves_purchase_recoverable(env):
    """Fulfilled but never consumed: a later sweep/retry still sees one credit and may complete the store step safely."""
    auth, sim, svc, s = env
    tok = new_token()
    sim.register(tok, "valid", binding=account_binding(s["account_id"]))
    svc.submit_google(s["access_token"], claim(tok))
    pending = count("select count(*) from gem.store_purchases where account_id=%s and status='fulfilled'", (s["account_id"],))
    assert pending == 1                                   # exactly what a sweeper query would find
    for _ in range(3):
        svc.submit_google(s["access_token"], claim(tok))
    assert wallet(s["account_id"])["purchased"] == 300


def test_verification_service_unavailable_then_recovers(env):
    auth, sim, svc, s = env
    tok = new_token()
    sim.register(tok, "unavailable", binding=account_binding(s["account_id"]))
    r = svc.submit_google(s["access_token"], claim(tok))
    assert r["state"] == "RETRY_LATER" and not r["fulfilled"] and wallet(s["account_id"])["balance"] == 0
    sim.register(tok, "valid", binding=account_binding(s["account_id"]))            # store comes back
    r = svc.submit_google(s["access_token"], claim(tok))
    assert r["fulfilled"] and wallet(s["account_id"])["purchased"] == 300
    rows = count("select count(*) from gem.purchase_verification_attempts where account_id=%s", (s["account_id"],))
    assert rows == 2


def test_session_expiry_then_refresh_then_retry(env):
    class Clock:
        t = 1_800_000_000.0

        def __call__(self):
            return self.t
    clk = Clock()
    auth = AnonAuth(access_ttl=60, clock=clk)
    sim = GooglePlaySimulator()
    svc = FulfillmentService(auth, google_verifier=GoogleVerifier(sim))
    s = auth.sign_in_anonymous()
    tok = new_token()
    sim.register(tok, "valid", binding=account_binding(s["account_id"]))
    clk.t += 120
    assert svc.submit_google(s["access_token"], claim(tok))["error"] == "TOKEN_EXPIRED"
    s2 = auth.refresh(s["refresh_token"])
    r = svc.submit_google(s2["access_token"], claim(tok))
    assert r["fulfilled"] and svc.submit_google(s2["access_token"], claim(tok))["duplicate"]
    assert wallet(s["account_id"])["purchased"] == 300


def test_connection_killed_while_holding_the_wallet_lock_does_not_wedge_or_double_credit():
    a, tok = new_account(), new_token()
    holder = connect("admin")
    holder.execute("select 1 from gem.wallets where account_id=%s for update", (a,))     # a stuck/failed worker
    pid = holder.execute("select pg_backend_pid()").fetchone()[0]
    out = {}

    def retry():
        with connect() as c:
            t0 = time.perf_counter()
            out["r"] = fulfill(c, a, token=tok)
            c.commit()
            out["waited"] = time.perf_counter() - t0
    t = threading.Thread(target=retry)
    t.start()
    time.sleep(1.0)
    assert t.is_alive()                                   # genuinely blocked behind the lock
    with connect("admin") as adm:
        adm.execute("select pg_terminate_backend(%s)", (pid,))
        adm.commit()
    t.join(30)
    assert not t.is_alive() and out["r"]["duplicate"] is False and out["waited"] >= 0.9
    assert wallet(a)["purchased"] == 300 and ledger_rows(a, "purchase_credit") == 1
    record("killed_lock_holder_retry_wait_s", round(out["waited"], 2))


def test_connection_killed_mid_fulfilment_transaction_rolls_back_cleanly():
    a, tok = new_account(), new_token()
    victim = connect()
    fulfill(victim, a, token=tok)                         # uncommitted: wallet row is locked, purchase+ledger rows invisible
    pid = victim.execute("select pg_backend_pid()").fetchone()[0]
    with connect("admin") as adm:
        adm.execute("select pg_terminate_backend(%s)", (pid,))
        adm.commit()
    with pytest.raises(psycopg.OperationalError):
        victim.commit()
    assert purchase_rows(a) == 0 and ledger_rows(a) == 0
    with connect() as c:
        r = fulfill(c, a, token=tok)
        c.commit()
    assert r["duplicate"] is False and wallet(a)["purchased"] == 300


def test_server_restart_preserves_committed_credit_and_retry_is_idempotent():
    a, tok = new_account(), new_token()
    with connect() as c:
        fulfill(c, a, token=tok)
        c.commit()
    pg("restart")
    with connect() as c:
        r = fulfill(c, a, token=tok)
        c.commit()
    assert r["duplicate"] is True and wallet(a)["purchased"] == 300 and violations() == []


def test_immediate_stop_crash_recovers_committed_and_discards_uncommitted():
    committed_acct, committed_tok = new_account(), new_token()
    inflight_acct, inflight_tok = new_account(), new_token()
    with connect() as c:
        fulfill(c, committed_acct, token=committed_tok)
        c.commit()
    inflight = connect()
    fulfill(inflight, inflight_acct, token=inflight_tok)  # never committed
    assert "crashed-and-recovered" in pg("crash")         # pg_ctl stop -m immediate: no shutdown checkpoint, WAL replay on start
    assert wallet(committed_acct)["purchased"] == 300 and ledger_rows(committed_acct, "purchase_credit") == 1
    assert purchase_rows(inflight_acct) == 0 and wallet(inflight_acct)["balance"] == 0
    with connect() as c:                                   # both retries behave: committed -> duplicate, in-flight -> credit once
        assert fulfill(c, committed_acct, token=committed_tok)["duplicate"] is True
        assert fulfill(c, inflight_acct, token=inflight_tok)["duplicate"] is False
        c.commit()
    assert wallet(inflight_acct)["purchased"] == 300 and violations() == []
    inflight.close()


def test_recovery_after_reinstall_returns_same_wallet_and_new_code():
    auth, rs = AnonAuth(), RecoveryService()
    old = auth.sign_in_anonymous()
    with connect() as c:
        fulfill(c, old["account_id"], token=new_token(), product="beamshift_gems_750")
        c.commit()
    code = rs.issue(old["account_id"])                    # shown to the player once, e.g. "write this down"
    # ---- reinstall: the new install has NO session, so sign-in creates a fresh EMPTY account ----
    fresh = auth.sign_in_anonymous()
    assert fresh["account_id"] != old["account_id"] and wallet(fresh["account_id"])["balance"] == 0
    res = rs.redeem(code, "device-fingerprint-2")
    assert res["ok"] and res["account_id"] == str(old["account_id"])
    restored = auth.session_for_account(res["account_id"])
    assert auth.validate(restored["access_token"]) == old["account_id"]
    with connect("client", sub=restored["account_id"]) as c:
        assert c.execute("select api.get_wallet()").fetchone()[0]["purchased"] == 750
    assert rs.redeem(code, "device-fingerprint-2")["error"] == "INVALID_CODE"
    assert rs.redeem(res["new_code"], "device-fingerprint-3")["ok"]


def test_recovery_code_survives_crash():
    a, rs = new_account(), RecoveryService()
    code = rs.issue(a)
    pg("crash")
    assert rs.redeem(code, "after-crash")["account_id"] == str(a)
