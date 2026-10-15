"""Negative / abuse tests. Clients connect as the least-privilege `spike_client` login role (member of `authenticated`)."""
import subprocess
import uuid

import jwt
import psycopg
import pytest

from common import (JWT_SECRET, ROOT, account_binding, connect, err_code, fulfill, pg_dump_data, sha256_hex)
from fulfillment_service import FulfillmentService
from google_sim import EXPECTED_PACKAGE, GooglePlaySimulator, GoogleVerifier
from helpers import count, ledger_rows, new_account, new_token, purchase_rows, violations, wallet
from identity import AnonAuth
from recovery import RecoveryService, generate_code, hash_code

DENIED = (psycopg.errors.InsufficientPrivilege,)


def seeded_account(product="beamshift_gems_300"):
    a = new_account()
    with connect() as c:
        fulfill(c, a, token=new_token(), product=product)
        c.commit()
    return a


# ----------------------------- privileges / RLS -----------------------------
@pytest.mark.parametrize("sql", [
    "update gem.wallets set purchased_balance = 999999",
    "update gem.wallets set earned_balance = earned_balance + 1000",
    "insert into gem.wallets(account_id, purchased_balance) values (gen_random_uuid(), 5)",
    "delete from gem.wallets",
    "insert into gem.wallet_ledger(account_id,entry_type,purchased_delta,earned_after,purchased_after,debt_after,reason,idempotency_key)"
    " select account_id,'admin_adjustment',1000,0,1000,0,'x','forged' from gem.wallets limit 1",
    "update gem.wallet_ledger set reason='x'",
    "delete from gem.wallet_ledger",
    "update gem.store_purchases set status='fulfilled'",
    "insert into gem.store_purchases(account_id,store,purchase_token_hash,product_id,gems,environment,status,quantity,binding_ok,fulfilled_at)"
    " select account_id,'google_play',repeat('a',64),'beamshift_gems_1600',1600,'test','fulfilled',1,true,now() from gem.wallets limit 1",
    "insert into gem.accounts(id) values (gen_random_uuid())",
    "update gem.accounts set status='active'",
    "update gem.products set gems = 1000000",
    "update gem.config set int_value = 0",
    "insert into gem.reward_claims(account_id,reward_key,amount) select account_id,'p|1|1',10 from gem.wallets limit 1",
    "insert into gem.recovery_codes(account_id,code_hash) select account_id, repeat('b',64) from gem.wallets limit 1",
    "update gem.refund_records set debited=0",
    "truncate gem.wallet_ledger",
])
def test_client_cannot_write_any_core_table(sql):
    a = seeded_account()
    with connect("client", sub=a) as c:
        with pytest.raises(DENIED):
            c.execute(sql)
        c.rollback()
    assert wallet(a)["purchased"] == 300 and violations() == []


@pytest.mark.parametrize("sql", [
    "select app.fulfill_purchase(gen_random_uuid(),'google_play',null,repeat('c',64),null,'beamshift_gems_1600','test',1,true)",
    "select app.spend_gems(gen_random_uuid(),'k','hint',1)",
    "select app.claim_reward(gen_random_uuid(),'c|1')",
    "select app.apply_refund('google_play','e',null,repeat('c',64),'refund','debt')",
    "select app.create_account(gen_random_uuid())",
    "select app.create_recovery_code(gen_random_uuid(), repeat('d',64))",
    "select app.redeem_recovery_code(repeat('d',64), repeat('e',64), 'x')",
    "select app.mark_store_completed(gen_random_uuid())",
    "select app.record_verification_attempt(null,'google_play','x','ok',null,1,1)",
    "select app.wallet_json(gen_random_uuid())",
    "select * from app.wallet_consistency_violations()",
])
def test_client_cannot_call_privileged_functions(sql):
    with connect("client", sub=uuid.uuid4()) as c:
        with pytest.raises(DENIED):
            c.execute(sql)
        c.rollback()


