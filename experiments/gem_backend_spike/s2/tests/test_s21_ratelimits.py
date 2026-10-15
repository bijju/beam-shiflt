"""M2C-S2.1: which headers can be trusted, recovery rate limits (spoofing / concurrency / distributed / shared-IP),
independent sign-up gate. Local stack only; hosted proxy behaviour stays UNVERIFIED."""
import pytest

import lib
import lib21 as L
from lib import dbq, dbval, fn, rpc, signup, wallet
from test_recovery_http import issue, redeem, funded_user

import secrets


def _rh():
    return secrets.token_hex(32)


WRONG = "AAAA-BBBB-CCCC-DDDD-EEEE-FFFF-GGGG-HHHH"
EDGE = ("gem_edge", "gem_edge_local")


@pytest.fixture(autouse=True)
def _clean():
    L.clear_attempts()
    with lib.db() as c:
        c.execute("delete from gem.signup_attempts"); c.commit()
    yield
    L.clear_attempts()
    with lib.db() as c:
        c.execute("delete from gem.signup_attempts"); c.commit()


def probe(extra=None):
    import httpx
    return httpx.post(f"{lib.BASE}/functions/v1/probe-headers", headers={"apikey": lib.PUB, **(extra or {})}, timeout=20).json()


# --------------------------------------------------------------- which headers are trustworthy (local gateway = Kong 2.8.1)
def test_header_trust_matrix():
    clean = probe()
    forged = probe({"x-forwarded-for": "1.1.1.1, 2.2.2.2", "x-real-ip": "3.3.3.3", "forwarded": "for=4.4.4.4",
                    "cf-connecting-ip": "5.5.5.5", "true-client-ip": "6.6.6.6", "x-client-ip": "7.7.7.7"})
    peer = clean["x-real-ip"]
    m = {"gateway_peer": peer,
         "x_real_ip_overwritten_by_gateway": forged["x-real-ip"] == peer,
         "xff_last_hop_is_gateway_peer": forged["x-forwarded-for"].split(",")[-1].strip() == peer,
         "xff_first_hops_are_client_controlled": forged["x-forwarded-for"].startswith("1.1.1.1, 2.2.2.2"),
         "forwarded_passes_through_client_value": forged.get("forwarded") == "for=4.4.4.4",
         "cf_connecting_ip_passes_through_client_value": forged.get("cf-connecting-ip") == "5.5.5.5",
         "true_client_ip_passes_through_client_value": forged.get("true-client-ip") == "6.6.6.6"}
    lib.record("header_trust", m)
    assert m["x_real_ip_overwritten_by_gateway"] and m["xff_last_hop_is_gateway_peer"]
    assert m["xff_first_hops_are_client_controlled"]            # => never use the first hop / forwarded / cf-* locally


def test_recovery_origin_key_ignores_every_client_controlled_header():
    d = signup()
    variants = [None,
                {"x-forwarded-for": "9.9.9.9"},
                {"x-forwarded-for": "9.9.9.9, 8.8.8.8, 7.7.7.7"},
                {"x-forwarded-for": ""},
                {"x-real-ip": "6.6.6.6"},
                {"forwarded": "for=5.5.5.5;proto=https", "cf-connecting-ip": "4.4.4.4", "true-client-ip": "3.3.3.3"},
                {"x-forwarded-for": "2001:db8::1", "x-real-ip": "2001:db8::2"}]
    for v in variants:
        assert redeem(d, WRONG, extra=v).status_code in (400, 429)
    keys = {r[0] for r in dbq("select distinct client_key from gem.recovery_attempts")}
    lib.record("recovery_keys_seen_across_forged_header_variants", len(keys))
    assert len(keys) == 1, keys
    assert dbval("select count(*) from gem.recovery_attempts where reason in ('blocked_client')") == len(variants) - 5   # limit held


def test_missing_forwarding_headers_do_not_open_a_bypass():
    # direct call without any proxy header still lands on the gateway-set key (Kong always adds one)
    d = signup()
    codes = [redeem(d, WRONG).status_code for _ in range(7)]
    assert codes[:5] == [400] * 5 and codes[5:] == [429, 429]


