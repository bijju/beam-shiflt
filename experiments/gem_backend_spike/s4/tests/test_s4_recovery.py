"""S4 recovery: two SEPARATE flows (lost-device / add-device), atomicity, revocation, takeover resistance. LOCAL proof only."""
import re
import threading
import time

import lib4 as lib
from lib4 import code_state, dbq, dbval, fn, issue, make_user, purchase, redeem, rpc, wallet

DEAD = (401, 403)


def funded(units=1):
    u = make_user()
    for i in range(units):
        assert rpc("claim_level_reward", {"p_key": f"p|{i + 1}|3"}, token=u["access"]).status_code == 200
    assert purchase(u, product="beamshift_gems_100")[0].status_code == 200
    return u


def alive(u):
    return rpc("get_wallet", token=u["access"]).status_code == 200


def revoked(u):
    r = rpc("get_wallet", token=u["access"])
    return r.status_code in DEAD and "DEVICE_REVOKED" in r.text


# ============================ LOST DEVICE ============================
def test_lost_device_code_is_pre_issued_hashed_and_long_lived(clean_limits):
    a = make_user()
    code = issue(a)
    assert re.fullmatch(r"([A-Z2-7]{4}-){7}[A-Z2-7]{4}", code)
    rows = dbq("select purpose, code_hash, expires_at - now(), allow_keep_sessions from gem.recovery_codes where account_id=%s", (a["uid"],))
    assert len(rows) == 1 and rows[0][0] == "lost_device" and rows[0][1] != code and re.fullmatch("[0-9a-f]{64}", rows[0][1])
    assert 364 * 86400 < rows[0][2].total_seconds() <= 365 * 86400 and rows[0][3] is False
    assert dbval("select count(*) from gem.recovery_codes where code_hash like %s", ("%" + code.replace("-", "")[:8] + "%",)) == 0
    code2 = issue(a)                                                    # re-issue rotates: exactly one active
    assert code_state(a["uid"], "lost_device") == (0, 1, 1) and code2 != code
    assert redeem(make_user(), code).status_code == 400                # the superseded code is dead


def test_lost_device_redeem_requires_explicit_acknowledgement_and_burns_nothing(clean_limits):
    a, b = funded(), make_user()
    code = issue(a)
    r = fn("recovery", {"action": "redeem_lost_device", "code": code}, token=b["access"])
    assert r.status_code == 400 and r.json() == {"ok": False, "error": "ACK_REQUIRED", "consumed": False}
    assert code_state(a["uid"]) == (0, 0, 1) and dbval("select count(*) from gem.account_links") >= 0
    assert dbval("select count(*) from gem.recovery_attempts") == 0, "a missing acknowledgement is a UI error, not an attack signal"


def test_lost_device_happy_path_preserves_wallet_and_history_and_revokes_the_old_device_by_default(clean_limits):
    a = funded(2)
    w0, hist0 = wallet(a), dbval("select count(*) from gem.wallet_ledger where account_id=%s", (a["uid"],))
    b, code = make_user(), issue(a)
    r = redeem(b, code)
    assert r.status_code == 200 and re.fullmatch(r"([A-Z2-7]{4}-){7}[A-Z2-7]{4}", r.json()["new_code"])
    assert wallet(b) == w0, "wallet ownership and balances preserved"
    assert dbval("select count(*) from gem.wallet_ledger where account_id=%s", (a["uid"],)) == hist0
    assert revoked(a), "the lost device is signed out of every wallet operation"
    for name, st in {"spend": rpc("spend_gems", {"p_key": "x1", "p_reason": "hint"}, token=a["access"]).status_code,
                     "claim": rpc("claim_level_reward", {"p_key": "p|50|3"}, token=a["access"]).status_code,
                     "issue": fn("recovery", {"action": "issue_lost_device"}, token=a["access"]).status_code,
                     "purchase": purchase(a)[0].status_code}.items():
        assert st in DEAD, (name, st)
    assert rpc("spend_gems", {"p_key": "b1", "p_reason": "hint"}, token=b["access"]).status_code == 200
    assert code_state(a["uid"], "lost_device") == (1, 0, 1), "consumed, and rotated to exactly one new active code"
    assert redeem(make_user(), code).status_code == 400, "single use"
    assert lib.violations() == []
    # the rotated code works for the next loss
    c = make_user()
    assert redeem(c, r.json()["new_code"]).status_code == 200 and revoked(b)


