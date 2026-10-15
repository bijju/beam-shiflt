"""S4 sign-up security: every direct Auth registration path is closed, register-device is the only door, and it is independently limited.
LOCAL proof only. Hosted gateway behaviour (headers, Auth rate limits, config) is UNVERIFIED and listed in the Auth/security doc."""
import re
import uuid

import httpx

import lib4 as lib
from lib4 import dbq, dbval, register

H = {"apikey": lib.PUB, "Content-Type": "application/json"}
CLOSED = (400, 401, 403, 404, 405, 422)


def _post(path, body=None, headers=None, key=lib.PUB):
    return httpx.post(f"{lib.BASE}{path}", headers=headers or {"apikey": key, "Content-Type": "application/json"}, json=body if body is not None else {}, timeout=20)


def test_direct_auth_signup_paths_are_closed_and_create_no_user():
    before = lib.user_count()
    em = f"{uuid.uuid4()}@example.invalid"
    attempts = {
        "anonymous_signup": _post("/auth/v1/signup", {}),
        "email_signup": _post("/auth/v1/signup", {"email": em, "password": "Abcdef123456!"}),
        "phone_signup": _post("/auth/v1/signup", {"phone": "+15555550100", "password": "Abcdef123456!"}),
        "password_login_guess": _post("/auth/v1/token?grant_type=password", {"email": em, "password": "Abcdef123456!"}),
        "otp_create_user": _post("/auth/v1/otp", {"email": em, "create_user": True}),
        "otp_default": _post("/auth/v1/otp", {"email": em}),
        "magiclink": _post("/auth/v1/magiclink", {"email": em}),
        "phone_otp": _post("/auth/v1/otp", {"phone": "+15555550101", "create_user": True}),
        "id_token_apple": _post("/auth/v1/token?grant_type=id_token", {"provider": "apple", "id_token": "x.y.z"}),
        "pkce_grant": _post("/auth/v1/token?grant_type=pkce", {"auth_code": "x", "code_verifier": "y"}),
        "web3_grant": _post("/auth/v1/token?grant_type=web3", {"chain": "solana", "message": "x", "signature": "y"}),
        "verify_random_token": _post("/auth/v1/verify", {"type": "signup", "token_hash": "x" * 40}),
        "sso": _post("/auth/v1/sso", {"domain": "example.invalid"}),
    }
    codes = {k: v.status_code for k, v in attempts.items()}
    lib.record("signup_bypass_status", codes)
    assert all(c in CLOSED for c in codes.values()), codes
    assert lib.user_count() == before, "a direct Auth path created an auth.users row"
    # oauth authorize redirect for an unconfigured provider
    r = httpx.get(f"{lib.BASE}/auth/v1/authorize?provider=apple", headers={"apikey": lib.PUB}, follow_redirects=False, timeout=20)
    assert r.status_code in CLOSED or r.status_code in (302, 303) and "error" in r.headers.get("location", "").lower(), (r.status_code, r.headers.get("location"))
    assert lib.user_count() == before


def test_recover_endpoint_reveals_nothing_and_creates_nothing():
    before = lib.user_count()
    r = _post("/auth/v1/recover", {"email": f"{uuid.uuid4()}@example.invalid"})
    lib.record("recover_unknown_email_status", r.status_code)
    assert r.status_code in (200, 400, 429)
    assert lib.user_count() == before
    # existing device user: still generic; the synthetic address is undeliverable and never shown
    u = lib.make_user()
    r2 = _post("/auth/v1/recover", {"email": u["email"]})
    assert r2.status_code in (200, 400, 429) and u["email"] not in r2.text


def test_admin_endpoints_need_the_secret_key():
    u = lib.make_user()
    before = lib.user_count()
    for who, h in (("publishable", {"apikey": lib.PUB, "Authorization": f"Bearer {lib.PUB}"}),
                   ("user_jwt", {"apikey": lib.PUB, "Authorization": f"Bearer {u['access']}"}),
                   ("no_auth", {"apikey": lib.PUB})):
        h = {**h, "Content-Type": "application/json"}
        for method, path, body in (("POST", "/auth/v1/admin/users", {"email": f"{uuid.uuid4()}@x.invalid", "password": "Abcdef123456!"}),
                                   ("GET", "/auth/v1/admin/users", None), ("POST", "/auth/v1/invite", {"email": f"{uuid.uuid4()}@x.invalid"}),
                                   ("POST", "/auth/v1/admin/generate_link", {"type": "magiclink", "email": u["email"]}),
                                   ("DELETE", f"/auth/v1/admin/users/{u['uid']}", None), ("PUT", f"/auth/v1/admin/users/{u['uid']}", {"email": "z@z.invalid"})):
            r = httpx.request(method, f"{lib.BASE}{path}", headers=h, json=body, timeout=20)
            assert r.status_code in (401, 403, 404, 405), (who, method, path, r.status_code, r.text[:80])
    assert lib.user_count() == before
    assert lib.dbval("select count(*) from auth.users where id=%s", (u["uid"],)) == 1


