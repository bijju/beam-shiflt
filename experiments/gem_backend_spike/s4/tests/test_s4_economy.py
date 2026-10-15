"""S4 purchase / wallet integrity on the least-privilege architecture (synthetic store double only; NO real purchase verification)."""
import uuid

import lib4 as lib
from lib4 import dbq, dbval, fn, make_user, make_receipt, purchase, rpc, wallet


def test_purchase_credits_exactly_the_catalog_amount_once_and_replay_is_idempotent():
    u = make_user()
    r, rc = purchase(u, product="beamshift_gems_750")
    assert r.status_code == 200 and r.json()["gems"] == 750 and r.json()["duplicate"] is False
    assert wallet(u)["purchased"] == 750
    r2 = fn("fulfill-purchase", {"receipt": rc["receipt"], "product_id": "beamshift_gems_750"}, token=u["access"])
    assert r2.status_code == 200 and r2.json()["duplicate"] is True and wallet(u)["purchased"] == 750
    assert dbval("select count(*) from gem.wallet_ledger where account_id=%s and entry_type='purchase_credit'", (u["uid"],)) == 1
    assert lib.violations() == []


def test_concurrent_identical_receipts_credit_once():
    u = make_user()
    rc = make_receipt(lib.account_of(u))
    out = lib.run_parallel(20, lambda i: fn("fulfill-purchase", {"receipt": rc["receipt"]}, token=u["access"]).status_code)
    sts = sorted(v for k, v in out if k == "ok")
    assert sts.count(200) + sts.count(429) == 20 and sts.count(200) >= 1, sts
    assert wallet(u)["purchased"] == 300 and dbval("select count(*) from gem.store_purchases where account_id=%s", (u["uid"],)) == 1
    assert lib.violations() == []


def test_same_store_token_on_two_accounts_is_refused():
    a, b = make_user(), make_user()
    tok = "shared-" + uuid.uuid4().hex
    assert purchase(a, token=tok)[0].status_code == 200
    r, _ = purchase(b, token=tok)
    assert r.status_code == 409 and "PURCHASE_OWNED_BY_OTHER_ACCOUNT" in r.text
    assert wallet(b)["purchased"] == 0


def test_tampered_or_unverifiable_evidence_never_credits():
    u = make_user()
    acct = lib.account_of(u)
    cases = {
        "bad_signature": make_receipt(acct, secret="not-the-store-key")["receipt"],
        "wrong_binding": make_receipt(acct, binding="0" * 32)["receipt"],
        "other_accounts_binding": make_receipt(acct, binding=lib.binding_for(uuid.uuid4()))["receipt"],
        "quantity_2": make_receipt(acct, quantity=2)["receipt"],
        "unknown_product": make_receipt(acct, product="beamshift_gems_999999")["receipt"],
        "garbage": "not.a.receipt", "empty": "",
    }
    for name, rcpt in cases.items():
        r = fn("fulfill-purchase", {"receipt": rcpt}, token=u["access"])
        assert r.status_code in (403, 422), (name, r.status_code, r.text)
    for st in ("PENDING", "REFUNDED", "CANCELLED"):
        r, _ = purchase(u, state=st)
        assert r.status_code in (202, 409)
    r, rc = purchase(u)
    bad = fn("fulfill-purchase", {"receipt": rc["receipt"], "claimed_gems": 99999}, token=u["access"])
    assert bad.status_code == 422 and "GEM_QUANTITY_MISMATCH" in bad.text
    assert wallet(u)["purchased"] in (0, 300)             # the only credit possible is the honest one
    assert lib.violations() == []


def test_spending_is_earned_first_idempotent_and_never_overdraws():
    u = make_user()
    for i in range(1, 3):
        rpc("claim_level_reward", {"p_key": f"p|{i}|3"}, token=u["access"])            # 20 earned
    purchase(u, product="beamshift_gems_100")                                        # 100 purchased
    k = "k-" + uuid.uuid4().hex
    r = rpc("spend_gems", {"p_key": k, "p_reason": "reset"}, token=u["access"]).json()          # 30 = 20 earned + 10 purchased
    assert (r["wallet"]["earned"], r["wallet"]["purchased"]) == (0, 90)
    r2 = rpc("spend_gems", {"p_key": k, "p_reason": "reset"}, token=u["access"]).json()
    assert r2["replay"] is True and r2["wallet"] == r["wallet"]
    assert rpc("spend_gems", {"p_key": k, "p_reason": "hint"}, token=u["access"]).status_code >= 400, "key reuse with another reason refused"
    out = lib.run_parallel(12, lambda i: rpc("spend_gems", {"p_key": f"c{i}-{k}", "p_reason": "hint"}, token=u["access"]).status_code)
    ok = sum(1 for kk, v in out if kk == "ok" and v == 200)
    assert ok == 4 and wallet(u)["balance"] == 10, (ok, wallet(u))
    assert wallet(u)["balance"] >= 0 and lib.violations() == []


