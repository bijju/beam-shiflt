"""Real Supabase Auth (GoTrue) + PostgREST + RLS behaviour. Local stack only."""
import base64
import json
import time

import jwt
import pytest

import lib
from lib import BASE, PUB, SECRET, db, dbq, dbval, fn, hdr, rpc, signup


def _claims(tok):
    return jwt.decode(tok, options={"verify_signature": False})


# ----------------------------------------------------------------- authentication
def test_anonymous_signup_token_shape(user):
    c, h = _claims(user["access"]), jwt.get_unverified_header(user["access"])
    assert c["role"] == "authenticated" and c["is_anonymous"] is True and c["aud"] == "authenticated"
    assert c["sub"] == user["uid"] and c["exp"] - c["iat"] == 3600
    lib.record("jwt_alg", h["alg"])
    lib.record("jwt_has_kid", "kid" in h)
    assert h["alg"] in ("ES256", "RS256", "HS256")


def test_trigger_provisions_exactly_one_zero_wallet(user):
    assert dbval("select count(*) from gem.accounts where id=%s", (user["uid"],)) == 1
    assert dbval("select kind from gem.accounts where id=%s", (user["uid"],)) == "anonymous"
    assert dbq("select earned_balance,purchased_balance,debt from gem.wallets where account_id=%s", (user["uid"],)) == [(0, 0, 0)]


def test_concurrent_signups_provision_one_wallet_each():
    out = lib.run_parallel(25, lambda i: signup()["uid"])
    uids = [v for k, v in out if k == "ok"]
    assert len(uids) == 25, out
    assert dbval("select count(*) from gem.accounts where id = any(%s::uuid[])", (uids,)) == 25
    assert dbval("select count(*) from gem.wallets where account_id = any(%s::uuid[])", (uids,)) == 25
    # no auth.users without an account (trigger coupling check across the whole table)
    assert dbval("select count(*) from auth.users u where not exists (select 1 from gem.accounts a where a.id=u.id)") == 0


def test_wallet_rpc_for_own_account(user):
    assert lib.wallet(user) == {"debt": 0, "earned": 0, "balance": 0, "version": 0, "purchased": 0}


def test_publishable_key_without_user_cannot_use_wallet():
    r = rpc("get_wallet", token=None)  # Authorization = publishable key, role anon
    assert r.status_code in (401, 403, 404), r.text


def test_tampered_signature_rejected(user):
    h, p, s = user["access"].split(".")
    bad = f"{h}.{p}.{s[:-4]}{'AAAA' if not s.endswith('AAAA') else 'BBBB'}"
    assert rpc("get_wallet", token=bad).status_code == 401


def test_unsigned_alg_none_rejected(user):
    def b(d): return base64.urlsafe_b64encode(json.dumps(d).encode()).decode().rstrip("=")
    tok = f"{b({'alg': 'none', 'typ': 'JWT'})}.{b({**_claims(user['access']), 'sub': lib.signup()['uid']})}."
    assert rpc("get_wallet", token=tok).status_code == 401


def test_token_with_swapped_sub_but_valid_header_rejected(user):
    victim = signup()
    h, _, s = user["access"].split(".")
    claims = dict(_claims(user["access"]), sub=victim["uid"])
    p = base64.urlsafe_b64encode(json.dumps(claims).encode()).decode().rstrip("=")
    assert rpc("get_wallet", token=f"{h}.{p}.{s}").status_code == 401


def test_legacy_shared_secret_forgery_outcome_is_recorded():
    """A token signed with the project's legacy HS256 secret. Locally that secret is the PUBLIC CLI default, so acceptance
    here is expected and is NOT a vulnerability; the test pins down whether the stack still trusts the legacy secret so the
    hosted configuration (private secret / asymmetric-only) can be checked deliberately."""
    victim = signup()
    now = int(time.time())
    forged = jwt.encode({"sub": victim["uid"], "role": "authenticated", "aud": "authenticated", "iat": now,
                         "exp": now + 600}, lib.LEGACY_JWT_SECRET, algorithm="HS256")
    r = rpc("get_wallet", token=forged)
    lib.record("legacy_hs256_secret_token_accepted_by_postgrest", r.status_code == 200)
    wrong = jwt.encode({"sub": victim["uid"], "role": "authenticated", "aud": "authenticated", "iat": now,
                        "exp": now + 600}, "a-different-secret-that-is-long-enough-xxxxx", algorithm="HS256")
    assert rpc("get_wallet", token=wrong).status_code == 401


def test_expired_token_rejected():
    now = int(time.time())
    tok = jwt.encode({"sub": signup()["uid"], "role": "authenticated", "aud": "authenticated", "iat": now - 7200,
                      "exp": now - 3600}, lib.LEGACY_JWT_SECRET, algorithm="HS256")
    assert rpc("get_wallet", token=tok).status_code == 401


