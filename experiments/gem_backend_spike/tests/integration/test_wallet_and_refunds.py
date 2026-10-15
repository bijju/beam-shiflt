import psycopg
import pytest

from common import connect, err_code, fulfill, sha256_hex
from helpers import count, ledger_rows, new_account, new_token, violations, wallet


def buy(a, product="beamshift_gems_300", tok=None):
    tok = tok or new_token()
    with connect() as c:
        fulfill(c, a, token=tok, product=product)
        c.commit()
    return tok


def svc(sql, params=()):
    with connect() as c:
        try:
            r = c.execute(sql, params).fetchone()[0]
            c.commit()
            return r
        except psycopg.Error as e:
            c.rollback()
            return {"error": err_code(e)}


def spend(a, key, reason="hint", cost=20):
    return svc("select app.spend_gems(%s,%s,%s,%s)", (a, key, reason, cost))


# ------------------------------- wallet -------------------------------
def test_spend_is_earned_first_then_purchased():
    a = new_account()
    for lvl in range(1, 4):                                  # 30 earned
        assert svc("select app.claim_reward(%s,%s)", (a, f"p|{lvl}|6"))["credited"]
    buy(a, "beamshift_gems_100")                             # 100 purchased
    w = spend(a, "k1", "reset", 30)["wallet"]                # exactly the earned balance
    assert (w["earned"], w["purchased"]) == (0, 100)
    buy(a, "beamshift_gems_100")
    assert svc("select app.claim_reward(%s,'c|1')", (a,))["wallet"]["earned"] == 10
    w = spend(a, "k2", "hint", 20)["wallet"]                 # 10 earned + 10 purchased
    assert (w["earned"], w["purchased"], w["balance"]) == (0, 190, 190)
    assert violations() == []


def test_insufficient_balance_changes_nothing():
    a = new_account()
    assert spend(a, "k")["error"] == "INSUFFICIENT_GEMS"
    assert ledger_rows(a) == 0 and wallet(a)["version"] == 0


def test_duplicate_spend_key_returns_same_result_without_second_debit():
    a = new_account()
    buy(a, "beamshift_gems_100")
    r1, r2 = spend(a, "same"), spend(a, "same")
    assert r1["replay"] is False and r2["replay"] is True and wallet(a)["balance"] == 80


def test_spend_key_reuse_with_different_reason_rejected():
    a = new_account()
    buy(a, "beamshift_gems_100")
    spend(a, "k", "hint", 20)
    assert spend(a, "k", "reset", 30)["error"] == "IDEMPOTENCY_KEY_REUSED"
    assert svc("select app.claim_reward(%s,'c|2')", (a,))["credited"]
    assert spend(a, "reward:c|2", "hint", 20)["error"] == "IDEMPOTENCY_KEY_REUSED"   # collides with a reward key


@pytest.mark.parametrize("cost", [0, -5, None])
def test_invalid_cost_rejected(cost):
    a = new_account()
    buy(a)
    assert spend(a, "k", cost=cost)["error"] == "INVALID_COST" and wallet(a)["balance"] == 300


def test_missing_idempotency_key_rejected():
    a = new_account()
    buy(a)
    assert spend(a, "")["error"] == "MISSING_IDEMPOTENCY_KEY"


def test_rewards_once_per_key_and_validated():
    a = new_account()
    assert svc("select app.claim_reward(%s,'p|1|6')", (a,))["credited"] is True
    assert svc("select app.claim_reward(%s,'p|1|6')", (a,))["credited"] is False
    assert wallet(a)["earned"] == 10
    for bad in ("p|0|6", "p|4001|6", "p|1|7", "c|141|", "c|141", "x|1", "", "p|1|6; drop table", "p|01|6", "c|0", "p|1|0"):
        assert svc("select app.claim_reward(%s,%s)", (a, bad))["error"] == "INVALID_REWARD_KEY", bad
    assert wallet(a)["earned"] == 10