def test_rewards_claim_once_validate_keys_and_cap_per_hour():
    u = make_user()
    assert rpc("claim_level_reward", {"p_key": "p|5|3"}, token=u["access"]).json()["credited"] is True
    assert rpc("claim_level_reward", {"p_key": "p|5|3"}, token=u["access"]).json()["credited"] is False
    for bad in ("p|0|3", "p|4001|3", "p|1|7", "c|141", "../x", "p|1|3;drop"):
        assert rpc("claim_level_reward", {"p_key": bad}, token=u["access"]).status_code >= 400, bad
    ok = 1                                                   # p|5|3
    for i in range(10, 80):
        r = rpc("claim_level_reward", {"p_key": f"p|{i}|3"}, token=u["access"])
        ok += r.status_code == 200
        if r.status_code != 200:
            assert "RATE_LIMITED" in r.text
            break
    assert ok == 60 and wallet(u)["earned"] == 600          # reward_hourly_cap = 60 claims per hour


def test_refund_policies_and_idempotency_through_the_operator_path():
    u = make_user()
    _, rc = purchase(u, product="beamshift_gems_300")
    ev = 'evt-' + uuid.uuid4().hex
    th = dbval("select purchase_token_hash from gem.store_purchases where account_id=%s", (u["uid"],))
    rpc("spend_gems", {"p_key": "s", "p_reason": "reset"}, token=u["access"])        # 30 spent -> 270 purchased left
    r = dbval("select app.apply_refund('google_play',%s,null,%s,'refund','debt')", (ev, th))
    assert r["debited"] == 270 and r["shortfall"] == 30
    assert wallet(u)["debt"] == 30 and wallet(u)["purchased"] == 0
    assert dbval("select app.apply_refund('google_play',%s,null,%s,'refund','debt')", (ev, th))["duplicate"] is True
    assert rpc("spend_gems", {"p_key": "s2", "p_reason": "hint"}, token=u["access"]).status_code >= 400, "outstanding debt blocks spending"
    assert lib.violations() == []


def test_ledger_is_append_only_even_for_the_owner():
    u = make_user()
    purchase(u)
    for q in ("update gem.wallet_ledger set earned_delta = 5", "delete from gem.wallet_ledger", "truncate gem.wallet_ledger"):
        try:
            lib.dbx(q)
            raise AssertionError(q)
        except AssertionError:
            raise
        except Exception as e:
            assert "LEDGER_APPEND_ONLY" in str(e), (q, e)


def test_links_are_immutable_and_only_cleaned_by_auth_user_deletion():
    from test_s4_recovery import funded
    a, b = funded(), make_user()
    lib.redeem(b, lib.issue(a))
    for q in ("update gem.account_links set account_id = auth_uid", "delete from gem.account_links", "truncate gem.account_links"):
        try:
            lib.dbx(q)
            raise AssertionError(q)
        except AssertionError:
            raise
        except Exception as e:
            assert "LINK_" in str(e), (q, e)
    assert lib.admin_delete_user(b["uid"]).status_code in (200, 204)
    assert dbval("select count(*) from gem.account_links where auth_uid=%s", (b["uid"],)) == 0
    assert dbval("select count(*) from gem.wallets where account_id=%s", (a["uid"],)) == 1, "the wallet outlives a device's deletion"


def test_wallet_provisioning_is_atomic_with_user_creation_under_concurrency():
    before = dbval("select count(*) from gem.wallets")
    out = lib.run_parallel(15, lambda i: make_user()["uid"])
    uids = [v for k, v in out if k == "ok"]
    assert len(uids) == 15
    assert dbval("select count(*) from gem.wallets") - before == 15
    assert dbval("select count(*) from gem.accounts a left join gem.wallets w on w.account_id=a.id where w.account_id is null") == 0