def test_lost_device_can_keep_other_sessions_only_when_the_redeemer_explicitly_says_so(clean_limits):
    a, b = funded(), make_user()
    assert redeem(b, issue(a), keep_other_sessions=True).status_code == 200
    assert alive(a) and alive(b) and wallet(a) == wallet(b)


def test_lost_device_redemption_retires_pending_add_device_codes(clean_limits):
    a = funded()
    add_code, lost_code = issue(a, "issue_add_device"), issue(a)
    assert redeem(make_user(), lost_code).status_code == 200
    assert redeem(make_user(), add_code, "redeem_add_device").status_code == 400, "a code the lost device could have issued is dead"


def test_codes_are_bound_to_their_flow(clean_limits):
    a = funded()
    lost, add = issue(a), issue(a, "issue_add_device")
    d = make_user()
    r1 = redeem(d, add)                                     # add code at the lost-device endpoint
    r2 = redeem(d, lost, "redeem_add_device")               # lost code at the add-device endpoint
    assert r1.status_code == 400 and r2.status_code == 400 and r1.json()["error"] == r2.json()["error"] == "INVALID_CODE"
    assert code_state(a["uid"]) == (0, 0, 2) and lib.dbval("select count(*) from gem.account_links where account_id=%s", (a["uid"],)) == 0


def test_duplicate_redemption_and_replay_by_another_device(clean_limits):
    a, b, c = funded(), make_user(), make_user()
    code = issue(a)
    assert redeem(b, code).status_code == 200
    r = redeem(c, code)
    assert r.status_code == 400 and r.json()["consumed"] is False
    assert dbval("select count(*) from gem.account_links where account_id=%s", (a["uid"],)) == 1
    again = redeem(b, code)
    assert again.status_code == 400                         # even the winner cannot replay


def test_concurrent_redemption_has_exactly_one_winner(clean_limits):
    a = funded()
    code = issue(a)
    devs = [make_user() for _ in range(8)]
    lib.reset_limits()
    out = lib.run_parallel(8, lambda i: redeem(devs[i], code).status_code)
    sts = sorted(v for k, v in out if k == "ok")
    lib.record("recovery_8way_concurrent", sts)
    assert sts.count(200) == 1 and all(s in (400, 429) for s in sts if s != 200), sts
    assert dbval("select count(*) from gem.account_links where account_id=%s", (a["uid"],)) == 1
    assert code_state(a["uid"], "lost_device")[0] == 1 and code_state(a["uid"], "lost_device")[2] == 1
    assert lib.violations() == []


def test_failed_eligibility_never_consumes_the_code(clean_limits):
    a = funded()
    code = issue(a)
    busy = funded()                                         # destination with its own funds / ledger
    r = redeem(busy, code)
    assert r.status_code == 409 and r.json() == {"ok": False, "error": "ACCOUNT_NOT_EMPTY", "consumed": False}
    own = make_user()
    issue(own)
    assert redeem(a, code).status_code == 409 and redeem(a, code).json()["error"] == "ALREADY_LINKED"   # own account
    assert code_state(a["uid"], "lost_device") == (0, 0, 1)
    assert wallet(busy)["purchased"] == 100 and wallet(a)["purchased"] == 100, "no wallet merging"
    lib.reset_limits()
    fresh = make_user()
    assert redeem(fresh, code).status_code == 200, "the same code still works for a legitimate fresh device"


def test_already_linked_to_another_account_is_refused(clean_limits):
    a, other = funded(), funded()
    x = make_user()
    assert redeem(x, issue(other)).status_code == 200      # x is now linked to `other`
    r = redeem(x, issue(a))
    assert r.status_code == 409 and r.json()["error"] == "AUTH_USER_ALREADY_LINKED"
    assert code_state(a["uid"], "lost_device") == (0, 0, 1)


def test_a_revoked_device_is_never_re_linkable_by_a_code_alone(clean_limits):
    a, b = funded(), make_user()
    old_code = issue(a)
    assert redeem(b, old_code).status_code == 200            # a is revoked
    lib.reset_limits()
    # an attacker who finds a's session tries to attach it to a different account using a fresh code of that account
    victim = funded()
    r = redeem(a, issue(victim))
    assert r.status_code == 401, "the edge refuses a revoked device before any recovery logic"
    with lib.edge_db() as c:                                  # and the database refuses it too, even if the edge were bypassed
        res = c.execute("select app.redeem_add_device(%s, %s, %s::uuid, false)", ("0" * 64, "o1:" + "0" * 64, a["uid"])).fetchone()[0]
        c.commit()
    assert res["ok"] is False
    assert code_state(victim["uid"], "lost_device") == (0, 0, 1)


