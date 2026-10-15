"""M2C-S2.1: atomic recovery-code redemption. Real stack, synthetic users. Failed eligibility NEVER burns a code."""
import pytest

import lib
import lib21 as L
from lib import dbq, dbval, fn, rpc, signup, wallet
from test_recovery_http import issue, redeem, funded_user

pytestmark = pytest.mark.usefixtures("clean_recovery_attempts")


def _row(code_account):
    return L.code_state(code_account)


def test_eligible_empty_account_recovers_atomically():
    a = funded_user()
    code = issue(a)
    b = signup()
    r = redeem(b, code)
    assert r.status_code == 200 and r.json()["ok"]
    assert wallet(b) == wallet(a)
    assert L.code_state(a["uid"]) == (1, 0, 1)                 # old consumed, exactly one fresh active code
    assert dbval("select account_id from gem.account_links where auth_uid=%s", (b["uid"],)) == a["uid"] or \
        str(dbval("select account_id from gem.account_links where auth_uid=%s", (b["uid"],))) == a["uid"]
    assert L.attempts("ok") == 1


def test_destination_with_gems_is_rejected_and_code_survives():
    a = funded_user()
    code = issue(a)
    b = signup()
    rpc("claim_level_reward", {"p_key": "p|9|1"}, token=b["access"])
    before = wallet(b)
    r = redeem(b, code)
    assert r.status_code == 409 and r.json() == {"ok": False, "error": "ACCOUNT_NOT_EMPTY", "consumed": False}
    assert wallet(b) == before
    assert L.code_state(a["uid"]) == (0, 0, 1)                 # NOT consumed, NOT rotated
    assert L.links_for(a["uid"]) == 0
    c = signup()                                               # the very same code still works on an empty device
    assert redeem(c, code).status_code == 200
    assert wallet(c) == wallet(a)


def test_destination_with_spent_history_is_still_ineligible():
    a = funded_user()
    code = issue(a)
    b = signup()
    for k in ("p|1|3", "p|2|3"):
        rpc("claim_level_reward", {"p_key": k}, token=b["access"])      # +20
    assert rpc("spend_gems", {"p_key": "s1", "p_reason": "hint"}, token=b["access"]).status_code == 200   # -20
    assert wallet(b)["balance"] == 0                                   # empty balance, but real ledger history
    r = redeem(b, code)
    assert r.status_code == 409 and r.json()["error"] == "ACCOUNT_NOT_EMPTY" and r.json()["consumed"] is False
    assert L.code_state(a["uid"]) == (0, 0, 1)


def test_destination_with_a_purchase_is_ineligible():
    a = funded_user()
    code = issue(a)
    b = signup()
    r, _ = lib.purchase(b)
    assert r.status_code == 200
    r = redeem(b, code)
    assert r.status_code == 409 and r.json()["error"] == "ACCOUNT_NOT_EMPTY"
    assert L.code_state(a["uid"]) == (0, 0, 1) and wallet(b)["purchased"] == 300


def test_destination_that_is_a_recovery_target_for_other_devices_is_ineligible():
    a = signup()                                               # empty, so only the shared-device rule can reject it
    code_a = issue(a)
    b = signup()
    assert redeem(b, code_a).status_code == 200                # b now shares a's (empty) wallet
    other = funded_user()
    code_o = issue(other)
    r = redeem(a, code_o)                                      # a is the root others point at: moving it would strand b
    assert r.status_code == 409 and r.json() == {"ok": False, "error": "ACCOUNT_NOT_EMPTY", "consumed": False}
    assert L.code_state(other["uid"]) == (0, 0, 1)


def test_invalid_malformed_and_unknown_codes_leave_everything_alone():
    a = funded_user()
    code = issue(a)
    d = signup()
    for bad in ("AAAA-BBBB-CCCC-DDDD-EEEE-FFFF-GGGG-HHHH", "short", ""):
        r = redeem(d, bad)
        assert r.status_code == 400 and r.json() == {"ok": False, "error": "INVALID_CODE", "consumed": False}
    assert L.code_state(a["uid"]) == (0, 0, 1) and L.links_for(a["uid"]) == 0


def test_expired_code_is_refused_without_side_effects_and_uniform():
    a = funded_user()
    code = issue(a)
    with lib.db() as c:
        c.execute("update gem.recovery_codes set expires_at = now() - interval '1 minute' where account_id=%s and redeemed_at is null", (a["uid"],))
        c.commit()
    d = signup()
    r = redeem(d, code)
    assert r.status_code == 400 and r.json() == {"ok": False, "error": "INVALID_CODE", "consumed": False}   # indistinguishable from unknown
    assert L.attempts("expired") == 1 and L.links_for(a["uid"]) == 0
    with lib.db() as c:
        c.execute("update gem.recovery_codes set expires_at = now() + interval '1 day' where account_id=%s and redeemed_at is null", (a["uid"],))
        c.commit()
    assert redeem(d, code).status_code == 200                  # expiry did not burn it