# --------------------------------------------------------------- recovery limits at SQL level (distributed / concurrent / per-user / per-account)
def _sql_redeem(c, key, uid, code="0" * 64, new="1" * 64, **kw):
    kws = ", ".join(f"{k} => %({k})s" for k in kw)
    return c.execute(f"select app.redeem_and_link(%(h)s, %(n)s, %(k)s, %(u)s::uuid{', ' + kws if kws else ''})",
                     {"h": code, "n": new, "k": key, "u": uid, **kw}).fetchone()[0]


def test_per_user_limit_binds_even_when_the_origin_changes():
    u = signup()
    with lib.db(*EDGE) as c:
        outs = [_sql_redeem(c, f"ip:distinct-{i}", u["uid"]) for i in range(12)]
        c.commit()
    assert [o["error"] for o in outs[:10]] == ["INVALID_CODE"] * 10
    assert [o["error"] for o in outs[10:]] == ["RATE_LIMITED"] * 2
    assert L.attempts("blocked_uid", f"uid:{u['uid']}") == 2


def _active_hash(account):
    return dbval("select code_hash from gem.recovery_codes where account_id=%s and redeemed_at is null and revoked_at is null", (account,))


def test_global_limit_trips_under_distributed_attempts_and_blocks_legitimate_users_too():
    owner = funded_user()
    issue(owner)
    with lib.db(*EDGE) as c:
        outs = [_sql_redeem(c, f"ip:botnet-{i}", signup()["uid"], p_global_max=30) for i in range(40)]
        # documented DoS trade-off: while the global ceiling is hit, even a valid code from a clean origin is refused...
        legit = _sql_redeem(c, "ip:clean-origin", signup()["uid"], code=_active_hash(owner["uid"]), new=_rh(), p_global_max=30)
        c.commit()
    assert [o["error"] for o in outs[:30]] == ["INVALID_CODE"] * 30 and all(o["error"] == "RATE_LIMITED" for o in outs[30:])
    assert legit["error"] == "RATE_LIMITED" and legit["consumed"] is False
    assert L.code_state(owner["uid"]) == (0, 0, 1)             # ...but it is never consumed by being refused
    lib.record("global_recovery_limit_blocks_valid_redemption_when_tripped", True)


def test_account_daily_cap_limits_how_often_one_account_can_be_pulled_onto_new_devices():
    a = funded_user()
    for i in range(3):
        assert redeem(signup(), issue(a)).status_code == 200
    with lib.db(*EDGE) as c:                                   # cap lowered to 3: a 4th success within 24 h is refused, code intact
        out = _sql_redeem(c, "ip:cap", signup()["uid"], code=_active_hash(a["uid"]), new=_rh(), p_account_daily_max=3)
        c.commit()
    assert out["error"] == "RATE_LIMITED" and out["consumed"] is False
    assert L.code_state(a["uid"])[2] == 1 and L.attempts("account_daily_cap") == 1


def test_concurrent_wrong_guesses_from_one_origin_are_bounded_by_the_limit():
    d = signup()
    out = lib.run_parallel(20, lambda i: redeem(d, WRONG).status_code)
    sts = sorted(v for k, v in out if k == "ok")
    assert sts.count(400) == 5 and sts.count(429) == 15, sts   # serialised per origin: the limit is exact, not approximate


def test_legitimate_users_behind_one_ip_are_not_locked_out_when_the_threshold_is_raised():
    """Key=origin, so one noisy user on CGNAT/school Wi-Fi consumes everyone's budget. Entropy (160 bit) makes a much higher
    ceiling safe: guessing stays infeasible, shared-IP lockout becomes a rare event. The threshold is a parameter, not a code change."""
    owner, owner2 = funded_user(), funded_user()
    issue(owner); issue(owner2)
    with lib.db(*EDGE) as c:
        for i in range(8):                                     # a neighbour's typos from the same origin
            _sql_redeem(c, "ip:shared-cgnat", signup()["uid"], p_max_fail=30)
        ok = _sql_redeem(c, "ip:shared-cgnat", signup()["uid"], code=_active_hash(owner["uid"]), new=_rh(), p_max_fail=30)
        for i in range(6):
            _sql_redeem(c, "ip:shared-default", signup()["uid"])
        denied = _sql_redeem(c, "ip:shared-default", signup()["uid"], code=_active_hash(owner2["uid"]), new=_rh())   # S2 default 5
        c.commit()
    assert ok["ok"] is True and ok["consumed"] is True
    assert denied["error"] == "RATE_LIMITED" and denied["consumed"] is False
    lib.record("shared_ip_default_5_locks_out_owner_but_30_does_not", True)