# ---------- atomicity / interruption ----------
def _state_snapshot(acct):
    return (code_state(acct), dbval("select count(*) from gem.account_links"), dbval("select count(*) from gem.revoked_auth_users"))


def test_rotation_failure_rolls_back_everything(clean_limits):
    a, b = funded(), make_user()
    code = issue(a)
    snap = _state_snapshot(a["uid"])
    with lib.fault("rot", "gem.recovery_codes", when="before insert"):
        r = redeem(b, code)
    assert r.status_code == 500 and r.json() == {"ok": False, "error": "RECOVERY_FAILED", "consumed": False}
    assert _state_snapshot(a["uid"]) == snap and alive(a)
    lib.reset_limits()
    assert redeem(b, code).status_code == 200, "the code survived the failed attempt"


def test_link_failure_rolls_back_consumption_and_revocation(clean_limits):
    a, b = funded(), make_user()
    code = issue(a)
    snap = _state_snapshot(a["uid"])
    with lib.fault("lnk", "gem.account_links", when="before insert"):
        r = redeem(b, code)
    assert r.status_code == 500 and _state_snapshot(a["uid"]) == snap and alive(a)
    lib.reset_limits()
    assert redeem(b, code).status_code == 200


def test_revocation_failure_rolls_back_the_whole_redemption(clean_limits):
    a, b = funded(), make_user()
    code = issue(a)
    snap = _state_snapshot(a["uid"])
    with lib.fault("rev", "gem.revoked_auth_users", when="before insert"):
        r = redeem(b, code)
    assert r.status_code == 500 and _state_snapshot(a["uid"]) == snap and alive(a)
    assert dbval("select count(*) from gem.account_links where account_id=%s", (a["uid"],)) == 0


def test_interrupted_recovery_backend_killed_mid_transaction_leaves_no_partial_state(clean_limits):
    a, b = funded(), make_user()
    code = issue(a)
    snap = _state_snapshot(a["uid"])
    res = {}
    with lib.fault("slow", "gem.recovery_codes", when="before insert", sleep=4):
        t = threading.Thread(target=lambda: res.setdefault("r", redeem(b, code)))
        t.start()
        time.sleep(1.5)
        killed = dbval("select count(pg_terminate_backend(pid)) from pg_stat_activity where usename='gem_edge' and pid<>pg_backend_pid()")
        t.join(40)
    lib.record("interrupted_recovery_backends_killed", killed)
    assert killed >= 1 and res["r"].status_code in (500, 503)
    assert _state_snapshot(a["uid"]) == snap and alive(a)
    lib.reset_limits()
    assert redeem(b, code).status_code == 200


# ---------- takeover attempts ----------
def test_attacker_cannot_take_a_wallet_with_guesses_spoofed_fields_or_expired_codes(clean_limits):
    victim, attacker = funded(), funded()
    wv = wallet(victim)
    for guess in (victim["uid"], str(lib.account_of(victim)), "AAAA-AAAA-AAAA-AAAA-AAAA-AAAA-AAAA-AAAA", "", "x" * 40):
        r = redeem(attacker, guess, account_id=victim["uid"], target="victim")
        assert r.status_code in (400, 429) and r.json().get("consumed") is False, (guess, r.text)
        if r.status_code == 429:
            break
    assert wallet(victim) == wv and alive(victim) and dbval("select count(*) from gem.account_links") >= 0
    lib.reset_limits()
    add = issue(victim, "issue_add_device")
    lib.dbx("update gem.recovery_codes set expires_at = now() - interval '1 second' where account_id=%s and purpose='add_device'", (victim["uid"],))
    assert redeem(make_user(), add, "redeem_add_device").status_code == 400
    # a real code in the attacker's hands is useless while the attacker owns a funded wallet (no merging)
    lib.reset_limits()
    stolen = issue(victim)
    r = redeem(attacker, stolen)
    assert r.status_code == 409 and r.json()["error"] == "ACCOUNT_NOT_EMPTY"
    assert wallet(attacker)["purchased"] == 100 and wallet(victim)["purchased"] == 100 and alive(victim)


# ============================ ADD DEVICE ============================
def test_add_device_code_is_short_lived_and_the_client_cannot_choose_the_lifetime(clean_limits):
    a = funded()
    r = fn("recovery", {"action": "issue_add_device", "ttl_s": 999999, "expires_in_s": 999999, "purpose": "lost_device"}, token=a["access"])
    assert r.status_code == 200 and r.json()["purpose"] == "add_device" and r.json()["expires_in_s"] == 900
    ttl = dbval("select extract(epoch from expires_at - now()) from gem.recovery_codes where account_id=%s and purpose='add_device'", (a["uid"],))
    assert 800 < ttl <= 900
    first = r.json()["code"]
    second = issue(a, "issue_add_device")
    assert redeem(make_user(), first, "redeem_add_device").status_code == 400, "re-issue supersedes"
    assert second


