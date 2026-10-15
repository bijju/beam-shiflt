"""S4 retention + cleanup: idempotent, bounded, never touches financial/ownership records."""
import json

import lib4 as lib
from lib4 import dbq, dbval, dbx, make_user, purchase

PROTECTED = ("wallets", "accounts", "wallet_ledger", "store_purchases", "refund_records", "reward_claims", "account_links", "revoked_auth_users",
             "products", "config", "retention_policy")


def counts():
    return {t: dbval(f"select count(*) from gem.{t}") for t in PROTECTED}


def seed_old(days_old=400):
    dbx("delete from gem.rate_limit_counters"); dbx("delete from gem.recovery_attempts where origin_hmac in ('o1:x','o1:y')")
    dbx("delete from gem.purchase_verification_attempts where evidence_key in ('h','h2')")
    dbx("""insert into gem.rate_limit_counters(dimension, subject, window_start, window_s, hits)
           values ('old_a','s1', now() - interval '10 days', 3600, 3), ('old_b','s2', now() - interval '2 days', 86400, 1),
                  ('live_c','s3', now(), 3600, 1), ('recent_d','s4', now() - interval '1 day', 3600, 1)""")
    dbx("insert into gem.recovery_attempts(origin_hmac, subject, success, reason, attempted_at) values "
        "('o1:x', null, false, 'unknown', now() - interval '40 days'), ('o1:y', null, false, 'unknown', now() - interval '2 days')")
    dbx("insert into gem.purchase_verification_attempts(store, evidence_key, result, requested_at) values "
        "('google_play','h','ok', now() - interval '60 days'), ('google_play','h2','ok', now() - interval '1 day')")


def test_cleanup_deletes_only_expired_diagnostics_and_is_idempotent(clean_limits):
    acct = make_user()
    purchase(acct)
    seed_old()
    before = counts()
    r1 = dbval("select app.cleanup_expired()")
    lib.record("cleanup_first_run", r1)
    assert r1["rate_limit_counters"] == 1 and r1["recovery_attempts"] == 1 and r1["purchase_verification_attempts"] == 1
    assert dbval("select count(*) from gem.rate_limit_counters where dimension in ('old_b','live_c','recent_d')") == 3
    assert dbval("select count(*) from gem.rate_limit_counters where dimension='old_a'") == 0
    assert dbval("select count(*) from gem.recovery_attempts where origin_hmac='o1:y'") == 1
    assert dbval("select count(*) from gem.purchase_verification_attempts where evidence_key='h2'") == 1
    assert dbval("select app.cleanup_expired()") == {"rate_limit_counters": 0, "recovery_attempts": 0, "purchase_verification_attempts": 0, "recovery_codes": 0}
    assert counts() == before, "financial and ownership records are never part of ordinary cleanup"
    assert lib.violations() == []


def test_expired_recovery_credentials_are_removed_only_after_the_retention_period(clean_limits):
    import uuid
    ha, hb, hc = (uuid.uuid4().hex * 2 for _ in range(3))
    a, a2 = make_user(), make_user()
    lib.issue(a)                                             # active lost_device, must survive
    dbx("""insert into gem.recovery_codes(account_id, purpose, code_hash, expires_at, redeemed_at) values
        (%s,'add_device',%s, now()-interval '200 days', now()-interval '100 days')""", (a["uid"], ha))
    dbx("""insert into gem.recovery_codes(account_id, purpose, code_hash, expires_at) values
        (%s,'add_device',%s, now()-interval '100 days'), (%s,'add_device',%s, now()-interval '5 days')""", (a["uid"], hb, a2["uid"], hc))
    r = dbval("select app.cleanup_expired()")
    assert r["recovery_codes"] == 2
    left = {h for (h,) in dbq("select code_hash from gem.recovery_codes where account_id in (%s,%s)", (a["uid"], a2["uid"]))}
    assert hc in left and ha not in left and hb not in left
    assert lib.code_state(a["uid"], "lost_device")[2] == 1


def test_cleanup_is_bounded_per_call_and_converges():
    dbx("delete from gem.rate_limit_counters")
    dbx("insert into gem.rate_limit_counters(dimension, subject, window_start, window_s, hits) "
        "select 'bulk', g::text, now() - interval '20 days', 60, 1 from generate_series(1, 120) g")
    assert dbval("select app.cleanup_expired(50)")["rate_limit_counters"] == 50
    assert dbval("select app.cleanup_expired(50)")["rate_limit_counters"] == 50
    assert dbval("select app.cleanup_expired(50)")["rate_limit_counters"] == 20
    assert dbval("select app.cleanup_expired(50)")["rate_limit_counters"] == 0
    for bad in (0, -1, 100001):
        try:
            dbval("select app.cleanup_expired(%s)", (bad,))
            raise AssertionError(bad)
        except AssertionError:
            raise
        except Exception as e:
            assert "INVALID_LIMIT" in str(e)


def test_policy_table_is_the_single_source_and_cannot_hold_sub_day_retention():
    pol = dict(dbq("select table_name, keep from gem.retention_policy"))
    assert set(pol) == {"rate_limit_counters", "recovery_attempts", "purchase_verification_attempts", "recovery_codes"}
    try:
        dbx("update gem.retention_policy set keep = interval '1 hour' where table_name='recovery_attempts'")
        raise AssertionError("sub-day retention accepted")
    except AssertionError:
        raise
    except Exception as e:
        assert "check" in str(e).lower()
    lib.record("retention_policy", {k: str(v) for k, v in pol.items()})


def test_cleanup_is_not_reachable_by_clients_or_the_edge_role():
    u = make_user()
    assert lib.rpc("cleanup_expired", {}, token=u["access"]).status_code in (401, 403, 404)
    assert lib.rpc("cleanup_expired", {}, token=lib.SECRET, key=lib.SECRET).status_code in (401, 403, 404)
    with lib.edge_db() as c:
        try:
            c.execute("select app.cleanup_expired()")
            raise AssertionError("gem_edge ran cleanup")
        except AssertionError:
            raise
        except Exception as e:
            assert "permission denied" in str(e).lower()


def test_ledger_and_purchases_survive_cleanup_even_when_ancient():
    u = make_user()
    purchase(u)
    dbx("update gem.store_purchases set created_at = now() - interval '3 years' where account_id=%s", (u["uid"],))
    try:
        dbx("update gem.wallet_ledger set created_at = now() - interval '3 years' where account_id=%s", (u["uid"],))
    except Exception as e:
        assert "LEDGER_APPEND_ONLY" in str(e)                # the ledger cannot even be back-dated
    before = counts()
    dbval("select app.cleanup_expired(100000)")
    assert counts() == before