def test_replay_of_a_redeemed_code_fails_and_changes_nothing():
    a = funded_user()
    code = issue(a)
    b, c = signup(), signup()
    first = redeem(b, code)
    assert first.status_code == 200
    r = redeem(c, code)
    assert r.status_code == 400 and L.attempts("replay") == 1
    assert L.links_for(a["uid"]) == 1 and wallet(c)["balance"] == 0
    assert redeem(c, first.json()["new_code"]).status_code == 200      # only the rotated code works, once


def test_same_code_from_many_devices_concurrently_has_one_winner():
    for _ in range(3):
        L.clear_attempts()                                     # all local traffic shares one origin; failures count toward its limit
        a = funded_user()
        code = issue(a)
        devs = [signup() for _ in range(8)]
        out = lib.run_parallel(8, lambda i: redeem(devs[i], code))
        st = sorted(v.status_code for k, v in out if k == "ok")
        assert st.count(200) == 1 and all(s in (400, 429) for s in st if s != 200), st
        assert L.links_for(a["uid"]) == 1 and L.code_state(a["uid"]) == (1, 0, 1)
        assert lib.violations() == []


def test_same_code_twice_from_the_same_device_concurrently():
    a = funded_user()
    code = issue(a)
    b = signup()
    out = lib.run_parallel(4, lambda i: redeem(b, code))
    st = sorted(v.status_code for k, v in out if k == "ok")
    assert st.count(200) == 1 and L.links_for(a["uid"]) == 1, st


def test_two_different_codes_onto_one_device_concurrently_link_once_and_never_burn_the_loser():
    a, o = funded_user(), funded_user()
    ca, co = issue(a), issue(o)
    b = signup()
    out = lib.run_parallel(2, lambda i: redeem(b, (ca, co)[i]))
    sts = sorted(v.status_code for k, v in out if k == "ok")
    assert sts[0] == 200 and sts[1] == 409, sts
    assert dbval("select count(*) from gem.account_links where auth_uid=%s", (b["uid"],)) == 1
    loser_code, loser = (co, o) if L.links_for(a["uid"]) == 1 else (ca, a)
    assert L.code_state(loser["uid"]) == (0, 0, 1)             # loser's code intact
    assert redeem(signup(), loser_code).status_code == 200


def test_crossing_redemptions_do_not_deadlock_or_create_cycles():
    for _ in range(8):
        L.clear_attempts()
        a, b = signup(), signup()
        ca, cb = issue(a), issue(b)                            # both wallets empty and eligible
        out = lib.run_parallel(2, lambda i: redeem((a, b)[i], (cb, ca)[i]))
        assert all(k == "ok" for k, _ in out)
        st = sorted(v.status_code for _, v in out)
        assert 500 not in st and st.count(200) >= 1, st
        n = dbval("select count(*) from gem.account_links where auth_uid in (%s,%s)", (a["uid"], b["uid"]))
        assert n == 1                                          # never both directions
        assert lib.violations() == []


def test_issue_and_redeem_racing_on_one_account_do_not_deadlock():
    a = funded_user()
    code = issue(a)
    devs = [signup() for _ in range(6)]

    def work(i):
        return issue(a) if i % 2 else redeem(devs[i], code).status_code
    out = lib.run_parallel(6, work)
    assert all(k == "ok" for k, _ in out), out
    assert dbval("select count(*) from gem.recovery_codes where account_id=%s and redeemed_at is null and revoked_at is null", (a["uid"],)) == 1


# ---------------- failure injection: every failure rolls EVERYTHING back ----------------
def _assert_untouched(a, b, code):
    assert L.code_state(a["uid"]) == (0, 0, 1), "code must be neither consumed nor rotated"
    assert L.links_for(a["uid"]) == 0 and dbval("select count(*) from gem.account_links where auth_uid=%s", (b["uid"],)) == 0
    assert dbval("select count(*) from gem.recovery_attempts where reason='ok'") == 0


def test_account_link_failure_rolls_back_consume_and_rotation():
    a = funded_user()
    code = issue(a)
    b = signup()
    with L.fault("link", "gem.account_links"):
        r = redeem(b, code)
    assert r.status_code == 500 and r.json() == {"ok": False, "error": "RECOVERY_FAILED", "consumed": False}
    _assert_untouched(a, b, code)
    assert redeem(b, code).status_code == 200                  # the SAME code works once the fault is gone
    assert lib.violations() == []


def test_rotation_failure_rolls_back_consume_and_link():
    a = funded_user()
    code = issue(a)
    b = signup()
    with L.fault("rotate", "gem.recovery_codes"):
        r = redeem(b, code)
    assert r.status_code == 500 and r.json()["consumed"] is False
    _assert_untouched(a, b, code)
    assert redeem(b, code).status_code == 200


def test_backend_killed_mid_transaction_leaves_no_partial_state():
    import threading
    import time
    a = funded_user()
    code = issue(a)
    b = signup()
    res = {}
    with L.fault("slow", "gem.account_links", sleep=4):
        t = threading.Thread(target=lambda: res.setdefault("r", redeem(b, code)))
        t.start()
        killed = 0
        for _ in range(40):
            time.sleep(0.25)
            killed = dbval("""select count(*) from (select pg_terminate_backend(pid) from pg_stat_activity
                              where state='active' and query ilike '%%redeem_and_link%%' and pid <> pg_backend_pid()) k""")
            if killed:
                break
        t.join(30)
    assert killed >= 1, "never caught the redeem transaction in flight"
    assert res["r"].status_code >= 500
    _assert_untouched(a, b, code)
    assert redeem(b, code).status_code == 200


