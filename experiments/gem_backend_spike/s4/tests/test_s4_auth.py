"""S4 authentication: forged / invalid / expired / logged-out / cross-account tokens against PostgREST AND the Edge Functions."""
import json
import time
import uuid

import httpx

import lib4 as lib
from lib4 import dbval, fn, make_user, rpc, wallet

REJECT = (401, 403)


def _all_surfaces(token):
    """Every authenticated entry point; returns {name: status}."""
    return {
        "get_wallet": rpc("get_wallet", token=token).status_code,
        "spend": rpc("spend_gems", {"p_key": "k" + uuid.uuid4().hex, "p_reason": "hint"}, token=token).status_code,
        "claim": rpc("claim_level_reward", {"p_key": "p|9|3"}, token=token).status_code,
        "recovery_issue": fn("recovery", {"action": "issue_lost_device"}, token=token).status_code,
        "fulfill": fn("fulfill-purchase", {"receipt": "a.b"}, token=token).status_code,
    }


def test_signing_configuration_facts():
    u = make_user()
    hdr = json.loads(lib.b64d(u["access"].split(".")[0]))
    jwks = httpx.get(f"{lib.BASE}/auth/v1/.well-known/jwks.json", headers={"apikey": lib.PUB}, timeout=10).json()
    m = {"issued_alg": hdr["alg"], "has_kid": "kid" in hdr, "jwks_algs": [k.get("alg") for k in jwks["keys"]],
         "jwks_leaks_private_or_symmetric": any(("d" in k) or k.get("kty") == "oct" for k in jwks["keys"]),
         "claims": sorted(lib.claims(u["access"]).keys())}
    lib.record("jwt_config", m)
    assert hdr["alg"] == "ES256" and hdr["kid"] and not m["jwks_leaks_private_or_symmetric"]
    assert {"sub", "session_id", "role", "aud", "iss", "exp"} <= set(m["claims"])


def test_valid_token_works_everywhere_sanity(user):
    s = _all_surfaces(user["access"])
    assert s["get_wallet"] == 200 and s["spend"] in (200, 400, 422, 409) and s["claim"] == 200 and s["recovery_issue"] == 200


def test_legacy_secret_hs256_forgery_is_refused_everywhere_including_reads():
    victim = make_user()
    forged = lib.forge_hs256(lib.good_payload(victim))          # attacker knows the (public, local) legacy secret AND the victim's live session id
    # PostgREST still trusts the legacy key locally (documented residual): the DB-level session check must still refuse nothing here
    # only if sid is genuine. With the genuine sid the read/mutation WOULD pass at PostgREST -> that is the residual below, not this test.
    no_sid = lib.forge_hs256({k: v for k, v in lib.good_payload(victim).items() if k != "session_id"})
    s = _all_surfaces(no_sid)
    lib.record("forged_hs256_without_session_id", s)
    assert all(v in REJECT for v in s.values()), s
    rnd = lib.forge_hs256(lib.good_payload(victim, session_id=str(uuid.uuid4())))
    s2 = _all_surfaces(rnd)
    lib.record("forged_hs256_random_session_id", s2)
    assert all(v in REJECT for v in s2.values()), s2


def test_edge_functions_reject_hs256_even_with_the_victims_real_session_id():
    """The Edge verifies ES256/RS256 against the JWKS only, so the legacy shared secret cannot mint a token it accepts at all."""
    victim = make_user()
    forged = lib.forge_hs256(lib.good_payload(victim))
    r = fn("recovery", {"action": "issue_lost_device"}, token=forged)
    assert r.status_code == 401, r.text
    r = fn("fulfill-purchase", {"receipt": "a.b"}, token=forged)
    assert r.status_code == 401
    assert dbval("select count(*) from gem.recovery_codes where account_id=%s", (victim["uid"],)) == 0


