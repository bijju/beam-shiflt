"""Purchase fulfilment through the REAL Edge Function (Deno) -> real Postgres, with the synthetic HMAC store double."""
import json
import statistics
import time

import httpx
import pytest

import lib
from lib import SECRET, PUB, db, dbq, dbval, fn, make_receipt, purchase, signup, wallet


def _unchanged_after(user, before, fn_):
    fn_()
    assert wallet(user) == before


def test_unauthenticated_requests_rejected():
    rc = make_receipt(signup()["uid"])
    assert fn("fulfill-purchase", {"receipt": rc["receipt"]}, token=None, key=PUB).status_code == 401      # publishable key only
    assert fn("fulfill-purchase", {"receipt": rc["receipt"]}, token="garbage").status_code == 401
    assert fn("fulfill-purchase", {"receipt": rc["receipt"]}, token=None, key=SECRET).status_code == 401   # service key is not a user
    assert dbval("select count(*) from gem.store_purchases where purchase_token_hash = encode(sha256(%s),'hex')", (rc["token"].encode(),)) == 0


def test_valid_purchase_credits_catalog_amount_once(user):
    r, rc = purchase(user)
    assert r.status_code == 200, r.text
    j = r.json()
    assert j["state"] == "FULFILLED" and j["duplicate"] is False and j["gems"] == 300
    assert wallet(user) == {"debt": 0, "earned": 0, "purchased": 300, "balance": 300, "version": 1}
    assert lib.violations() == []


def test_replay_is_idempotent(user):
    r, rc = purchase(user)
    again = [fn("fulfill-purchase", {"receipt": rc["receipt"]}, token=user["access"]) for _ in range(3)]
    assert all(x.status_code == 200 and x.json()["duplicate"] is True for x in again)
    assert wallet(user)["purchased"] == 300
    assert dbval("select count(*) from gem.wallet_ledger where account_id=%s and entry_type='purchase_credit'", (user["uid"],)) == 1


@pytest.mark.parametrize("product,gems", [("beamshift_gems_100", 100), ("beamshift_gems_750", 750), ("beamshift_gems_1600", 1600)])
def test_each_catalog_product_credits_its_own_amount(user, product, gems):
    r, _ = purchase(user, product=product)
    assert r.status_code == 200 and wallet(user)["purchased"] == gems


def test_forged_signature_is_rejected_and_changes_nothing(user):
    before = wallet(user)
    rc = make_receipt(user["uid"], secret="not-the-store-secret-xxxxxxxxxxxxxxxxxxxx")
    r = fn("fulfill-purchase", {"receipt": rc["receipt"]}, token=user["access"])
    assert r.status_code == 422 and r.json()["error"] == "RECEIPT_SIGNATURE_INVALID"
    assert wallet(user) == before


def test_tampered_payload_after_signing_is_rejected(user):
    rc = make_receipt(user["uid"], product="beamshift_gems_100")
    p = json.loads(__import__("base64").urlsafe_b64decode(rc["p64"] + "=="))
    p["product_id"] = "beamshift_gems_1600"
    forged = __import__("base64").urlsafe_b64encode(json.dumps(p).encode()).decode().rstrip("=") + "." + rc["sig"]
    r = fn("fulfill-purchase", {"receipt": forged}, token=user["access"])
    assert r.status_code == 422
    assert wallet(user)["balance"] == 0


def test_malformed_receipts_rejected(user):
    for bad in ("", "x", "a.b", "....", "💎" * 10, "a" * 200000):
        r = fn("fulfill-purchase", {"receipt": bad}, token=user["access"])
        assert r.status_code in (400, 413, 422), (bad[:10], r.status_code)
    assert wallet(user)["balance"] == 0


def test_receipt_bound_to_another_account_is_rejected():
    victim, thief = signup(), signup()
    rc = make_receipt(victim["uid"])                       # bound to the victim
    r = fn("fulfill-purchase", {"receipt": rc["receipt"]}, token=thief["access"])
    assert r.status_code == 403 and r.json()["error"] == "ACCOUNT_BINDING_FAILED"
    assert wallet(thief)["balance"] == 0 and wallet(victim)["balance"] == 0