@pytest.mark.parametrize("sql", [
    "select * from gem.recovery_codes", "select * from gem.recovery_attempts", "select * from gem.config",
    "select * from gem.refund_records", "select * from gem.reward_claims", "select * from gem.accounts",
    "select * from gem.purchase_verification_attempts", "select * from emu_auth.sessions",
    "select purchase_token_hash from gem.store_purchases", "select store_transaction_id from gem.store_purchases",
    "select * from gem.store_purchases",
])
def test_client_cannot_read_server_only_tables_or_hash_columns(sql):
    with connect("client", sub=seeded_account()) as c:
        with pytest.raises(DENIED):
            c.execute(sql)
        c.rollback()


def test_rls_isolates_accounts_for_reads():
    a, b = seeded_account(), seeded_account("beamshift_gems_100")
    with connect("client", sub=a) as c:
        assert c.execute("select count(*) from gem.wallets").fetchone()[0] == 1
        assert c.execute("select purchased_balance from gem.wallets").fetchone()[0] == 300
        assert c.execute("select count(*) from gem.wallets where account_id=%s", (b,)).fetchone()[0] == 0
        assert c.execute("select count(*) from gem.wallet_ledger where account_id=%s", (b,)).fetchone()[0] == 0
        assert c.execute("select count(*) from gem.store_purchases where account_id=%s", (b,)).fetchone()[0] == 0
        assert c.execute("select count(*) from gem.wallet_ledger").fetchone()[0] == 1
        assert c.execute("select (api.get_wallet()->>'purchased')::int").fetchone()[0] == 300
    with connect("client", sub=uuid.uuid4()) as c:        # a valid-looking identity that owns nothing
        assert c.execute("select count(*) from gem.wallets").fetchone()[0] == 0
    with connect("client") as c:                          # no identity at all
        assert c.execute("select count(*) from gem.wallets").fetchone()[0] == 0
        assert c.execute("select count(*) from gem.wallet_ledger").fetchone()[0] == 0


def test_client_rpc_cannot_touch_another_accounts_wallet():
    a, b = seeded_account(), seeded_account()
    with connect("client", sub=a) as c:
        c.execute("select api.spend_gems('x1','reset')")
        c.commit()
    assert wallet(a)["balance"] == 270 and wallet(b)["balance"] == 300


def test_anon_role_has_no_access_at_all():
    with connect("admin") as c:
        c.execute("set role anon")
        for sql in ("select * from gem.wallets", "select api.get_wallet()", "select app.wallet_json(gen_random_uuid())",
                    "select * from gem.products"):
            with pytest.raises(DENIED):
                c.execute(sql)
            c.rollback()
            c.execute("set role anon")


def test_service_role_is_least_privilege_no_direct_table_writes():
    a = seeded_account()
    with connect("service") as c:
        for sql in ("update gem.wallets set purchased_balance = 10 ^ 6 where true",
                    "insert into gem.wallet_ledger(account_id,entry_type,purchased_delta,earned_after,purchased_after,debt_after,reason,idempotency_key)"
                    " values (gen_random_uuid(),'admin_adjustment',1,0,1,0,'x','y')",
                    "update gem.store_purchases set status='store_completed'", "delete from gem.accounts",
                    "update gem.products set gems = 1"):
            with pytest.raises(DENIED):
                c.execute(sql)
            c.rollback()
    assert wallet(a)["purchased"] == 300


def test_public_has_no_execute_on_any_app_or_api_function_and_no_default_table_grants():
    with connect("admin") as c:
        bad = c.execute("""select n.nspname||'.'||p.proname from pg_proc p join pg_namespace n on n.oid=p.pronamespace
                           where n.nspname in ('app','api') and has_function_privilege('public', p.oid, 'execute')""").fetchall()
        assert bad == []
        bad = c.execute("""select table_schema||'.'||table_name from information_schema.role_table_grants
                           where grantee='PUBLIC' and table_schema in ('gem','emu_auth')""").fetchall()
        assert bad == []
        # authenticated can execute api.* but no app.* function
        assert c.execute("select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace "
                         "where n.nspname='app' and has_function_privilege('authenticated', p.oid, 'execute')").fetchone()[0] == 0
        assert c.execute("select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace "
                         "where n.nspname='api' and not has_function_privilege('authenticated', p.oid, 'execute')").fetchone()[0] == 0


def test_all_security_definer_functions_pin_search_path():
    with connect("admin") as c:
        rows = c.execute("""select n.nspname||'.'||p.proname, p.proconfig from pg_proc p join pg_namespace n on n.oid=p.pronamespace
                            where n.nspname in ('app','api') and p.prosecdef""").fetchall()
    assert rows and all(cfg and any(x.startswith("search_path=") for x in cfg) for _, cfg in rows), rows