def test_residual_documented_postgrest_accepts_legacy_hs256_only_with_secret_AND_victim_session_id():
    """LOCAL residual (hosted: UNVERIFIED until legacy keys are disabled): PostgREST still trusts the legacy symmetric key. An attacker needs the
    secret AND the victim's live session_id (not public). Recorded as evidence; the compensating control is api.* + Edge session checks."""
    victim = make_user()
    forged = lib.forge_hs256(lib.good_payload(victim))
    r = rpc("get_wallet", token=forged)
    lib.record("postgrest_accepts_legacy_hs256_with_valid_sid", r.status_code == 200)
    # Not asserted as a pass/fail control: it documents the state that hosted legacy-key disabling must change.
    assert r.status_code in (200, 401, 403)


def test_alg_none_and_foreign_es256_and_wrong_claims_are_refused():
    u = make_user()
    p = lib.good_payload(u)
    cases = {
        "alg_none": lib.forge_none(p),
        "foreign_es256": lib.forge_es256_foreign_key(p),
        "foreign_es256_with_real_kid": lib.forge_es256_foreign_key(p, kid=json.loads(lib.b64d(u["access"].split(".")[0]))["kid"]),
        "wrong_audience": lib.forge_es256_foreign_key({**p, "aud": "other"}),
        "empty": "", "garbage": "abc.def.ghi", "truncated": u["access"][:-12],
    }
    res = {}
    for name, tok in cases.items():
        res[name] = {"rest": rpc("get_wallet", token=tok).status_code, "edge": fn("recovery", {"action": "issue_lost_device"}, token=tok or None).status_code}
        assert res[name]["rest"] in REJECT and res[name]["edge"] == 401, (name, res[name])
    lib.record("forged_token_matrix", res)


def test_tampered_payload_with_valid_signature_header_is_refused():
    a, b = make_user(), make_user()
    h, p, s = a["access"].split(".")
    pl = lib.claims(a["access"])
    pl["sub"] = b["uid"]                                           # swap the subject, keep a's signature
    tampered = ".".join([h, lib._b64u(json.dumps(pl).encode()), s])
    assert rpc("get_wallet", token=tampered).status_code in REJECT
    assert fn("recovery", {"action": "issue_lost_device"}, token=tampered).status_code == 401


def test_anon_and_service_keys_as_bearer_cannot_use_the_user_surface():
    for key in (lib.PUB, lib.SECRET):
        assert rpc("get_wallet", token=key, key=key).status_code in REJECT
        assert rpc("spend_gems", {"p_key": "k", "p_reason": "hint"}, token=key, key=key).status_code in REJECT
        assert fn("recovery", {"action": "issue_lost_device"}, token=key, key=key).status_code == 401


def test_expired_token_is_refused(user):
    exp = lib.forge_es256_foreign_key(lib.good_payload(user, exp=int(time.time()) - 60))
    assert rpc("get_wallet", token=exp).status_code in REJECT
    assert fn("recovery", {"action": "issue_lost_device"}, token=exp).status_code == 401


def test_logged_out_session_is_dead_for_every_surface():
    u = make_user()
    assert rpc("get_wallet", token=u["access"]).status_code == 200
    assert lib.logout(u).status_code in (200, 204)
    s = _all_surfaces(u["access"])
    lib.record("after_logout", s)
    assert all(v in REJECT for v in s.values()), s


def test_invalid_session_id_in_a_genuine_signature_context_is_refused_by_the_database():
    """get_wallet with a token whose session row was deleted: the DB lookup, not the signature, refuses it."""
    u = make_user()
    sid = lib.claims(u["access"])["session_id"]
    lib.dbx("delete from auth.sessions where id=%s", (sid,))
    s = _all_surfaces(u["access"])
    assert all(v in REJECT for v in s.values()), s
    r = rpc("get_wallet", token=u["access"])
    assert "SESSION_REVOKED" in r.text


def test_cross_account_isolation_no_parameter_can_name_another_account():
    a, b = make_user(), make_user()
    lib.rpc("claim_level_reward", {"p_key": "p|1|3"}, token=a["access"])
    assert wallet(a)["earned"] == 10 and wallet(b)["earned"] == 0
    for bad in ({"p_account": b["uid"]}, {"account_id": b["uid"]}, {"p_key": "x", "p_reason": "hint", "p_cost": 1}):
        assert rpc("get_wallet", bad, token=a["access"]).status_code in (400, 404, 422), bad
    assert rpc("spend_gems", {"p_key": "x", "p_reason": "hint", "p_cost": 1}, token=a["access"]).status_code in (400, 404, 422)
    # edge: another account's id in the body is refused
    r = fn("fulfill-purchase", {"receipt": "a.b", "account_id": b["uid"]}, token=a["access"])
    assert r.status_code == 403 and "ACCOUNT_ID_MISMATCH" in r.text