def test_reward_hourly_cap_bounds_farming():
    a = new_account()
    credited = 0
    for lvl in range(1, 70):
        r = svc("select app.claim_reward(%s,%s)", (a, f"p|{lvl}|6"))
        credited += 1 if r.get("credited") else 0
    assert credited == 60 and wallet(a)["earned"] == 600     # bounded, NOT prevented (see security review: no gameplay server)


def test_account_isolation_in_wallet_operations():
    a, b = new_account(), new_account()
    buy(a)
    assert spend(b, "k")["error"] == "INSUFFICIENT_GEMS"
    assert wallet(a)["balance"] == 300 and wallet(b)["balance"] == 0
    assert spend(__import__("uuid").uuid4(), "k")["error"] == "ACCOUNT_NOT_FOUND"


def test_rollback_on_midway_failure_keeps_wallet_intact():
    a = new_account()
    buy(a, "beamshift_gems_100")
    with connect() as c:
        c.execute("select app.spend_gems(%s,'k1','hint',20)", (a,))
        with pytest.raises(psycopg.errors.RaiseException):
            c.execute("select app.spend_gems(%s,'k2','hint',500)", (a,))
        c.rollback()                                          # the first spend was in the same aborted transaction
    assert wallet(a)["balance"] == 100 and ledger_rows(a, "spend") == 0 and violations() == []


def test_backend_interruption_mid_spend_leaves_no_partial_state():
    a = new_account()
    buy(a, "beamshift_gems_100")
    c = connect()
    c.execute("select app.spend_gems(%s,'k','hint',20)", (a,))
    c.close()                                                 # connection drops before COMMIT
    assert wallet(a)["balance"] == 100 and ledger_rows(a, "spend") == 0


# ---- client RPC surface: the amount is server-side, identity is auth.uid() ----
def test_client_rpc_spend_uses_server_prices_only():
    a = new_account()
    buy(a)
    with connect("client", sub=a) as c:
        assert c.execute("select api.spend_gems('r1','hint')").fetchone()[0]["wallet"]["balance"] == 280
        assert c.execute("select api.spend_gems('r2','reset')").fetchone()[0]["wallet"]["balance"] == 250
        c.commit()
        with pytest.raises(psycopg.errors.RaiseException) as e:
            c.execute("select api.spend_gems('r3','free_gems')")
        assert err_code(e.value) == "INVALID_REASON"
        c.rollback()
        with pytest.raises(psycopg.errors.UndefinedFunction):
            c.execute("select api.spend_gems('r4','hint', 1)")      # no cost parameter exists
        c.rollback()
        assert c.execute("select api.get_wallet()").fetchone()[0]["balance"] == 250


def test_client_rpc_without_identity_is_rejected():
    with connect("client") as c:
        with pytest.raises(psycopg.errors.RaiseException) as e:
            c.execute("select api.spend_gems('x','hint')")
        assert err_code(e.value) == "UNAUTHENTICATED"
        c.rollback()
        with pytest.raises(psycopg.errors.RaiseException) as e:
            c.execute("select api.claim_level_reward('c|1')")
        assert err_code(e.value) == "UNAUTHENTICATED"


# ------------------------------- refunds -------------------------------
def refund(tok, ev, policy="debt", kind="refund"):
    return svc("select app.apply_refund('google_play',%s,null,%s,%s,%s)", (ev, sha256_hex(tok), kind, policy))


@pytest.mark.parametrize("policy", ["debt", "purchased_only", "restrict"])
def test_refund_before_spending(policy):
    a, tok = new_account(), None
    tok = buy(a, "beamshift_gems_300")
    r = refund(tok, "e-" + new_token(), policy)
    assert (r["debited"], r["shortfall"]) == (300, 0)
    assert wallet(a) == dict(earned=0, purchased=0, debt=0, balance=0, version=2)
    assert count("select status from gem.accounts where id=%s", (a,)) == "active"
    assert violations() == []


@pytest.mark.parametrize("policy,debt,status", [("debt", 100, "active"), ("purchased_only", 0, "active"),
                                                ("restrict", 0, "purchases_suspended")])