def test_every_gem_table_has_rls_enabled():
    with connect("admin") as c:
        rows = c.execute("select relname from pg_class c join pg_namespace n on n.oid=c.relnamespace "
                         "where n.nspname in ('gem','emu_auth') and c.relkind='r' and not c.relrowsecurity").fetchall()
    assert rows == []


def test_residual_risk_raw_db_credentials_allow_identity_spoofing_documented():
    """EXPECTED to succeed: identity comes from a session GUC that PostgREST sets from the verified JWT. A holder of
    RAW database credentials can set it themselves. Mitigation is architectural (never hand out DB credentials; clients
    only reach PostgREST/Edge Functions). This test pins the fact so nobody assumes otherwise."""
    victim = seeded_account()
    with connect("client", sub=victim) as c:
        assert c.execute("select api.get_wallet()").fetchone()[0]["balance"] == 300
    # still: even with spoofed identity the client can only use the RPC surface (spend at server prices), never credit
    with connect("client", sub=victim) as c:
        with pytest.raises(DENIED):
            c.execute("update gem.wallets set purchased_balance = purchased_balance + 1")


# ----------------------------- forged claims through the service layer -----------------------------
@pytest.fixture()
def svc_env():
    auth, sim = AnonAuth(), GooglePlaySimulator()
    svc = FulfillmentService(auth, google_verifier=GoogleVerifier(sim))
    s = auth.sign_in_anonymous()
    return auth, sim, svc, s


def gclaim(tok, product="beamshift_gems_300", **kw):
    d = {"package_name": EXPECTED_PACKAGE, "product_id": product, "purchase_token": tok}
    d.update(kw)
    return d


def test_forged_claim_for_token_the_store_never_issued(svc_env):
    auth, sim, svc, s = svc_env
    r = svc.submit_google(s["access_token"], gclaim("forged-" + new_token()))
    assert r["state"] == "REJECTED" and wallet(s["account_id"])["balance"] == 0 and purchase_rows(s["account_id"]) == 0


def test_client_supplied_gem_quantity_never_used_and_mismatch_rejected(svc_env):
    auth, sim, svc, s = svc_env
    t1 = new_token()
    sim.register(t1, "valid", binding=account_binding(s["account_id"]), product_id="beamshift_gems_100")
    r = svc.submit_google(s["access_token"], gclaim(t1, "beamshift_gems_100", claimed_gems=1_000_000))
    assert r["error"] == "GEM_QUANTITY_MISMATCH" and wallet(s["account_id"])["balance"] == 0
    r = svc.submit_google(s["access_token"], gclaim(t1, "beamshift_gems_100", claimed_gems=100))
    assert r["fulfilled"] and wallet(s["account_id"])["purchased"] == 100


def test_token_replay_by_another_account_rejected(svc_env):
    auth, sim, svc, s = svc_env
    attacker = auth.sign_in_anonymous()
    tok = new_token()
    sim.register(tok, "valid", binding=account_binding(s["account_id"]))
    assert svc.submit_google(s["access_token"], gclaim(tok))["fulfilled"]
    r = svc.submit_google(attacker["access_token"], gclaim(tok))
    assert r["state"] == "REJECTED" and r["error"] == "ACCOUNT_BINDING_FAILED"
    assert wallet(attacker["account_id"])["balance"] == 0 and wallet(s["account_id"])["purchased"] == 300


def test_token_replay_by_attacker_if_binding_were_somehow_defeated_still_blocked_by_database(svc_env):
    auth, sim, svc, s = svc_env
    attacker = auth.sign_in_anonymous()
    tok = new_token()
    sim.register(tok, "valid", binding=account_binding(s["account_id"]))
    svc.submit_google(s["access_token"], gclaim(tok))
    with connect() as c:
        with pytest.raises(psycopg.errors.RaiseException) as e:
            fulfill(c, attacker["account_id"], token=tok)
        assert err_code(e.value) == "PURCHASE_OWNED_BY_OTHER_ACCOUNT"