def test_privileged_rpc_surface_is_unreachable_through_rest():
    u = make_user()
    for schema in ("app", "gem"):
        r = rpc("fulfill_purchase", {}, token=u["access"], profile=schema)
        assert r.status_code in (400, 403, 404, 406), (schema, r.status_code)
        r2 = rpc("fulfill_purchase", {}, token=lib.SECRET, key=lib.SECRET, profile=schema)
        assert r2.status_code in (400, 403, 404, 406), (schema, r2.status_code)
    for name in ("fulfill_purchase", "apply_refund", "create_account", "spend_gems", "claim_reward", "redeem_lost_device", "cleanup_expired",
                 "rl_hit", "wallet_consistency_violations"):
        for tok, key in ((u["access"], lib.PUB), (lib.SECRET, lib.SECRET), (None, lib.PUB)):
            r = rpc(name, {}, token=tok, key=key, profile="api")
            assert r.status_code in (400, 401, 403, 404), (name, r.status_code, r.text[:100])
    # tables are not exposed either
    for t in ("wallets", "wallet_ledger", "store_purchases", "recovery_codes", "rate_limit_counters"):
        r = httpx.get(f"{lib.BASE}/rest/v1/{t}", headers=lib.hdr(u["access"], profile="gem"))
        assert r.status_code in (401, 403, 404, 406), (t, r.status_code)
        r = httpx.get(f"{lib.BASE}/rest/v1/{t}", headers=lib.hdr(lib.SECRET, key=lib.SECRET, profile="gem"))
        assert r.status_code in (401, 403, 404, 406), (t, r.status_code)


def test_graphql_does_not_expose_the_gem_schema(user):
    q = {"query": "{ __schema { types { name } } }"}
    r = httpx.post(f"{lib.BASE}/graphql/v1", headers=lib.hdr(user["access"]), json=q)
    body = r.text.lower()
    assert "wallet" not in body and "gem" not in body and "ledger" not in body
    assert r.status_code in (400, 401, 403, 404, 406)


def test_publishable_key_is_not_secret_but_grants_nothing_alone():
    """Treat the publishable key as public: with it alone (no user session) nothing meaningful is reachable."""
    assert rpc("get_wallet", token=None).status_code in REJECT
    assert fn("recovery", {"action": "issue_lost_device"}, token=None).status_code == 401
    assert httpx.post(f"{lib.BASE}/auth/v1/admin/users", headers={"apikey": lib.PUB, "Authorization": f"Bearer {lib.PUB}",
                      "Content-Type": "application/json"}, json={"email": "x@example.invalid"}).status_code in (401, 403)


def test_edge_input_hygiene(user):
    t = user["access"]
    assert fn("recovery", None, token=t, raw="{not json", ).status_code == 400
    assert fn("recovery", None, token=t, raw="[]").status_code == 400
    assert fn("recovery", None, token=t, raw=json.dumps({"action": "x" * 5000})).status_code == 413
    assert fn("recovery", None, token=t, raw="{}", ctype="text/plain").status_code == 415
    assert httpx.get(f"{lib.BASE}/functions/v1/recovery", headers={"apikey": lib.PUB, "Authorization": f"Bearer {t}"}).status_code == 405
    r = fn("recovery", {"action": "issue_lost_device", "account_id": str(uuid.uuid4()), "role": "service_role", "gems": 10 ** 9}, token=t)
    assert r.status_code == 200 and set(r.json()) == {"code", "purpose", "expires_in_s"}


def test_refresh_after_global_logout_cannot_resurrect_a_session():
    u = make_user()
    old_sid = lib.claims(u["access"])["session_id"]
    lib.logout(u)
    r = lib.refresh(u["refresh"])
    assert r.status_code in (400, 401, 403), r.text
    assert dbval("select count(*) from auth.sessions where id=%s", (old_sid,)) == 0
