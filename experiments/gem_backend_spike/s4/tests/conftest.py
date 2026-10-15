import time

import pytest

import lib4 as lib


@pytest.fixture(scope="session", autouse=True)
def stack_ready():
    assert lib.ENV, "run tools/provision_local.py first (generates the git-ignored functions/.env)"
    assert lib.wait_http(f"{lib.BASE}/auth/v1/health", {"apikey": lib.PUB}, 60), "auth not up (supabase start)"
    u = lib.make_user()
    r = lib.fn("recovery", {"action": "nope"}, token=u["access"])
    assert r.status_code == 400, f"edge functions not served (supabase functions serve --env-file ...): {r.status_code} {r.text}"
    yield
    lib.write_metrics()


@pytest.fixture
def user():
    return lib.make_user()


@pytest.fixture
def clean_limits():
    lib.reset_limits()
    yield
    lib.reset_limits()


@pytest.fixture(scope="module", autouse=True)
def api_query_ready():
    """After a DB restart PostgREST can answer before its pool reconnects: poll a REAL query, bounded, instead of sleeping."""
    t0 = time.time()
    while time.time() - t0 < 90:
        try:
            if lib.rpc("get_wallet", token=lib.make_user()["access"]).status_code == 200:
                return
        except Exception:
            pass
        time.sleep(1)
    raise AssertionError("PostgREST never answered a real query within 90 s")