def test_account_id_substitution_in_claim_rejected(svc_env):
    auth, sim, svc, s = svc_env
    victim = auth.sign_in_anonymous()
    tok = new_token()
    sim.register(tok, "valid", binding=account_binding(victim["account_id"]))
    r = svc.submit_google(s["access_token"], gclaim(tok, account_id=str(victim["account_id"])))
    assert r["error"] == "ACCOUNT_ID_MISMATCH" and wallet(victim["account_id"])["balance"] == 0 == wallet(s["account_id"])["balance"]


def test_modified_transaction_identifiers_cannot_create_a_second_credit(svc_env):
    auth, sim, svc, s = svc_env
    tok = new_token()
    sim.register(tok, "valid", binding=account_binding(s["account_id"]))
    assert svc.submit_google(s["access_token"], gclaim(tok))["fulfilled"]
    for variant in (tok + " ", tok.upper(), tok[:-1], " " + tok):    # tampering = a different token the store has never seen
        r = svc.submit_google(s["access_token"], gclaim(variant))
        assert r["state"] == "REJECTED"
    assert wallet(s["account_id"])["purchased"] == 300


def test_missing_token_and_wrong_package_and_wrong_product(svc_env):
    auth, sim, svc, s = svc_env
    tok = new_token()
    sim.register(tok, "valid", binding=account_binding(s["account_id"]))
    assert svc.submit_google(s["access_token"], gclaim(""))["error"] == "MISSING_TRANSACTION_IDENTITY"
    assert svc.submit_google(s["access_token"], gclaim(tok, package_name="com.evil"))["error"] == "WRONG_PACKAGE"
    assert svc.submit_google(s["access_token"], gclaim(tok, "beamshift_gems_1600"))["error"] == "PRODUCT_MISMATCH"
    assert svc.submit_google(s["access_token"], gclaim(tok, "beamshift_gems_424242"))["error"] == "PRODUCT_MISMATCH"
    assert wallet(s["account_id"])["balance"] == 0


def test_expired_forged_and_missing_authorization(svc_env):
    auth, sim, svc, s = svc_env
    tok = new_token()
    sim.register(tok, "valid", binding=account_binding(s["account_id"]))
    expired = jwt.encode({"sub": str(s["account_id"]), "role": "authenticated", "aud": "authenticated", "iat": 1, "exp": 2},
                         JWT_SECRET, algorithm="HS256")
    forged = jwt.encode({"sub": str(s["account_id"]), "role": "authenticated", "aud": "authenticated", "iat": 1,
                         "exp": 4_000_000_000}, "attacker-secret-attacker-secret-1234", algorithm="HS256")
    for bad, code in ((expired, "TOKEN_EXPIRED"), (forged, "INVALID_TOKEN"), ("", "INVALID_TOKEN"), ("Bearer x", "INVALID_TOKEN")):
        assert svc.submit_google(bad, gclaim(tok))["error"] == code
    assert wallet(s["account_id"])["balance"] == 0 and purchase_rows(s["account_id"]) == 0


def test_verification_cannot_be_bypassed_unverified_outcomes_never_reach_the_database(svc_env):
    auth, sim, svc, s = svc_env
    bind = account_binding(s["account_id"])
    cases = {"pending": "PENDING", "cancelled": "REJECTED", "refunded": "REFUNDED", "invalid": "REJECTED",
             "wrong_product": "REJECTED", "expired": "REJECTED", "timeout": "RETRY_LATER", "unavailable": "RETRY_LATER",
             "permanent_error": "REJECTED", "retryable_error": "RETRY_LATER", "wrong_package": "REJECTED"}
    for sc, state in cases.items():
        tok = new_token(sc)
        sim.register(tok, sc, binding=bind)
        r = svc.submit_google(s["access_token"], gclaim(tok))
        assert r["state"] == state and not r["fulfilled"], (sc, r)
    assert wallet(s["account_id"])["balance"] == 0 and purchase_rows(s["account_id"]) == 0
    assert count("select count(*) from gem.purchase_verification_attempts where account_id=%s", (s["account_id"],)) == len(cases)


def test_verification_attempt_log_never_stores_raw_tokens(svc_env):
    auth, sim, svc, s = svc_env
    tok = new_token("SECRETTOKEN")
    sim.register(tok, "valid", binding=account_binding(s["account_id"]))
    svc.submit_google(s["access_token"], gclaim(tok))
    dump = pg_dump_data("-n", "gem")
    assert "gem.store_purchases" in dump and "SECRETTOKEN" not in dump and sha256_hex(tok) in dump