def test_recovery_survives_a_database_restart_and_replay_stays_dead():
    a = funded_user()
    b = signup()
    first = redeem(b, issue(a))
    assert first.status_code == 200
    old_code = issue(a)                                        # a second code, then consume it via c
    c = signup()
    assert redeem(c, old_code).status_code == 200
    L.docker("restart", L.DB_CONTAINER)
    L.wait_stack()
    d = signup()
    assert redeem(d, old_code).status_code == 400              # consumed code stays dead across restart
    assert wallet(b) == wallet(a) == wallet(c)
    assert L.links_for(a["uid"]) == 2
    assert redeem(d, first.json()["new_code"]).status_code == 400   # superseded by the later rotation/issue (one active code)
    assert lib.violations() == []


# ---------------- takeover attempts ----------------
def test_takeover_attempts_cannot_link_to_a_victim_account():
    victim = funded_user()
    attacker = signup()
    # (a) guessing with the victim's identifiers instead of a code
    for guess in (victim["uid"], victim["uid"].replace("-", ""), str(lib.account_of(victim))):
        assert redeem(attacker, guess).status_code == 400
    # (b) body fields naming another user/account are ignored; the link can only ever attach the VERIFIED caller
    own = issue(signup())
    r = fn("recovery", {"action": "redeem", "code": own, "uid": victim["uid"], "account_id": victim["uid"], "p_uid": victim["uid"]},
           token=attacker["access"])
    assert r.status_code == 200
    assert dbval("select count(*) from gem.account_links where auth_uid=%s", (victim["uid"],)) == 0
    assert dbval("select count(*) from gem.account_links where auth_uid=%s", (attacker["uid"],)) == 1
    # (c) a linked caller cannot be re-pointed with another valid code
    other = issue(funded_user())
    r = redeem(attacker, other)
    assert r.status_code == 409 and r.json() == {"ok": False, "error": "AUTH_USER_ALREADY_LINKED", "consumed": False}
    # (d) the victim's wallet and codes are untouched
    assert wallet(victim)["balance"] == 130 and L.links_for(victim["uid"]) == 0


def test_privileged_functions_are_not_reachable_by_clients():
    u = signup()
    for name, body in (("redeem_and_link", {"p_hash": "0" * 64, "p_new_hash": "1" * 64, "p_client_key": "x", "p_uid": u["uid"]}),
                       ("signup_gate", {"p_client_key": "x"}), ("assert_session_valid", {}), ("link_auth_user", {})):
        for profile in ("api", "public", "app"):
            r = rpc(name, body, token=u["access"], profile=profile)
            assert r.status_code in (400, 401, 403, 404, 406), (name, profile, r.status_code)
            assert r.status_code != 200
    import json
    with lib.db() as c:
        c.execute("set role authenticated")
        c.execute("select set_config('request.jwt.claims', %s, true)", (json.dumps({"sub": u["uid"], "role": "authenticated"}),))
        with pytest.raises(Exception) as e:
            c.execute("select app.redeem_and_link(%s, %s, 'x', %s)", ("0" * 64, "1" * 64, u["uid"]))
        assert "permission denied" in str(e.value).lower()


def test_links_cannot_be_modified_by_any_role():
    a = funded_user()
    b = signup()
    assert redeem(b, issue(a)).status_code == 200
    for who, user_, pw in (("gem_edge", "gem_edge", "gem_edge_local"), ("spike_service", "spike_service", "spike_service_local"),
                           ("spike_client", "spike_client", "spike_client_local")):
        with lib.db(user_, pw) as c:
            for q in ("update gem.account_links set account_id = gen_random_uuid()", "delete from gem.account_links",
                      "truncate gem.account_links", "insert into gem.account_links(auth_uid, account_id) values (gen_random_uuid(), gen_random_uuid())"):
                with pytest.raises(Exception) as e:
                    c.execute(q)
                c.rollback()
                assert "permission denied" in str(e.value).lower(), (who, q, str(e.value))
    with lib.db() as c:                                         # even the owner cannot rewrite or delete a link directly
        for q, params, err in (("update gem.account_links set account_id = %s where auth_uid = %s", (a["uid"], b["uid"]), "LINK_IMMUTABLE"),
                               ("delete from gem.account_links where auth_uid = %s", (b["uid"],), "LINK_DELETE_FORBIDDEN"),
                               ("truncate gem.account_links", (), "LINK_DELETE_FORBIDDEN")):
            with pytest.raises(Exception) as e:
                c.execute(q, params)
            c.rollback()
            assert err in str(e.value), (q, str(e.value))
    assert dbval("select count(*) from gem.account_links where auth_uid=%s", (b["uid"],)) == 1