def test_refresh_rotation_and_reuse_behaviour_is_characterised(user):
    """S1 EMULATED reuse detection (family revoked on reuse). The REAL stack differs: pin down what it actually does."""
    r1 = lib.refresh(user["refresh"])
    assert r1.status_code == 200, r1.text
    new_rt = r1.json()["refresh_token"]
    assert new_rt != user["refresh"]                          # rotation happens
    assert r1.json()["user"]["id"] == user["uid"]            # same account across refresh
    time.sleep(12)                                            # past the configured 10 s reuse interval
    reuse = lib.refresh(user["refresh"])
    lib.record("refresh_token_reuse_after_12s_accepted", reuse.status_code == 200)
    latest = lib.refresh(new_rt)
    lib.record("refresh_reuse_revokes_descendants", latest.status_code != 200)
    # Whatever GoTrue does, the account identity must never change.
    if reuse.status_code == 200:
        assert reuse.json()["user"]["id"] == user["uid"]


def test_anonymous_signup_rate_limit_is_characterised():
    """Documented default is 30 anonymous sign-ins / hour / IP. Count how many the local stack really allows in a burst."""
    ok = 0
    for _ in range(40):
        r = lib._client.post(f"{BASE}/auth/v1/signup", headers={"apikey": PUB, "Content-Type": "application/json"}, json={})
        if r.status_code != 200:
            break
        ok += 1
    lib.record("anonymous_signups_allowed_in_40_request_burst", ok)


def test_logout_revokes_refresh_and_edge_but_not_postgrest_until_expiry(user):
    r = lib._client.post(f"{BASE}/auth/v1/logout?scope=global", headers={"apikey": PUB, "Authorization": f"Bearer {user['access']}"})
    assert r.status_code in (200, 204), r.text
    assert lib.refresh(user["refresh"]).status_code != 200
    # Edge Functions resolve the user through /auth/v1/user (session-aware): revoked immediately.
    assert fn("recovery", {"action": "issue"}, token=user["access"]).status_code == 401
    # PostgREST only verifies the JWT signature/expiry: a stolen access token lives until `exp`.
    pr = rpc("get_wallet", token=user["access"])
    lib.record("postgrest_accepts_access_token_after_logout", pr.status_code == 200)


def test_accounts_are_isolated_between_users():
    a, b = signup(), signup()
    assert rpc("claim_level_reward", {"p_key": "p|1|1"}, token=a["access"]).status_code == 200
    assert lib.wallet(a)["earned"] == 10 and lib.wallet(b)["earned"] == 0


# ----------------------------------------------------------------- schema exposure / RLS through PostgREST
@pytest.mark.parametrize("schema", ["gem", "app", "emu_auth", "auth", "storage"])
@pytest.mark.parametrize("who", ["anon", "user", "service"])
def test_internal_schemas_are_not_exposed(schema, who, user):
    tok, key = {"anon": (None, PUB), "user": (user["access"], PUB), "service": (None, SECRET)}[who]
    r = lib._client.get(f"{BASE}/rest/v1/wallets", headers=hdr(tok, key, schema))
    assert r.status_code in (400, 401, 403, 404, 406), (schema, who, r.status_code, r.text[:200])
    assert "earned_balance" not in r.text


@pytest.mark.parametrize("who", ["anon", "user", "service"])
def test_openapi_root_lists_no_gem_objects(who, user):
    tok, key = {"anon": (None, PUB), "user": (user["access"], PUB), "service": (None, SECRET)}[who]
    r = lib._client.get(f"{BASE}/rest/v1/", headers=hdr(tok, key))
    body = r.text
    assert "wallet_ledger" not in body and "store_purchases" not in body and "fulfill_purchase" not in body


def test_app_functions_are_not_callable_through_rest(user):
    for key, tok in ((PUB, user["access"]), (SECRET, None)):
        r = rpc("fulfill_purchase", {"p_account": user["uid"]}, token=tok, key=key, profile="app")
        assert r.status_code >= 400
        r = rpc("fulfill_purchase", {"p_account": user["uid"]}, token=tok, key=key, profile="api")
        assert r.status_code >= 400
    assert lib.wallet(user)["balance"] == 0


def test_service_key_cannot_use_client_rpc_surface():
    r = rpc("get_wallet", token=None, key=SECRET)
    assert r.status_code in (401, 403, 404), r.text


def test_rpc_rejects_client_supplied_cost_or_account(user):
    victim = signup()
    rpc("claim_level_reward", {"p_key": "p|7|1"}, token=user["access"])
    r = rpc("spend_gems", {"p_key": "k1", "p_reason": "hint", "p_cost": 1}, token=user["access"])
    assert r.status_code >= 400                              # unknown parameter: PGRST202
    r = rpc("get_wallet", {"p_account": victim["uid"]}, token=user["access"])
    assert r.status_code >= 400
    assert lib.wallet(user)["earned"] == 10


def test_direct_table_dml_denied_for_authenticated_role_via_sql(user):
    """Same role PostgREST switches to ('authenticated') with real PostgREST-style claims."""
    with db() as c:
        c.execute("set role authenticated")
        c.execute("select set_config('request.jwt.claims', %s, true)", (json.dumps({"sub": user["uid"], "role": "authenticated"}),))
        for stmt in ("insert into gem.wallets(account_id) values (gen_random_uuid())",
                     "update gem.wallets set purchased_balance = 999999",
                     "delete from gem.wallet_ledger",
                     "select * from gem.accounts",
                     "select * from gem.recovery_codes",
                     "select app.fulfill_purchase(null,null,null,null,null,null,null,1,true)"):
            with pytest.raises(Exception) as e:
                c.execute(stmt)
            assert "permission denied" in str(e.value).lower(), (stmt, e.value)
            c.rollback()
            c.execute("set role authenticated")
            c.execute("select set_config('request.jwt.claims', %s, true)", (json.dumps({"sub": user["uid"], "role": "authenticated"}),))