def test_stolen_token_with_rebound_receipt_cannot_double_credit():
    a, b = signup(), signup()
    r, rc = purchase(a)
    assert r.status_code == 200
    stolen = make_receipt(b["uid"], token=rc["token"])     # same store token, receipt re-bound to the thief
    r2 = fn("fulfill-purchase", {"receipt": stolen["receipt"]}, token=b["access"])
    assert r2.status_code == 409 and r2.json()["error"] == "PURCHASE_OWNED_BY_OTHER_ACCOUNT"
    assert wallet(b)["balance"] == 0 and wallet(a)["purchased"] == 300


def test_client_gem_amount_is_never_used(user):
    rc = make_receipt(user["uid"], product="beamshift_gems_100")
    bad = fn("fulfill-purchase", {"receipt": rc["receipt"], "claimed_gems": 999999}, token=user["access"])
    assert bad.status_code == 422 and bad.json()["error"] == "GEM_QUANTITY_MISMATCH"
    assert wallet(user)["balance"] == 0
    ok = fn("fulfill-purchase", {"receipt": rc["receipt"], "claimed_gems": 100}, token=user["access"])
    assert ok.status_code == 200 and wallet(user)["purchased"] == 100


def test_client_product_mismatch_and_account_substitution_rejected(user):
    other = signup()
    rc = make_receipt(user["uid"], product="beamshift_gems_100")
    assert fn("fulfill-purchase", {"receipt": rc["receipt"], "product_id": "beamshift_gems_1600"}, token=user["access"]).status_code == 422
    assert fn("fulfill-purchase", {"receipt": rc["receipt"], "account_id": other["uid"]}, token=user["access"]).status_code == 403
    assert wallet(user)["balance"] == 0 and wallet(other)["balance"] == 0


@pytest.mark.parametrize("state,code", [("PENDING", 202), ("CANCELLED", 409), ("REFUNDED", 409)])
def test_non_purchased_states_never_credit(user, state, code):
    r, _ = purchase(user, state=state)
    assert r.status_code == code
    assert wallet(user)["balance"] == 0


def test_unknown_product_and_bad_quantity_rejected(user):
    r, _ = purchase(user, product="beamshift_gems_9999")
    assert r.status_code == 422 and r.json()["error"] == "UNKNOWN_PRODUCT"
    r, _ = purchase(user, quantity=2)
    assert r.status_code == 422 and r.json()["error"] == "INVALID_QUANTITY"
    r, _ = purchase(user, product="'; drop table gem.wallets;--")
    assert r.status_code == 422
    assert wallet(user)["balance"] == 0 and dbval("select count(*) from gem.wallets") > 0


def test_raw_purchase_token_is_never_persisted(user):
    r, rc = purchase(user)
    assert r.status_code == 200
    tok = rc["token"]
    with db() as c:
        for tbl in ("store_purchases", "purchase_verification_attempts", "wallet_ledger", "refund_records"):
            dump = c.execute(f"select t::text from gem.{tbl} t").fetchall()
            assert not any(tok in row[0] for row in dump), tbl


def test_verification_attempt_is_audited_with_hash_only(user):
    r, rc = purchase(user)
    rows = dbq("select evidence_key,result from gem.purchase_verification_attempts where account_id=%s", (user["uid"],))
    assert rows and all(len(e) == 64 and res == "ok" for e, res in rows)


def test_30_concurrent_identical_requests_credit_exactly_once(user):
    rc = make_receipt(user["uid"])
    out = lib.run_parallel(30, lambda i: fn("fulfill-purchase", {"receipt": rc["receipt"]}, token=user["access"]))
    res = [v for k, v in out if k == "ok"]
    assert len(res) == 30, out
    assert all(x.status_code == 200 for x in res), [x.text for x in res if x.status_code != 200][:3]
    assert sum(1 for x in res if x.json()["duplicate"] is False) == 1
    assert wallet(user)["purchased"] == 300 and wallet(user)["version"] == 1
    assert dbval("select count(*) from gem.wallet_ledger where account_id=%s", (user["uid"],)) == 1