def test_refund_after_partial_spend(policy, debt, status):
    a = new_account()
    tok = buy(a, "beamshift_gems_300")
    for i in range(10):
        spend(a, f"s{i}", "hint", 20)                         # 200 spent, 100 left
    r = refund(tok, "e-" + new_token(), policy)
    assert (r["debited"], r["shortfall"]) == (100, 200)
    w = wallet(a)
    assert w["purchased"] == 0 and w["debt"] == (200 if policy == "debt" else 0)
    assert count("select status from gem.accounts where id=%s", (a,)) == ("purchases_suspended" if policy == "restrict" else "active")
    assert violations() == []


def test_refund_after_all_spent_debt_policy_blocks_spending_until_repurchase_settles_it():
    a = new_account()
    tok = buy(a, "beamshift_gems_100")
    for i in range(5):
        spend(a, f"s{i}")
    r = refund(tok, "e-" + new_token(), "debt")
    assert (r["debited"], r["shortfall"]) == (0, 100) and wallet(a)["debt"] == 100
    assert spend(a, "blocked")["error"] == "DEBT_OUTSTANDING"
    out = svc("select app.claim_reward(%s,'c|5')", (a,))                     # earning is still allowed...
    assert out["wallet"]["earned"] == 10
    assert spend(a, "blocked2")["error"] == "DEBT_OUTSTANDING"               # ...but spending is not, while in debt
    buy(a, "beamshift_gems_300")                                             # new purchase settles 100 debt first
    w = wallet(a)
    assert (w["debt"], w["purchased"], w["earned"]) == (0, 200, 10)
    assert spend(a, "ok")["wallet"]["balance"] == 190
    assert violations() == []


def test_refund_after_all_spent_restrict_blocks_new_purchases():
    a = new_account()
    tok = buy(a, "beamshift_gems_100")
    for i in range(5):
        spend(a, f"s{i}")
    refund(tok, "e-" + new_token(), "restrict")
    with connect() as c:
        with pytest.raises(psycopg.errors.RaiseException) as e:
            fulfill(c, a, token=new_token())
        assert err_code(e.value) == "PURCHASES_SUSPENDED"
    assert spend(a, "still-fine")["error"] == "INSUFFICIENT_GEMS"           # (balance is 0) but not blocked by the policy


def test_duplicate_refund_notifications_apply_once():
    a = new_account()
    tok = buy(a, "beamshift_gems_100")
    ev = "e-" + new_token()
    r1, r2, r3 = refund(tok, ev), refund(tok, ev), refund(tok, "different-event-same-purchase")
    assert r1["duplicate"] is False and r2["duplicate"] is True and r3["duplicate"] is True
    assert ledger_rows(a, "refund_debit") == 1 and wallet(a)["purchased"] == 0


def test_refund_then_repeated_purchase_callbacks_do_not_recredit():
    a = new_account()
    tok = buy(a, "beamshift_gems_300")
    refund(tok, "e-" + new_token())
    with connect() as c:
        r = fulfill(c, a, token=tok, product="beamshift_gems_300")
        c.commit()
    assert r["duplicate"] is True and r["store_state"] == "refunded" and wallet(a)["purchased"] == 0


def test_refund_unknown_purchase_and_bad_policy():
    assert refund(new_token(), "e-" + new_token())["error"] == "PURCHASE_NOT_FOUND"
    a = new_account()
    tok = buy(a)
    assert refund(tok, "e-" + new_token(), "forgive")["error"] == "INVALID_POLICY"
    assert refund(tok, "", "debt")["error"] == "MISSING_EVENT_ID"


def test_refund_credit_never_negative_even_with_earned_gems_present():
    a = new_account()
    tok = buy(a, "beamshift_gems_100")
    svc("select app.claim_reward(%s,'c|9')", (a,))
    for i in range(5):
        spend(a, f"s{i}")                                   # spends earned (10) first, then 90 purchased
    r = refund(tok, "e-" + new_token(), "purchased_only")
    assert r["debited"] == 10 and r["shortfall"] == 90
    assert wallet(a)["earned"] == 0 and wallet(a)["purchased"] == 0