def test_rls_scopes_reads_to_own_rows_via_sql():
    a, b = signup(), signup()
    for u in (a, b):
        rpc("claim_level_reward", {"p_key": "p|2|1"}, token=u["access"])
    with db() as c:
        c.execute("set role authenticated")
        c.execute("select set_config('request.jwt.claims', %s, true)", (json.dumps({"sub": a["uid"], "role": "authenticated"}),))
        assert [str(r[0]) for r in c.execute("select account_id from gem.wallets").fetchall()] == [a["uid"]]
        assert {str(r[0]) for r in c.execute("select account_id from gem.wallet_ledger").fetchall()} == {a["uid"]}
        assert c.execute("select count(*) from gem.wallets where account_id=%s", (b["uid"],)).fetchone()[0] == 0
        c.execute("select set_config('request.jwt.claims', '', true)")                       # no identity => nothing
        assert c.execute("select count(*) from gem.wallets").fetchone()[0] == 0


def test_real_service_role_bypasses_rls_but_still_has_no_write_grants():
    """Real hosted-style service_role (BYPASSRLS): R2 from the S1 gate. Reads everything, writes only through app.* functions."""
    with db() as c:
        assert c.execute("select rolbypassrls from pg_roles where rolname='service_role'").fetchone()[0] is True
        c.execute("set role service_role")
        assert c.execute("select count(*) from gem.wallets").fetchone()[0] > 0
        for stmt in ("update gem.wallets set purchased_balance = 1", "insert into gem.wallet_ledger(account_id,entry_type,earned_after,purchased_after,debt_after,reason,idempotency_key) select account_id,'admin_adjustment',0,0,0,'x','y' from gem.wallets limit 1",
                     "delete from gem.store_purchases", "truncate gem.wallet_ledger"):
            with pytest.raises(Exception) as e:
                c.execute(stmt)
            assert "permission denied" in str(e.value).lower(), (stmt, e.value)
            c.rollback(); c.execute("set role service_role")


def test_grant_matrix_for_supabase_roles():
    """Nothing in gem/app/api/emu_auth is reachable by anon; authenticated only the documented surface."""
    q = """select r.rolname, n.nspname, c.relname,
                  has_table_privilege(r.rolname, c.oid, 'SELECT') s, has_table_privilege(r.rolname, c.oid, 'INSERT') i,
                  has_table_privilege(r.rolname, c.oid, 'UPDATE') u, has_table_privilege(r.rolname, c.oid, 'DELETE') d
           from pg_roles r cross join pg_class c join pg_namespace n on n.oid=c.relnamespace
           where r.rolname in ('anon','authenticated','authenticator','supabase_auth_admin') and c.relkind='r'
             and n.nspname in ('gem','emu_auth')"""
    rows = dbq(q)
    for role, ns, rel, s, i, u, d in rows:
        assert not (i or u or d), (role, rel)
        if role != "authenticated":
            assert not s, (role, rel)
    readable = {rel for role, ns, rel, s, *_ in rows if role == "authenticated" and s}
    assert readable == {"wallets", "wallet_ledger", "products"}, readable   # store_purchases: column grants only
    cols = {r[0] for r in dbq("""select a.attname from pg_attribute a where a.attrelid='gem.store_purchases'::regclass and a.attnum>0
                                 and not a.attisdropped and has_column_privilege('authenticated', a.attrelid, a.attnum, 'SELECT')""")}
    assert "purchase_token_hash" not in cols and "store_transaction_id" not in cols and "order_id" not in cols
    assert {"id", "account_id", "product_id", "gems", "status"} <= cols
    # functions: no PUBLIC execute anywhere in our schemas
    assert dbval("""select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace
                    where n.nspname in ('app','api','gem') and has_function_privilege('anon', p.oid, 'EXECUTE')""") == 0
    assert dbval("""select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace
                    where n.nspname = 'app' and has_function_privilege('authenticated', p.oid, 'EXECUTE')""") == 0


def test_every_gem_table_has_rls_enabled():
    assert dbq("""select c.relname from pg_class c join pg_namespace n on n.oid=c.relnamespace
                  where n.nspname in ('gem','emu_auth') and c.relkind='r' and not c.relrowsecurity""") == []


def test_no_gem_objects_in_public_schema():
    assert dbval("select count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind in ('r','v','m')") == 0


def test_stripe_of_purchase_hash_columns_not_selectable_by_clients():
    with db() as c:
        c.execute("set role authenticated")
        with pytest.raises(Exception) as e:
            c.execute("select purchase_token_hash from gem.store_purchases")
        assert "permission denied" in str(e.value).lower()
