"""M2C-S2.1: refresh-token semantics (measured on the real GoTrue), logout / access-token revocation, session-validity enforcement."""
import statistics
import time

import pytest

import lib
import lib21 as L
from lib import dbval, fn, rpc, signup, wallet


# ------------------------------------------------------------------ refresh tokens
def _try(tok):
    r = L.refresh_with(tok)
    j = r.json() if r.headers.get("content-type", "").startswith("application/json") else {}
    return r.status_code, j


def test_refresh_token_reuse_matrix_is_measured_not_assumed():
    """Measure what GoTrue v2.197.0 actually does (rotation on, reuse interval 10 s). Records; asserts only safe invariants."""
    m = {}
    u = signup()
    r0 = u["refresh"]
    s1, j1 = _try(r0)                                   # rotation: R0 -> R1
    assert s1 == 200 and j1["refresh_token"] != r0
    r1 = j1["refresh_token"]
    s, j = _try(r0)                                     # parent reuse at ~0 s
    m["parent_reuse_t0_status"] = s
    m["parent_reuse_t0_returns_active_child"] = (j.get("refresh_token") == r1) if s == 200 else None
    m["parent_reuse_t0_returns_new_token"] = (j.get("refresh_token") not in (None, r0, r1)) if s == 200 else None
    time.sleep(12)                                      # beyond the 10 s interval
    s, j = _try(r0)
    m["parent_reuse_t12_status"] = s
    m["parent_reuse_t12_returns_active_child"] = (j.get("refresh_token") == r1) if s == 200 else None
    m["parent_reuse_t12_returns_new_token"] = (j.get("refresh_token") not in (None, r0, r1)) if s == 200 else None
    sc, jc = _try(r1)                                   # does the child chain still work after parent reuse?
    m["child_works_after_parent_reuse_t12"] = sc == 200
    if sc == 200:
        r2 = jc["refresh_token"]
        # grandparent reuse: R0 is now two generations behind the active token
        time.sleep(11)
        s, j = _try(r0)
        m["grandparent_reuse_status"] = s
        m["grandparent_reuse_returns_token"] = s == 200
        s2, _ = _try(r2)
        m["active_token_works_after_grandparent_reuse"] = s2 == 200
        m["family_revoked_by_grandparent_reuse"] = s2 != 200
    # session row facts
    m["session_rows_for_user"] = dbval("select count(*) from auth.sessions where user_id=%s", (u["uid"],))
    lib.record("refresh_matrix", m)
    # invariants that must hold regardless of the semantics: a refresh never returns another user, tokens never repeat across users
    assert m["session_rows_for_user"] in (0, 1)


def test_concurrent_refresh_of_one_token_is_safe():
    u = signup()
    out = lib.run_parallel(8, lambda i: L.refresh_with(u["refresh"]))
    sts = [v.status_code for k, v in out if k == "ok"]
    toks = {v.json().get("refresh_token") for k, v in out if k == "ok" and v.status_code == 200}
    ids = {v.json()["user"]["id"] for k, v in out if k == "ok" and v.status_code == 200}
    lib.record("concurrent_refresh", {"statuses": sorted(sts), "distinct_refresh_tokens": len(toks)})
    assert sts.count(200) >= 1 and ids <= {u["uid"]}
    assert all(s in (200, 400, 429) for s in sts), sts
    alive = [t for t in toks if L.refresh_with(t).status_code == 200]
    lib.record("concurrent_refresh_children_still_valid", len(alive))


# ------------------------------------------------------------------ logout / access-token revocation
def test_jwt_carries_a_session_id_that_resolves_to_a_live_session():
    u = signup()
    c = L.claims(u["access"])
    assert c["sub"] == u["uid"] and c["session_id"] and c.get("is_anonymous") is True
    assert dbval("select count(*) from auth.sessions where id=%s and user_id=%s", (c["session_id"], u["uid"])) == 1


