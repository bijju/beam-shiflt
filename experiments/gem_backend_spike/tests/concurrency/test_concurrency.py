"""Real concurrent PostgreSQL sessions (one backend process each), released together by a barrier."""
import time
import uuid

import pytest

from common import connect, fulfill, sha256_hex
from helpers import (count, errs, ledger_rows, new_account, new_token, oks, purchase_rows, record, run_parallel,
                     violations, wallet)
from recovery import RecoveryService


def _fulfil_op(acct, tok, **kw):
    def op(i, c):
        r = fulfill(c, acct, token=tok, **kw)
        c.commit()
        return r
    return op


@pytest.mark.parametrize("n", [2, 10, 50])
def test_n_identical_concurrent_requests_credit_exactly_once(n):
    a, tok = new_account(), new_token()
    res = run_parallel(_fulfil_op(a, tok), n)
    assert errs(res) == [], errs(res)
    firsts = [r for r in oks(res) if r["duplicate"] is False]
    dups = [r for r in oks(res) if r["duplicate"] is True]
    assert len(firsts) == 1 and len(dups) == n - 1
    assert len({r["purchase_id"] for r in oks(res)}) == 1
    assert wallet(a)["purchased"] == 300 and ledger_rows(a, "purchase_credit") == 1 and purchase_rows(a) == 1
    assert violations() == []
    record(f"concurrent_identical_{n}", {"credits": 1, "duplicates_returned": len(dups), "errors": 0})


def test_repeated_rounds_of_50_identical_requests_never_double_credit():
    total_credits = 0
    for _ in range(10):
        a, tok = new_account(), new_token()
        res = run_parallel(_fulfil_op(a, tok), 50)
        assert errs(res) == []
        assert wallet(a)["purchased"] == 300
        total_credits += ledger_rows(a, "purchase_credit")
    assert total_credits == 10
    record("repeated_rounds_50x10", {"rounds": 10, "requests": 500, "credits": total_credits})


@pytest.mark.parametrize("store", ["google_play", "app_store"])
def test_same_purchase_for_many_accounts_credits_exactly_one_account(store):
    rounds, n = 15, 10
    for _ in range(rounds):
        accts = [new_account() for _ in range(n)]
        ident = new_token()

        def op(i, c):
            kw = dict(token=ident) if store == "google_play" else dict(txn=ident)
            r = fulfill(c, accts[i], store=store, **kw)
            c.commit()
            return r
        res = run_parallel(op, n)
        assert len(oks(res)) == 1, res
        assert errs(res) == ["PURCHASE_OWNED_BY_OTHER_ACCOUNT"] * (n - 1), errs(res)
        assert sum(wallet(x)["purchased"] for x in accts) == 300          # no cross-account fulfilment, no double credit
        winner = [x for x in accts if wallet(x)["purchased"] == 300]
        assert len(winner) == 1 and sum(purchase_rows(x) for x in accts) == 1
        assert sum(ledger_rows(x) for x in accts) == 1
    assert violations() == []
    record(f"cross_account_race_{store}", {"rounds": rounds, "accounts_per_round": n, "double_credits": 0})


def test_concurrent_distinct_purchases_same_wallet_sum_correctly():
    a, n = new_account(), 40
    prods = ["beamshift_gems_100", "beamshift_gems_300", "beamshift_gems_750", "beamshift_gems_1600"]
    gems = {"beamshift_gems_100": 100, "beamshift_gems_300": 300, "beamshift_gems_750": 750, "beamshift_gems_1600": 1600}

    def op(i, c):
        r = fulfill(c, a, token=new_token(), product=prods[i % 4])
        c.commit()
        return r
    res = run_parallel(op, n)
    assert errs(res) == []
    expected = sum(gems[prods[i % 4]] for i in range(n))
    w = wallet(a)
    assert w["purchased"] == expected and w["version"] == n and ledger_rows(a, "purchase_credit") == n
    assert violations() == []


def test_concurrent_spend_never_goes_negative():
    a = new_account()
    with connect() as c:
        fulfill(c, a, token=new_token(), product="beamshift_gems_100")
        c.commit()

    def op(i, c):
        r = c.execute("select app.spend_gems(%s,%s,'hint',20)", (a, f"spend-{i}")).fetchone()[0]
        c.commit()
        return r
    res = run_parallel(op, 20)
    assert len(oks(res)) == 5 and errs(res) == ["INSUFFICIENT_GEMS"] * 15
    w = wallet(a)
    assert w["balance"] == 0 and w["purchased"] == 0 and ledger_rows(a, "spend") == 5
    assert violations() == []


def test_concurrent_duplicate_spend_key_debits_once():
    a = new_account()
    with connect() as c:
        fulfill(c, a, token=new_token(), product="beamshift_gems_100")
        c.commit()

    def op(i, c):
        r = c.execute("select app.spend_gems(%s,'one-key','reset',30)", (a,)).fetchone()[0]
        c.commit()
        return r
    res = run_parallel(op, 25)
    assert errs(res) == []
    assert sum(1 for r in oks(res) if r["replay"] is False) == 1
    assert wallet(a)["balance"] == 70 and ledger_rows(a, "spend") == 1