# ----------------------------- recovery codes -----------------------------
@pytest.fixture()
def clean_attempts():
    with connect("admin") as c:
        c.execute("delete from gem.recovery_attempts")
        c.commit()
    yield
    with connect("admin") as c:
        c.execute("delete from gem.recovery_attempts")
        c.commit()


def test_recovery_roundtrip_rotation_and_replay_rejection(clean_attempts):
    a = seeded_account()
    svc = RecoveryService()
    code = svc.issue(a)
    r = svc.redeem(code, "dev-1")
    assert r["ok"] and r["account_id"] == str(a) and r["new_code"] != code
    assert svc.redeem(code, "dev-1")["error"] == "INVALID_CODE"          # replay
    assert svc.redeem(code, "dev-2")["error"] == "INVALID_CODE"
    r2 = svc.redeem(r["new_code"], "dev-3")                              # rotated code works once
    assert r2["ok"] and r2["account_id"] == str(a)


def test_issuing_a_new_code_revokes_the_old_one(clean_attempts):
    a = new_account()
    svc = RecoveryService()
    old, new = svc.issue(a), None
    new = svc.issue(a)
    assert svc.redeem(old, "k")["error"] == "INVALID_CODE"
    assert svc.redeem(new, "k")["ok"]


def test_no_plaintext_recovery_code_stored_anywhere(clean_attempts):
    a = new_account()
    code = RecoveryService().issue(a)
    RecoveryService().redeem(code, "dumpcheck")
    out = pg_dump_data()
    assert code not in out and code.replace("-", "") not in out
    assert hash_code(code) in out            # only the peppered hash row exists
    assert count("select count(*) from gem.recovery_codes where code_hash = %s", (code,)) == 0


def test_code_maps_to_one_account_only_and_hash_unique(clean_attempts):
    a, b = new_account(), new_account()
    svc = RecoveryService()
    ca, cb = svc.issue(a), svc.issue(b)
    assert svc.redeem(ca, "x")["account_id"] == str(a) and svc.redeem(cb, "x")["account_id"] == str(b)
    with connect("admin") as c:     # the same hash cannot be attached to a second account
        h = c.execute("select code_hash from gem.recovery_codes where account_id=%s limit 1", (a,)).fetchone()[0]
        with pytest.raises(psycopg.errors.UniqueViolation):
            c.execute("insert into gem.recovery_codes(account_id, code_hash) values (%s,%s)", (b, h))


def test_invalid_codes_and_brute_force_are_rate_limited_per_client(clean_attempts):
    a = new_account()
    svc = RecoveryService()
    code = svc.issue(a)
    for i in range(5):
        assert svc.redeem(generate_code(), "attacker")["error"] == "INVALID_CODE"
    assert svc.redeem(generate_code(), "attacker")["error"] == "RATE_LIMITED"
    assert svc.redeem(code, "attacker")["error"] == "RATE_LIMITED"          # even the CORRECT code is refused for that client
    assert svc.redeem(code, "legit-user")["ok"]                              # other clients unaffected
    for bad in ("", "x", "' or 1=1 --", "A" * 5000, "\x00"):
        assert not svc.redeem(bad, "fuzz-" + str(hash(bad)))["ok"]


def test_global_failure_ceiling_locks_everyone_out_documented_tradeoff(clean_attempts):
    a = new_account()
    svc = RecoveryService()
    code = svc.issue(a)
    for i in range(12):
        svc.redeem(generate_code(), f"botnet-{i}", global_max=10)
    r = svc.redeem(code, "legit-user", global_max=10)
    assert r["error"] == "RATE_LIMITED"       # distributed guessing can DoS recovery; it cannot succeed at guessing
    assert violations() == []


def test_recovery_does_not_leak_whether_a_code_ever_existed(clean_attempts):
    a = new_account()
    svc = RecoveryService()
    code = svc.issue(a)
    svc.redeem(code, "one")
    assert svc.redeem(code, "two") == svc.redeem(generate_code(), "three") == {"ok": False, "error": "INVALID_CODE"}
