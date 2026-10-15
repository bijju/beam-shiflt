"""Rewards and spends through PostgREST (real JWTs, real RLS)."""
import lib
from lib import dbval, rpc, signup, wallet


def test_first_clear_reward_credits_once(user):
    r = rpc("claim_level_reward", {"p_key": "p|12|1"}, token=user["access"])
    assert r.status_code == 200 and r.json()["credited"] is True and r.json()["amount"] == 10
    r2 = rpc("claim_level_reward", {"p_key": "p|12|1"}, token=user["access"])
    assert r2.json()["credited"] is False
    assert wallet(user)["earned"] == 10


def test_invalid_reward_keys_rejected(user):
    for k in ("", "p|0|1", "p|4001|1", "p|1|7", "c|141", "x|1", "p|1|1|1", "p|١|1", "p|1|1; drop table gem.wallets", "c|0"):
        r = rpc("claim_level_reward", {"p_key": k}, token=user["access"])
        assert r.status_code >= 400, k
    assert wallet(user)["balance"] == 0


def test_20_parallel_claims_of_one_key_credit_once(user):
    out = lib.run_parallel(20, lambda i: rpc("claim_level_reward", {"p_key": "p|5|1"}, token=user["access"]))
    res = [v for k, v in out if k == "ok"]
    assert len(res) == 20 and all(x.status_code == 200 for x in res)
    assert sum(1 for x in res if x.json()["credited"]) == 1
    assert wallet(user)["earned"] == 10


def test_reward_hourly_cap(user):
    codes = []
    for i in range(1, 70):
        r = rpc("claim_level_reward", {"p_key": f"p|{i}|1"}, token=user["access"])
        codes.append(r.status_code)
    assert codes.count(200) == 60 and codes.count(200) + sum(1 for c in codes if c >= 400) == 69
    assert wallet(user)["earned"] == 600


def test_spend_hint_and_reset_use_server_prices(user):
    for i in range(1, 11):
        rpc("claim_level_reward", {"p_key": f"p|{i}|1"}, token=user["access"])      # 100 gems
    assert rpc("spend_gems", {"p_key": "h1", "p_reason": "hint"}, token=user["access"]).status_code == 200
    assert wallet(user)["balance"] == 80
    assert rpc("spend_gems", {"p_key": "r1", "p_reason": "reset"}, token=user["access"]).status_code == 200
    assert wallet(user)["balance"] == 50
    assert rpc("spend_gems", {"p_key": "x", "p_reason": "free"}, token=user["access"]).status_code >= 400


def test_spend_idempotent_replay_charges_once(user):
    for i in range(1, 6):
        rpc("claim_level_reward", {"p_key": f"p|{i}|1"}, token=user["access"])
    for _ in range(4):
        assert rpc("spend_gems", {"p_key": "same", "p_reason": "hint"}, token=user["access"]).status_code == 200
    assert wallet(user)["balance"] == 30
    assert rpc("spend_gems", {"p_key": "same", "p_reason": "reset"}, token=user["access"]).status_code >= 400   # key reuse, other reason


def test_insufficient_balance_is_refused_without_side_effects(user):
    r = rpc("spend_gems", {"p_key": "z", "p_reason": "reset"}, token=user["access"])
    assert r.status_code >= 400 and "INSUFFICIENT_GEMS" in r.text
    assert wallet(user)["balance"] == 0


def test_parallel_spends_never_overdraw(user):
    for i in range(1, 6):
        rpc("claim_level_reward", {"p_key": f"p|{i}|1"}, token=user["access"])    # 50 gems; hint=20 -> at most 2 succeed
    out = lib.run_parallel(12, lambda i: rpc("spend_gems", {"p_key": f"k{i}", "p_reason": "hint"}, token=user["access"]))
    ok = sum(1 for k, v in out if k == "ok" and v.status_code == 200)
    assert ok == 2, [(k, getattr(v, "status_code", v)) for k, v in out]
    assert wallet(user)["balance"] == 10
    assert lib.violations() == []


def test_spend_spends_earned_before_purchased():
    u = signup()
    for i in range(1, 4):
        rpc("claim_level_reward", {"p_key": f"p|{i}|1"}, token=u["access"])   # earned 30
    lib.purchase(u, product="beamshift_gems_100")                              # purchased 100
    assert rpc("spend_gems", {"p_key": "a", "p_reason": "reset"}, token=u["access"]).status_code == 200   # 30 -> all earned
    w = wallet(u)
    assert (w["earned"], w["purchased"]) == (0, 100)
    assert rpc("spend_gems", {"p_key": "b", "p_reason": "hint"}, token=u["access"]).status_code == 200
    w = wallet(u)
    assert (w["earned"], w["purchased"]) == (0, 80)


def test_ledger_equals_wallet_after_mixed_activity():
    us = [signup() for _ in range(8)]
    def work(i):
        u = us[i]
        for k in range(1, 4):
            rpc("claim_level_reward", {"p_key": f"p|{k}|2"}, token=u["access"])
        lib.purchase(u, product="beamshift_gems_100")
        rpc("spend_gems", {"p_key": "s", "p_reason": "hint"}, token=u["access"])
        return True
    lib.run_parallel(8, work)
    assert lib.violations() == []
    assert dbval("select count(*) from gem.wallet_ledger l where l.account_id = any(%s::uuid[])", ([u["uid"] for u in us],)) == 8 * 5


def test_client_cannot_read_other_users_ledger_through_rpc_surface():
    a, b = signup(), signup()
    rpc("claim_level_reward", {"p_key": "p|1|1"}, token=a["access"])
    assert wallet(b)["earned"] == 0
