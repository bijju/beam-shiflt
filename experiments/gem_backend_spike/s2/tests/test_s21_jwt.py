"""M2C-S2.1: legacy-JWT-secret exposure on the local stack, what it can and cannot do after the session-validity check."""
import json
import time

import httpx

import lib
import lib21 as L
from lib import dbval, fn, rpc, signup, wallet


def _env(container):
    r = L.docker("inspect", container, "--format", "{{range .Config.Env}}{{println .}}{{end}}")
    return dict(l.split("=", 1) for l in r.stdout.splitlines() if "=" in l)


def test_signing_configuration_facts():
    auth, rest = _env("supabase_auth_s2"), _env("supabase_rest_s2")
    jwks = httpx.get(f"{lib.BASE}/auth/v1/.well-known/jwks.json", headers={"apikey": lib.PUB}, timeout=10).json()
    u = signup()
    hdr = json.loads(L.b64d(u["access"].split(".")[0]))
    pgrst = json.loads(rest["PGRST_JWT_SECRET"])
    m = {"auth_valid_methods": auth.get("GOTRUE_JWT_VALID_METHODS"), "issued_token_alg": hdr["alg"], "issued_token_has_kid": "kid" in hdr,
         "jwks_alg_list": [k.get("alg") for k in jwks["keys"]], "jwks_exposes_private_or_symmetric_material":
             any(("d" in k) or k.get("kty") == "oct" for k in jwks["keys"]),
         "postgrest_trusts_symmetric_legacy_key": any(k.get("kty") == "oct" for k in pgrst["keys"]),
         "postgrest_trusts_es256_key": any(k.get("alg") == "ES256" for k in pgrst["keys"])}
    lib.record("jwt_config", m)
    assert hdr["alg"] == "ES256" and not m["jwks_exposes_private_or_symmetric_material"]
    assert m["postgrest_trusts_symmetric_legacy_key"]          # documented local state: legacy secret still trusted (finding F4)


def _forged(sub, **extra):
    p = {"sub": sub, "role": "authenticated", "aud": "authenticated", "exp": int(time.time()) + 600, "iss": "http://127.0.0.1:54321/auth/v1"}
    p.update(extra)
    return L.forge_hs256(p)


def test_legacy_secret_forgery_reads_but_can_no_longer_mutate():
    victim = signup()
    rpc("claim_level_reward", {"p_key": "p|1|3"}, token=victim["access"])
    before = wallet(victim)
    forged = _forged(victim["uid"])                             # attacker who knows the (public, local) legacy secret
    rd = rpc("get_wallet", token=forged)
    lib.record("forged_legacy_token_can_read_wallet_locally", rd.status_code == 200 and rd.json() == before)
    for name, body in (("spend_gems", {"p_key": "f1", "p_reason": "hint"}), ("claim_level_reward", {"p_key": "p|7|3"})):
        x = rpc(name, body, token=forged)
        assert x.status_code in (401, 403) and "SESSION_REQUIRED" in x.text, (name, x.status_code, x.text)
    assert wallet(victim) == before
    # Edge functions ask Auth itself, which looks the session up too
    assert fn("recovery", {"action": "issue"}, token=forged).status_code == 401
    assert lib.purchase(victim, product="beamshift_gems_100")[0].status_code == 200       # sanity: the real token still works
    lib.record("forged_legacy_token_edge_issue_status", fn("recovery", {"action": "issue"}, token=forged).status_code)


def test_residual_forgery_needs_secret_AND_the_victims_live_session_id():
    a, b = signup(), signup()
    for k in ("p|1|3", "p|2|3"):
        rpc("claim_level_reward", {"p_key": k}, token=b["access"])
    sid = L.claims(b["access"])["session_id"]
    wrong_user = _forged(a["uid"], session_id=sid)              # session of another user -> refused
    assert rpc("spend_gems", {"p_key": "r1", "p_reason": "hint"}, token=wrong_user).status_code in (401, 403)
    random_sid = _forged(b["uid"], session_id="00000000-0000-4000-8000-000000000000")
    assert rpc("spend_gems", {"p_key": "r2", "p_reason": "hint"}, token=random_sid).status_code in (401, 403)
    with_real = _forged(b["uid"], session_id=sid)               # LOCAL-ONLY residual: secret known + session id known
    ok = rpc("spend_gems", {"p_key": "r3", "p_reason": "hint"}, token=with_real).status_code == 200
    lib.record("forged_legacy_token_with_victims_real_session_id_can_mutate_locally", ok)
    L.logout(b)
    assert rpc("spend_gems", {"p_key": "r4", "p_reason": "hint"}, token=with_real).status_code in (401, 403)   # revocation still bites


def test_anon_and_service_keys_and_alg_tricks_do_not_reach_the_wallet():
    u = signup()
    legacy_anon = httpx.get  # noqa
    for tok in (lib.PUB, lib.SECRET, L.forge_hs256({"sub": u["uid"], "role": "authenticated", "exp": int(time.time()) + 60},
                                                   secret="wrong-secret-wrong-secret-wrong-secret-xx"),
                L.forge_hs256({"sub": u["uid"], "role": "authenticated", "exp": int(time.time()) + 60}, header={"alg": "none", "typ": "JWT"}),
                L.forge_hs256({"sub": u["uid"], "role": "authenticated", "exp": int(time.time()) - 60})):
        r = rpc("get_wallet", token=tok if tok.count(".") == 2 else None, key=tok if tok.count(".") != 2 else lib.PUB)
        assert r.status_code in (401, 403) or r.json() is None, (tok[:20], r.status_code, r.text)
        assert rpc("spend_gems", {"p_key": "t", "p_reason": "hint"}, token=tok if tok.count(".") == 2 else None,
                   key=tok if tok.count(".") != 2 else lib.PUB).status_code != 200