# --------------------------------------------------------------- independent sign-up gate
def _gate(c, key, **kw):
    kws = ", ".join(f"{k} => %({k})s" for k in kw)
    return c.execute(f"select app.signup_gate(%(k)s{', ' + kws if kws else ''})", {"k": key, **kw}).fetchone()[0]


def test_gate_per_client_limit_retry_after_and_isolation():
    with lib.db(*EDGE) as c:
        a = [_gate(c, "ip:a", p_client_max=3, p_global_max=100) for _ in range(5)]
        b = _gate(c, "ip:b", p_client_max=3, p_global_max=100)
        c.commit()
    assert [x["allowed"] for x in a] == [True, True, True, False, False]
    assert a[3]["reason"] == "client_limit" and 0 < a[3]["retry_after_s"] <= 3600
    assert b["allowed"] is True                                # another origin is unaffected


def test_gate_global_limit_and_window_expiry():
    with lib.db(*EDGE) as c:
        outs = [_gate(c, f"ip:g{i}", p_client_max=5, p_global_max=6) for i in range(8)]
        c.commit()
    assert [o["allowed"] for o in outs] == [True] * 6 + [False] * 2 and outs[6]["reason"] == "global_limit"
    with lib.db() as c:                                        # age the window out: allowed again
        c.execute("update gem.signup_attempts set attempted_at = now() - interval '2 hours'"); c.commit()
    with lib.db(*EDGE) as c:
        assert _gate(c, "ip:g0", p_client_max=5, p_global_max=6)["allowed"] is True
        c.commit()


def test_gate_is_exact_under_concurrency():
    def one(i):
        with lib.db(*EDGE) as c:
            r = _gate(c, "ip:same", p_client_max=10, p_global_max=1000); c.commit(); return r["allowed"]
    out = lib.run_parallel(40, one)
    assert sorted(v for k, v in out if k == "ok").count(True) == 10
    L_ = lambda i: None
    def many(i):
        with lib.db(*EDGE) as c:
            r = _gate(c, f"ip:many{i}", p_client_max=10, p_global_max=25); c.commit(); return r["allowed"]
    with lib.db() as c:
        c.execute("delete from gem.signup_attempts"); c.commit()
    out = lib.run_parallel(40, many)
    assert sum(1 for k, v in out if k == "ok" and v) == 25


def test_register_device_endpoint_enforces_the_gate_and_forged_headers_do_not_bypass():
    def reg(extra=None):
        return fn("register-device", {}, token=None, key=lib.PUB, extra=extra)
    ok = []
    for i in range(10):
        r = reg({"x-forwarded-for": f"10.0.0.{i}"})            # forged: must not rotate the key
        assert r.status_code == 200, r.text
        ok.append(r.json())
    r = reg({"x-forwarded-for": "10.0.0.99", "x-real-ip": "10.0.0.98", "cf-connecting-ip": "10.0.0.97"})
    assert r.status_code == 429 and r.json()["error"] == "SIGNUP_LIMITED" and r.json()["reason"] == "client_limit"
    assert int(r.headers["retry-after"]) == r.json()["retry_after_s"] > 0
    # the created accounts are real, provisioned, and fully usable
    s = ok[0]
    assert dbval("select count(*) from gem.wallets where account_id=%s", (s["user"]["id"],)) == 1
    assert rpc("claim_level_reward", {"p_key": "p|1|3"}, token=s["access_token"]).status_code == 200
    assert fn("recovery", {"action": "issue"}, token=s["access_token"]).status_code == 200
    assert L.claims(s["access_token"])["session_id"]
    assert dbval("select count(*) from auth.users where email like %s and id = any(%s::uuid[])", ("%@device.invalid", [o["user"]["id"] for o in ok])) == 10


def test_register_device_concurrency_admits_exactly_the_limit():
    out = lib.run_parallel(30, lambda i: fn("register-device", {}, token=None, key=lib.PUB).status_code)
    sts = sorted(v for k, v in out if k == "ok")
    assert sts.count(200) == 10 and sts.count(429) == 20, sts
    assert dbval("select count(*) from gem.signup_attempts where allowed") == 10