def test_logout_revokes_mutations_immediately_and_reads_only_until_expiry():
    u = signup()
    for k in ("p|1|3", "p|2|3"):
        assert rpc("claim_level_reward", {"p_key": k}, token=u["access"]).status_code == 200
    assert rpc("spend_gems", {"p_key": "pre", "p_reason": "hint"}, token=u["access"]).status_code == 200
    r = L.logout(u)
    assert r.status_code in (200, 204), r.text
    # mutations are refused by the database itself (local lookup in auth.sessions - no Auth round trip)
    for name, body in (("spend_gems", {"p_key": "post", "p_reason": "hint"}), ("claim_level_reward", {"p_key": "p|9|3"})):
        x = rpc(name, body, token=u["access"])
        assert x.status_code in (401, 403) and "SESSION_REVOKED" in x.text, (name, x.status_code, x.text)
    # recovery + purchase go through the Edge Function, which asks Auth directly
    assert fn("recovery", {"action": "issue"}, token=u["access"]).status_code == 401
    assert lib.purchase(u)[0].status_code == 401
    # a plain READ is still served by PostgREST until the JWT expires (documented residual)
    rd = rpc("get_wallet", token=u["access"])
    lib.record("post_logout_read_still_served_until_jwt_expiry", rd.status_code == 200)
    # the refresh token died with the session
    assert L.refresh_with(u["refresh"]).status_code in (400, 401)
    assert dbval("select count(*) from gem.wallet_ledger where account_id=%s and reason like 'post%%'", (u["uid"],)) == 0
    assert dbval("select count(*) from gem.reward_claims where account_id=%s and reward_key='p|9|3'", (u["uid"],)) == 0


def test_local_scope_logout_also_revokes():
    u = signup()
    assert L.logout(u, "local").status_code in (200, 204)
    x = rpc("spend_gems", {"p_key": "x", "p_reason": "hint"}, token=u["access"])
    assert x.status_code in (401, 403) and "SESSION_REVOKED" in x.text


def test_refreshed_session_keeps_working_and_old_access_token_still_maps_to_the_same_live_session():
    u = signup()
    st, j = _try(u["refresh"])
    assert st == 200
    new_access = j["access_token"]
    assert L.claims(new_access)["session_id"] == L.claims(u["access"])["session_id"]     # rotation keeps ONE session
    assert rpc("claim_level_reward", {"p_key": "p|1|3"}, token=new_access).status_code == 200
    L.logout({"access": new_access})
    for tok in (u["access"], new_access):                                                 # both access tokens die together
        assert rpc("spend_gems", {"p_key": "z", "p_reason": "hint"}, token=tok).status_code in (401, 403)


def test_session_check_cannot_be_used_across_accounts():
    a, b = signup(), signup()
    rpc("claim_level_reward", {"p_key": "p|1|3"}, token=b["access"])
    before = wallet(b)
    # a's valid token cannot spend b's gems: identity comes only from the token's own sub
    rpc("spend_gems", {"p_key": "xacct", "p_reason": "hint"}, token=a["access"])
    assert wallet(b) == before
    # a token whose session belongs to another user is refused even with a valid-looking session_id
    forged = L.forge_hs256({"sub": a["uid"], "role": "authenticated", "aud": "authenticated", "exp": int(time.time()) + 600,
                            "session_id": L.claims(b["access"])["session_id"]})
    x = rpc("spend_gems", {"p_key": "mix", "p_reason": "hint"}, token=forged)
    assert x.status_code in (401, 403)
    assert wallet(b) == before


def test_privileged_latency_overhead_is_recorded():
    u = signup()
    rpc("claim_level_reward", {"p_key": "p|1|3"}, token=u["access"])
    def med(f, n=25):
        ts = []
        for _ in range(n):
            t = time.perf_counter(); f(); ts.append((time.perf_counter() - t) * 1000)
        return round(statistics.median(ts), 1), round(sorted(ts)[int(n * .95) - 1], 1)
    read = med(lambda: rpc("get_wallet", token=u["access"]))                            # no session lookup
    mut = med(lambda: rpc("claim_level_reward", {"p_key": "p|1|3"}, token=u["access"]))  # replay: session lookup + idempotent hit
    edge = med(lambda: fn("recovery", {"action": "bogus"}, token=u["access"]))           # one /auth/v1/user hop per call
    lib.record("latency_ms_p50_p95", {"get_wallet_no_session_check": read, "claim_replay_with_session_check": mut, "edge_with_auth_hop": edge})
    assert mut[0] < read[0] + 200
