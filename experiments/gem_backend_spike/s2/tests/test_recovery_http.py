"""Recovery codes through the real Edge Function with real anonymous Auth users (fresh install = a new anonymous user)."""
import re

import lib
from lib import dbq, dbval, fn, rpc, signup, wallet

CODE_RE = re.compile(r"^([A-Z2-7]{4}-){7}[A-Z2-7]{4}$")


def issue(u):
    r = fn("recovery", {"action": "issue"}, token=u["access"])
    assert r.status_code == 200, r.text
    return r.json()["code"]


def redeem(device, code, extra=None):
    return fn("recovery", {"action": "redeem", "code": code}, token=device["access"], extra=extra)


def funded_user():
    u = signup()
    for i in range(1, 4):
        rpc("claim_level_reward", {"p_key": f"p|{i}|3"}, token=u["access"])
    lib.purchase(u, product="beamshift_gems_100")
    return u


def test_code_format_and_entropy(user, clean_recovery_attempts):
    codes = {issue(signup()) for _ in range(30)}
    assert len(codes) == 30 and all(CODE_RE.match(c) for c in codes)


def test_issue_requires_auth():
    assert fn("recovery", {"action": "issue"}, token=None).status_code == 401
    assert fn("recovery", {"action": "redeem", "code": "AAAA"}, token=None).status_code == 401


def test_only_peppered_hash_is_stored(clean_recovery_attempts):
    u = signup()
    code = issue(u)
    raw = code.replace("-", "")
    rows = dbq("select code_hash from gem.recovery_codes where account_id=%s", (u["uid"],))
    assert len(rows) == 1 and re.fullmatch(r"[0-9a-f]{64}", rows[0][0])
    assert raw not in rows[0][0] and raw not in str(dbq("select t::text from gem.recovery_codes t where account_id=%s", (u["uid"],)))


def test_reinstall_flow_restores_balance_and_rotates_code(clean_recovery_attempts):
    old_device = funded_user()
    before = wallet(old_device)
    code = issue(old_device)
    new_device = signup()                                    # reinstall: brand-new anonymous user
    assert wallet(new_device)["balance"] == 0
    r = redeem(new_device, code)
    assert r.status_code == 200 and r.json()["ok"] is True and CODE_RE.match(r.json()["new_code"])
    assert wallet(new_device) == before                      # same account, same gems
    assert dbval("select count(*) from gem.account_links where auth_uid=%s", (new_device["uid"],)) == 1
    # the used code is dead; the new one works exactly once more
    assert redeem(signup(), code).status_code == 400
    third = signup()
    assert redeem(third, r.json()["new_code"]).status_code == 200
    assert wallet(third) == before


def test_linked_device_spends_hit_the_shared_wallet(clean_recovery_attempts):
    a = funded_user()
    b = signup()
    assert redeem(b, issue(a)).status_code == 200
    assert rpc("spend_gems", {"p_key": "x", "p_reason": "hint"}, token=b["access"]).status_code == 200
    assert wallet(a)["balance"] == wallet(b)["balance"] == 130 - 20
    assert lib.violations() == []


def test_purchase_after_recovery_credits_recovered_account(clean_recovery_attempts):
    a = funded_user()
    b = signup()
    redeem(b, issue(a))
    rc = lib.make_receipt(lib.account_of(b))                 # binding derives from the RESOLVED account
    r = fn("fulfill-purchase", {"receipt": rc["receipt"]}, token=b["access"])
    assert r.status_code == 200
    assert wallet(a)["purchased"] == 100 + 300


def test_wrong_and_malformed_codes_return_uniform_error(clean_recovery_attempts):
    d = signup()
    bodies = []
    for c in ("AAAA-AAAA", "", "x" * 500, "ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ", "'; select 1;--"):
        r = redeem(d, c)
        assert r.status_code == 400
        bodies.append(r.json())
    assert all(b == {"ok": False, "error": "INVALID_CODE", "consumed": False} for b in bodies)   # S2.1: body carries consumed=false


def test_online_guessing_is_rate_limited_per_origin(clean_recovery_attempts):
    a = funded_user()
    code = issue(a)
    d = signup()
    st = [redeem(d, "AAAA-BBBB-CCCC-DDDD-EEEE-FFFF-GGGG-HHHH").status_code for _ in range(7)]
    assert st[:5] == [400] * 5 and st[5:] == [429, 429]
    # DoS trade-off (documented): the legitimate owner behind the same origin is locked out too.
    assert redeem(signup(), code).status_code == 429
    lib.record("recovery_rate_limit_blocks_legitimate_user_behind_same_ip", True)


def test_forwarded_header_spoofing_outcome_is_recorded(clean_recovery_attempts):
    """The per-origin key uses X-Forwarded-For as the platform sets it. Does a CLIENT-supplied header rotate the key?"""
    d = signup()
    codes = []
    for i in range(12):
        codes.append(redeem(d, "AAAA-BBBB-CCCC-DDDD-EEEE-FFFF-GGGG-HHHH", extra={"x-forwarded-for": f"10.9.8.{i}"}).status_code)
    spoofable = codes.count(400) > 5
    lib.record("recovery_rate_limit_bypassable_by_client_x_forwarded_for", spoofable)
    assert codes[0] == 400
    assert not spoofable, codes     # regression: the key must come from the gateway-appended hop (stack-specific, hosted UNVERIFIED)


def test_concurrent_redeem_of_one_code_has_one_winner(clean_recovery_attempts):
    a = funded_user()
    code = issue(a)
    devices = [signup() for _ in range(8)]
    out = lib.run_parallel(8, lambda i: redeem(devices[i], code))
    st = sorted(v.status_code for k, v in out if k == "ok")
    assert st.count(200) == 1 and all(s in (400, 429) for s in st if s != 200), st
    linked = dbval("select count(*) from gem.account_links where auth_uid = any(%s::uuid[])", ([d["uid"] for d in devices],))
    assert linked == 1


def test_redeem_refuses_to_orphan_a_device_with_gems(clean_recovery_attempts):
    a = funded_user()
    code = issue(a)
    b = signup()
    rpc("claim_level_reward", {"p_key": "p|9|1"}, token=b["access"])   # b earns gems before redeeming
    b_before = wallet(b)
    r = redeem(b, code)
    assert r.status_code == 409 and r.json()["error"] == "ACCOUNT_NOT_EMPTY"
    assert r.json()["consumed"] is False                     # S2.1 (F6 fixed): the eligibility check runs BEFORE the code is consumed
    assert wallet(b) == b_before
    lib.record("redeem_on_nonempty_device_consumes_code", False)
    assert redeem(signup(), code).status_code == 200         # the very same code still recovers on an empty device


def test_one_active_code_per_account(clean_recovery_attempts):
    a = signup()
    c1, c2 = issue(a), issue(a)
    assert dbval("select count(*) from gem.recovery_codes where account_id=%s and redeemed_at is null and revoked_at is null", (a["uid"],)) == 1
    assert redeem(signup(), c1).status_code == 400
    assert redeem(signup(), c2).status_code == 200


def test_link_is_visible_only_to_service_side(clean_recovery_attempts):
    a = funded_user()
    b = signup()
    redeem(b, issue(a))
    import json
    with lib.db() as c:
        c.execute("set role authenticated")
        c.execute("select set_config('request.jwt.claims', %s, true)", (json.dumps({"sub": b["uid"], "role": "authenticated"}),))
        try:
            c.execute("select * from gem.account_links")
            assert False, "authenticated must not read links"
        except Exception as e:
            assert "permission denied" in str(e).lower()