def test_cross_account_race_on_one_token_has_one_winner():
    users = [signup() for _ in range(10)]
    token = "tok-race-" + str(time.time())
    rcs = [make_receipt(u["uid"], token=token) for u in users]
    out = lib.run_parallel(10, lambda i: fn("fulfill-purchase", {"receipt": rcs[i]["receipt"]}, token=users[i]["access"]))
    res = [v for k, v in out if k == "ok"]
    assert len(res) == 10
    wins = [i for i, x in enumerate(res) if x.status_code == 200]
    assert len(wins) == 1, [(x.status_code, x.text[:80]) for x in res]
    total = sum(wallet(u)["purchased"] for u in users)
    assert total == 300
    assert lib.violations() == []


def test_many_users_in_parallel_each_credited_once():
    users = [signup() for _ in range(20)]
    out = lib.run_parallel(20, lambda i: purchase(users[i], product="beamshift_gems_100")[0])
    assert all(k == "ok" and v.status_code == 200 for k, v in out), out
    assert all(wallet(u)["purchased"] == 100 for u in users)


def test_client_abort_then_retry_credits_once(user):
    """The client gives up mid-flight (timeout), then retries the same receipt: still exactly one credit."""
    rc = make_receipt(user["uid"])
    for _ in range(3):
        try:
            fn("fulfill-purchase", {"receipt": rc["receipt"]}, token=user["access"], client=httpx.Client(), timeout=0.002)
        except httpx.HTTPError:
            pass
    time.sleep(1.5)
    r = fn("fulfill-purchase", {"receipt": rc["receipt"]}, token=user["access"])
    assert r.status_code == 200
    assert wallet(user)["purchased"] == 300
    assert dbval("select count(*) from gem.wallet_ledger where account_id=%s and entry_type='purchase_credit'", (user["uid"],)) == 1


def test_logged_out_session_cannot_purchase():
    u = signup()
    lib._client.post(f"{lib.BASE}/auth/v1/logout?scope=global", headers={"apikey": PUB, "Authorization": f"Bearer {u['access']}"})
    rc = make_receipt(u["uid"])
    assert fn("fulfill-purchase", {"receipt": rc["receipt"]}, token=u["access"]).status_code == 401


def test_edge_function_connects_as_least_privilege_role_not_postgres():
    assert dbq("select rolsuper, rolbypassrls, rolcreaterole from pg_roles where rolname='gem_edge'") == [(False, False, False)]
    with db("gem_edge", "gem_edge_local") as c:
        for stmt in ("update gem.wallets set purchased_balance=1", "select * from auth.users", "delete from gem.wallet_ledger",
                     "insert into gem.products values ('beamshift_gems_5',5,true)"):
            with pytest.raises(Exception) as e:
                c.execute(stmt)
            assert "permission denied" in str(e.value).lower(), (stmt, e.value)
            c.rollback()
        # it CAN do exactly what the function needs
        assert c.execute("select count(*) >= 0 from gem.wallets").fetchone()[0] is True


def test_latency_and_cold_start_recorded():
    u = [signup() for _ in range(40)]
    lat = []
    for x in u:
        t0 = time.perf_counter()
        r, _ = purchase(x, product="beamshift_gems_100")
        lat.append((time.perf_counter() - t0) * 1000)
        assert r.status_code == 200
    lat.sort()
    lib.record("edge_fulfill_ms_p50", round(statistics.median(lat), 1))
    lib.record("edge_fulfill_ms_p95", round(lat[int(len(lat) * 0.95) - 1], 1))
    lib.record("edge_fulfill_ms_max", round(lat[-1], 1))
    assert lat[int(len(lat) * 0.95) - 1] < 5000