def test_register_device_is_the_door_and_returns_only_session_material(clean_limits):
    r = register(body={"email": "attacker@example.com", "password": "pw", "id": str(uuid.uuid4()), "role": "service_role", "is_anonymous": False})
    assert r.status_code == 200, r.text
    j = r.json()
    assert set(j) == {"access_token", "refresh_token", "expires_in", "user"} and set(j["user"]) == {"id"}
    assert "password" not in r.text.lower()
    email = dbval("select email from auth.users where id=%s", (j["user"]["id"],))
    assert re.fullmatch(r"[0-9a-f-]{36}@device\.invalid", email) and email != "attacker@example.com"
    assert dbval("select role from auth.users where id=%s", (j["user"]["id"],)) in (None, "authenticated")
    assert dbval("select kind from gem.accounts where id=%s", (j["user"]["id"],)) == "anonymous"
    assert dbval("select count(*) from gem.wallets where account_id=%s", (j["user"]["id"],)) == 1
    assert lib.rpc("get_wallet", token=j["access_token"]).status_code == 200
    assert r.headers.get("cache-control") == "no-store"


def test_register_device_rejects_non_json_and_oversized(clean_limits):
    assert lib.fn("register-device", raw="x" * 3000).status_code == 413
    assert lib.fn("register-device", raw="{}", ctype="text/plain").status_code == 415
    assert httpx.get(f"{lib.BASE}/functions/v1/register-device", headers={"apikey": lib.PUB}).status_code == 405
    assert lib.dbval("select count(*) from gem.rate_limit_counters") == 0, "rejected requests must not consume the limiter"


def test_concurrent_registrations_are_exact_per_origin_and_forged_headers_change_nothing(clean_limits):
    before = lib.user_count()
    def forged(i):
        return [{"x-forwarded-for": f"203.0.113.{i}"}, {"x-forwarded-for": f"198.51.100.{i}, 192.0.2.{i}", "x-real-ip": f"10.9.9.{i}"},
                {"forwarded": f"for=203.0.113.{i}", "cf-connecting-ip": f"203.0.113.{i}", "true-client-ip": f"203.0.113.{i}"}][i % 3]
    out = lib.run_parallel(30, lambda i: register(extra=forged(i)).status_code)
    sts = sorted(v for k, v in out if k == "ok")
    lib.record("register_30way_forged_headers", {"200": sts.count(200), "429": sts.count(429)})
    assert sts.count(200) == 10 and sts.count(429) == 20, sts           # the gateway-set hop is the key: every request is one origin
    assert lib.user_count() - before == 10, "denied requests must create no user"
    subs = dbq("select subject from gem.rate_limit_counters where dimension='signup_origin'")
    assert len(subs) == 1, subs
    assert dbval("select hits from gem.rate_limit_counters where dimension='signup_origin'") == 10
    assert dbval("select hits from gem.rate_limit_counters where dimension='signup_global'") == 10


def test_denied_request_carries_retry_after_and_does_not_extend_the_window(clean_limits):
    for _ in range(10):
        assert register().status_code == 200
    ws = dbval("select window_start from gem.rate_limit_counters where dimension='signup_origin'")
    r = register()
    assert r.status_code == 429 and int(r.headers["retry-after"]) > 0 and r.json()["reason"] == "origin_limit"
    for _ in range(5):
        register()
    assert dbval("select window_start from gem.rate_limit_counters where dimension='signup_origin'") == ws
    assert dbval("select hits from gem.rate_limit_counters where dimension='signup_origin'") == 10


def test_replayed_identical_registration_requests_each_count_and_cannot_exceed_the_limit(clean_limits):
    body = {"install": "same", "nonce": "replay"}
    out = [register(body=body, extra={"x-install-id": "11111111-1111-4111-8111-111111111111"}).status_code for _ in range(8)]
    # install-id dimension (soft device control) is 5/day
    assert out.count(200) == 5 and out.count(429) == 3, out
    assert lib.user_count() >= 5


def test_install_id_is_only_a_soft_dimension_and_trivially_resettable(clean_limits):
    """Documented weakness: a client-chosen random id is forgeable. Rotating it bypasses the DEVICE dimension but never the origin one."""
    sts = [register(extra={"x-install-id": str(uuid.uuid4())}).status_code for _ in range(12)]
    assert sts.count(200) == 10 and sts.count(429) == 2, sts
    assert register(extra={"x-install-id": "not-a-uuid"}).status_code == 429       # invalid id is ignored (not an error, not a bypass)


def test_sign_up_gate_fails_closed_when_the_limiter_is_unavailable(clean_limits):
    before = lib.user_count()
    with lib.fault("rlc", "gem.rate_limit_counters"):
        r = register()
    assert r.status_code == 503 and "UNAVAILABLE" in r.text
    assert lib.user_count() == before, "no account may be created while the gate cannot count"
    assert register().status_code == 200


def test_global_limit_trips_across_origins(clean_limits):
    lib.dbx("select app.rl_hit('signup_global','*',300,3600,true,299)")        # 299 of 300 consumed by other origins
    assert register().status_code == 200
    r = register()
    assert r.status_code == 429 and r.json()["reason"] == "global_limit"


def test_gate_function_is_atomic_across_dimensions_directly(clean_limits):
    """40 concurrent gate calls from 40 distinct origins against a global limit of 25 -> exactly 25 allowed (no over-admission)."""
    def one(i):
        with lib.db() as c:
            r = c.execute("select app.signup_gate(%s, null, 10, 5, 25, 3600, 86400)", (f"o1:{i:064x}",)).fetchone()[0]
            c.commit()
            return r["allowed"]
    out = lib.run_parallel(40, one)
    allowed = sum(1 for k, v in out if k == "ok" and v)
    assert allowed == 25 and not [x for x in out if x[0] == "exc"], out