def test_add_device_default_is_a_transfer_and_revokes_others(clean_limits):
    a, b = funded(), make_user()
    w0 = wallet(a)
    r = redeem(b, issue(a, "issue_add_device"), "redeem_add_device")
    assert r.status_code == 200 and r.json() == {"ok": True}
    assert wallet(b) == w0 and revoked(a)


def test_add_device_keeps_sessions_only_with_consent_from_the_authorised_device_AND_the_redeemers_request(clean_limits):
    a = funded()
    # consent given at issue time, redeemer asks to keep -> both devices live
    b = make_user()
    assert redeem(b, issue(a, "issue_add_device", keep_other_sessions=True), "redeem_add_device", keep_other_sessions=True).status_code == 200
    assert alive(a) and alive(b) and wallet(a) == wallet(b)
    assert rpc("spend_gems", {"p_key": "s1", "p_reason": "hint"}, token=b["access"]).status_code == 200
    assert wallet(a) == wallet(b), "one shared wallet"
    lib.reset_limits()
    # NO consent at issue time but the redeemer asks to keep -> refused, code not burned
    c = make_user()
    code = issue(a, "issue_add_device")
    r = redeem(c, code, "redeem_add_device", keep_other_sessions=True)
    assert r.status_code == 409 and r.json() == {"ok": False, "error": "CONSENT_REQUIRED", "consumed": False}
    assert code_state(a["uid"], "add_device")[2] == 1
    # consent present but the redeemer does not ask -> still a transfer
    lib.reset_limits()
    d = make_user()
    assert redeem(d, issue(a, "issue_add_device", keep_other_sessions=True), "redeem_add_device").status_code == 200
    assert revoked(a) and revoked(b), "transfer: every earlier device is signed out"


def test_add_device_never_merges_wallets_and_does_not_touch_the_lost_device_code(clean_limits):
    a, busy = funded(), funded()
    lost = issue(a)
    add = issue(a, "issue_add_device")
    r = redeem(busy, add, "redeem_add_device")
    assert r.status_code == 409 and r.json()["error"] == "ACCOUNT_NOT_EMPTY"
    assert code_state(a["uid"], "add_device") == (0, 0, 1) and code_state(a["uid"], "lost_device") == (0, 0, 1)
    lib.reset_limits()
    assert redeem(make_user(), add, "redeem_add_device").status_code == 200
    assert code_state(a["uid"], "lost_device") == (0, 0, 1), "redeeming an add_device code leaves the lost_device code valid"
    assert lost


def test_a_revoked_device_cannot_issue_either_kind_of_code(clean_limits):
    a, b = funded(), make_user()
    assert redeem(b, issue(a)).status_code == 200
    for action in ("issue_lost_device", "issue_add_device"):
        assert fn("recovery", {"action": action}, token=a["access"]).status_code in DEAD
    with lib.edge_db() as c:                                  # even by calling the DB function with the right ids
        try:
            c.execute("select app.issue_recovery_code(%s::uuid,%s::uuid,'lost_device',%s,null,false)", (a["uid"], a["uid"], "0" * 64))
            raise AssertionError("revoked device issued a code")
        except AssertionError:
            raise
        except Exception as e:
            assert "DEVICE_REVOKED" in str(e)


def test_issue_function_enforces_ttl_ranges_and_consent_applicability(clean_limits):
    a = make_user()
    with lib.edge_db() as c:
        for args, msg in ((("lost_device", "1" * 64, 60, False), "INVALID_TTL"), (("add_device", "2" * 64, 7200, False), "INVALID_TTL"),
                          (("add_device", "3" * 64, 120, True), None), (("lost_device", "4" * 64, 40 * 86400, True), "CONSENT_NOT_APPLICABLE"),
                          (("bogus", "5" * 64, None, False), "INVALID_PURPOSE")):
            try:
                c.execute("select app.issue_recovery_code(%s::uuid,%s::uuid,%s,%s,%s,%s)", (a["uid"], a["uid"], args[0], args[1], args[2], args[3]))
                assert msg is None, args
            except AssertionError:
                raise
            except Exception as e:
                assert msg and msg in str(e), (args, e)
            c.rollback()