def test_concurrent_earn_and_spend_stay_consistent():
    a = new_account()
    with connect() as c:
        fulfill(c, a, token=new_token(), product="beamshift_gems_100")
        c.commit()

    def op(i, c):
        if i % 2 == 0:
            r = c.execute("select app.claim_reward(%s,%s)", (a, f"c|{i + 1}")).fetchone()[0]
        else:
            r = c.execute("select app.spend_gems(%s,%s,'hint',20)", (a, f"mix-{i}")).fetchone()[0]
        c.commit()
        return r
    res = run_parallel(op, 30)
    claims = [r for r in oks(res) if "credited" in r and r["credited"]]
    spends = [r for r in oks(res) if "replay" in r]
    assert not [e for e in errs(res) if e != "INSUFFICIENT_GEMS"]
    w = wallet(a)
    assert w["earned"] + w["purchased"] == 100 + 10 * len(claims) - 20 * len(spends)
    assert w["earned"] >= 0 and w["purchased"] >= 0
    assert violations() == []


def test_concurrent_replayed_reward_claims_credit_once():
    a = new_account()

    def op(i, c):
        r = c.execute("select app.claim_reward(%s,'p|17|6')", (a,)).fetchone()[0]
        c.commit()
        return r
    res = run_parallel(op, 30)
    assert errs(res) == []
    assert sum(1 for r in oks(res) if r["credited"]) == 1 and wallet(a)["earned"] == 10


def test_concurrent_refund_events_apply_once():
    a, tok = new_account(), new_token()
    with connect() as c:
        fulfill(c, a, token=tok, product="beamshift_gems_100")
        c.commit()
    th = sha256_hex(tok)

    def op(i, c):
        # distinct event ids for the same purchase+kind AND an identical event id repeated: both must collapse to one refund
        eid = "evt-same" if i % 2 else f"evt-{i}"
        r = c.execute("select app.apply_refund('google_play',%s,null,%s,'refund','debt')", (eid, th)).fetchone()[0]
        c.commit()
        return r
    res = run_parallel(op, 20)
    assert errs(res) == []
    assert sum(1 for r in oks(res) if not r["duplicate"]) == 1
    w = wallet(a)
    assert w["purchased"] == 0 and w["debt"] == 0
    assert count("select count(*) from gem.refund_records") >= 1
    assert ledger_rows(a, "refund_debit") == 1
    assert violations() == []


def test_refund_racing_with_spending_keeps_books_balanced():
    for _ in range(5):
        a, tok = new_account(), new_token()
        with connect() as c:
            fulfill(c, a, token=tok, product="beamshift_gems_100")
            c.commit()
        th, ev = sha256_hex(tok), "evt-race-" + new_token()

        def op(i, c):
            if i == 0:
                r = c.execute("select app.apply_refund('google_play',%s,null,%s,'refund','debt')", (ev, th)).fetchone()[0]
            else:
                r = c.execute("select app.spend_gems(%s,%s,'hint',20)", (a, f"race-{i}")).fetchone()[0]
            c.commit()
            return r
        res = run_parallel(op, 8)
        assert not [e for e in errs(res) if e not in ("INSUFFICIENT_GEMS", "DEBT_OUTSTANDING")]
        refund = [r for r in oks(res) if "debited" in r][0]
        spent = sum(1 for r in oks(res) if r.get("replay") is False)
        w = wallet(a)
        # 100 gems purchased: spent*20 left the wallet legitimately; refund took what remained; any remainder is debt
        assert refund["debited"] + refund["shortfall"] == 100
        assert w["purchased"] == 100 - 20 * spent - refund["debited"] and w["purchased"] >= 0
        assert w["debt"] == refund["shortfall"]
        assert violations() == []


def test_concurrent_recovery_code_redemption_succeeds_once():
    a = new_account()
    svc = RecoveryService()
    code = svc.issue(a)

    def op(i, c):
        return svc.redeem(code, f"client-{i}")
    res = run_parallel(op, 20)
    wins = [r for r in oks(res) if r["ok"]]
    assert len(wins) == 1 and wins[0]["account_id"] == str(a)
    assert all(not r["ok"] and r["error"] == "INVALID_CODE" for r in oks(res) if not r["ok"])
    assert count("select count(*) from gem.recovery_codes where account_id=%s and redeemed_at is null and revoked_at is null", (a,)) == 1


def test_concurrent_recovery_rotation_leaves_one_active_code():
    a = new_account()
    svc = RecoveryService()
    svc.issue(a)

    def op(i, c):
        return svc.issue(a)
    res = run_parallel(op, 12)
    assert errs(res) == []
    assert count("select count(*) from gem.recovery_codes where account_id=%s and redeemed_at is null and revoked_at is null", (a,)) == 1
    assert count("select count(*) from gem.recovery_codes where account_id=%s", (a,)) == 13
