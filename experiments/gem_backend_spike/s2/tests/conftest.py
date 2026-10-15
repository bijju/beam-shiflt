import os
import pytest

import lib


@pytest.fixture(scope="session", autouse=True)
def stack_ready():
    assert lib.wait_http(f"{lib.BASE}/auth/v1/health", {"apikey": lib.PUB}, 30), "auth not up (supabase start)"
    if os.environ.get("S21_LOCKDOWN") == "1":     # public sign-up is closed in the lockdown phase: probe an Edge function without a user
        assert lib.wait_http(f"{lib.BASE}/functions/v1/probe-headers", {"apikey": lib.PUB}, 60), "edge functions not served"
        yield
        lib.write_metrics()
        return
    r = lib.fn("recovery", {}, token=lib.signup()["access"])
    assert r.status_code in (200, 400), f"edge functions not served (supabase functions serve): {r.status_code} {r.text}"
    yield
    lib.write_metrics()


@pytest.fixture
def user():
    return lib.signup()


@pytest.fixture
def clean_recovery_attempts():
    """Recovery rate limiting is per origin IP and every test runs from the same IP; isolate tests from each other."""
    with lib.db() as c:
        c.execute("delete from gem.recovery_attempts")
        c.commit()
    yield


@pytest.fixture(scope="module", autouse=True)
def api_query_ready():
    """Explicit readiness gate (S2.1): after a DB restart PostgREST can answer /rest/v1/ before its pool reconnects
    (PGRST001 "no connection to the server"). Poll a real query, bounded, instead of sleeping."""
    if os.environ.get("S21_LOCKDOWN") == "1":
        return
    import time
    t0 = time.time()
    while time.time() - t0 < 60:
        try:
            u = lib.signup()
            if lib.rpc("get_wallet", token=u["access"]).status_code == 200:
                return
        except Exception:
            pass
        time.sleep(1)
    raise AssertionError("PostgREST never answered a real query within 60 s")
