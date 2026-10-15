"""M2C-S2.1: account-link ownership, wallet-trigger idempotency/concurrency, account deletion, device revocation."""
import pytest

import lib
import lib21 as L
from lib import dbq, dbval, fn, rpc, signup, wallet
from test_recovery_http import issue, redeem, funded_user

pytestmark = pytest.mark.usefixtures("clean_recovery_attempts")


def test_auth_to_account_mapping_is_unique_and_many_devices_may_share_one_wallet():
    a = funded_user()
    b, c = signup(), signup()
    assert redeem(b, issue(a)).status_code == 200
    assert redeem(c, issue(a)).status_code == 200
    assert L.links_for(a["uid"]) == 2
    with lib.db() as con:
        with pytest.raises(Exception) as e:                    # one auth identity -> one account
            con.execute("insert into gem.account_links(auth_uid, account_id) values (%s, %s)", (b["uid"], c["uid"]))
        assert "duplicate key" in str(e.value)
        con.rollback()
        with pytest.raises(Exception) as e:                    # a link must point at a real account
            con.execute("insert into gem.account_links(auth_uid, account_id) values (gen_random_uuid(), gen_random_uuid())")
        assert "foreign key" in str(e.value)
        con.rollback()
        with pytest.raises(Exception) as e:                    # self link is meaningless
            con.execute("insert into gem.account_links(auth_uid, account_id) values (%s, %s)", (a["uid"], a["uid"]))
        assert "account_links_no_self" in str(e.value)
    assert wallet(b) == wallet(c) == wallet(a)
    assert lib.violations() == []


def test_ownership_after_recovery_spends_and_purchases_follow_the_account():
    a = funded_user()
    b = signup()
    assert redeem(b, issue(a)).status_code == 200
    assert rpc("spend_gems", {"p_key": "own1", "p_reason": "reset"}, token=b["access"]).status_code == 200
    r, rc = lib.purchase(b, product="beamshift_gems_100")
    assert r.status_code == 200
    assert wallet(a) == wallet(b) and wallet(a)["purchased"] == 200
    assert dbval("select count(*) from gem.wallets where account_id=%s", (b["uid"],)) == 1 and wallet_balance_of(b["uid"]) == 0


def wallet_balance_of(account):
    return dbval("select earned_balance + purchased_balance from gem.wallets where account_id=%s", (account,))


def test_wallet_trigger_is_idempotent_and_survives_concurrent_signups():
    users = lib.run_parallel(40, lambda i: signup())
    uids = [v["uid"] for k, v in users if k == "ok"]
    assert len(uids) == 40
    assert dbval("select count(*) from gem.accounts where id = any(%s::uuid[])", (uids,)) == 40
    assert dbval("select count(*) from gem.wallets where account_id = any(%s::uuid[])", (uids,)) == 40
    # the provisioning function itself is idempotent even when hammered for one id from many connections
    target = uids[0]

    def again(i):
        with lib.db() as c:
            c.execute("select app.create_account(%s::uuid)", (target,))
            c.commit()
    out = lib.run_parallel(20, again)
    assert all(k == "ok" for k, _ in out), out
    assert dbval("select count(*) from gem.wallets where account_id=%s", (target,)) == 1
    assert dbval("select count(*) from gem.accounts where id=%s", (target,)) == 1
    assert dbval("select count(*) from auth.users u where not exists (select 1 from gem.accounts a where a.id = u.id)") == 0


def test_account_deletion_keeps_the_wallet_and_removes_only_the_device_link():
    root = funded_user()
    b = signup()
    assert redeem(b, issue(root)).status_code == 200
    # the linked device is deleted: link row gone, wallet/ledger/purchases retained
    assert L.admin_delete_user(b["uid"]).status_code in (200, 204)
    assert L.links_for(root["uid"]) == 0 and wallet(root)["balance"] == 130
    assert dbval("select count(*) from gem.wallet_ledger where account_id=%s", (root["uid"],)) > 0
    # the ROOT device is deleted while another device is linked: the survivor keeps the wallet
    c = signup()
    assert redeem(c, issue(root)).status_code == 200
    assert L.admin_delete_user(root["uid"]).status_code in (200, 204)
    assert wallet(c)["balance"] == 130
    assert dbval("select count(*) from gem.accounts where id=%s", (root["uid"],)) == 1       # retained for financial records
    assert issue(c)                                                                            # survivor can still issue a code
    assert lib.violations() == []


def test_deleting_the_last_device_retires_its_recovery_code():
    a = funded_user()
    code = issue(a)
    assert L.admin_delete_user(a["uid"]).status_code in (200, 204)
    assert L.code_state(a["uid"]) == (0, 1, 0)
    assert redeem(signup(), code).status_code == 400
    assert wallet_balance_of(a["uid"]) == 130                                                # money record kept


def test_deleted_user_cannot_be_resurrected_by_a_replayed_token():
    a = signup()
    L.admin_delete_user(a["uid"])
    assert rpc("spend_gems", {"p_key": "x", "p_reason": "hint"}, token=a["access"]).status_code in (401, 403)
    assert fn("recovery", {"action": "issue"}, token=a["access"]).status_code == 401


def test_revoke_others_cuts_off_the_old_device_but_default_recovery_keeps_both():
    a = funded_user()
    b = signup()
    assert redeem(b, issue(a)).status_code == 200              # default: both devices work (multi-device by design)
    assert rpc("spend_gems", {"p_key": "d1", "p_reason": "hint"}, token=a["access"]).status_code == 200
    assert rpc("spend_gems", {"p_key": "d2", "p_reason": "hint"}, token=b["access"]).status_code == 200
    # lost-device scenario: a NEW device redeems with revoke_others -> every previously known device is revoked
    c = signup()
    r = fn("recovery", {"action": "redeem", "code": issue(b), "revoke_others": True}, token=c["access"])
    assert r.status_code == 200
    for dev in (a, b):
        s = rpc("spend_gems", {"p_key": "d3-" + dev["uid"][:4], "p_reason": "hint"}, token=dev["access"])
        assert s.status_code in (401, 403) and "DEVICE_REVOKED" in s.text, s.text
        assert fn("recovery", {"action": "issue"}, token=dev["access"]).status_code == 403
        assert lib.purchase(dev)[0].status_code == 403
    assert rpc("spend_gems", {"p_key": "d4", "p_reason": "hint"}, token=c["access"]).status_code == 200
    assert wallet(c)["balance"] == 130 - 20 - 20 - 20
    assert rpc("get_wallet", token=a["access"]).json() is None          # a revoked device resolves to no account
    assert lib.violations() == []
