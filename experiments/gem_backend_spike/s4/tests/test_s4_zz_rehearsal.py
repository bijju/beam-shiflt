"""S4 deployment rehearsal: rollback + reapplication of the migration set on a disposable local database (synthetic data only).
Runs LAST (zz): it drops and recreates every gem object, so earlier-created test users lose their wallets by design."""
import pathlib
import subprocess
import sys

import lib4 as lib
from lib4 import dbq, dbval, make_user, purchase, rpc, wallet

ROOT = lib.ROOT
MIGS = sorted((ROOT / "supabase" / "migrations").glob("*.sql"))
DOWN = (ROOT / "rollback" / "s4_down.sql").read_text()


def run_sql(text):
    with lib.db(autocommit=True) as c:
        c.execute(text)


def objects():
    return {"schemas": [r[0] for r in dbq("select nspname from pg_namespace where nspname in ('gem','app','api') order by 1")],
            "role": dbval("select count(*) from pg_roles where rolname='gem_edge'"),
            "auth_triggers": dbval("select count(*) from pg_trigger where tgname in ('on_auth_user_created','on_auth_user_deleted') and not tgisinternal")}


def reprovision():
    out = subprocess.run([sys.executable, "-I", str(ROOT / "tools" / "provision_local.py"), "--keep"], capture_output=True, text=True, timeout=60)
    assert out.returncode == 0, out.stderr


def test_rollback_removes_every_object_and_reapplication_restores_a_working_service():
    assert objects() == {"schemas": ["api", "app", "gem"], "role": 1, "auth_triggers": 2}
    run_sql(DOWN)
    assert objects() == {"schemas": [], "role": 0, "auth_triggers": 0}, "rollback must leave no gem object behind"
    assert dbval("select count(*) from auth.users") > 0, "Auth data is untouched by the gem rollback"
    for m in MIGS:                                        # reapplication in file order, each as its own script
        run_sql(m.read_text(encoding="utf-8"))
    assert objects() == {"schemas": ["api", "app", "gem"], "role": 1, "auth_triggers": 2}
    assert dbval("select rolcanlogin from pg_roles where rolname='gem_edge'") is False, "the migration re-creates the role NOLOGIN with no password"
    reprovision()                                         # the un-versioned owner step
    lib.reset_limits()
    u = make_user()                                       # trigger provisions the wallet again
    import time
    for attempt in range(8):                              # first requests after the role was recreated may hit dead pooled connections
        r = purchase(u, product="beamshift_gems_100")[0]
        if r.status_code == 200:
            break
        lib.record("rehearsal_first_requests_after_reapply", f"attempt {attempt}: {r.status_code}")
        time.sleep(1)
    assert r.status_code == 200 and wallet(u)["purchased"] == 100
    assert rpc("spend_gems", {"p_key": "rehearsal", "p_reason": "hint"}, token=u["access"]).status_code == 200
    assert lib.violations() == []


def test_applying_the_set_twice_fails_cleanly_and_changes_nothing():
    snap = dbval("select count(*) from gem.wallets"), dbval("select count(*) from gem.products")
    try:
        run_sql(MIGS[0].read_text(encoding="utf-8"))
        raise AssertionError("re-applying the core migration must fail (forward-only, non-idempotent by design)")
    except AssertionError:
        raise
    except Exception as e:
        assert "already exists" in str(e)
    assert (dbval("select count(*) from gem.wallets"), dbval("select count(*) from gem.products")) == snap


def test_grants_audit_still_holds_after_reapplication():
    import test_s4_package as pkg
    pkg.test_execute_grants_are_exactly_the_reviewed_set()
    pkg.test_no_api_or_edge_role_has_any_table_or_sequence_privilege()
    pkg.test_rls_is_enabled_on_every_gem_table_and_there_are_no_policies()
    pkg.test_every_security_definer_function_pins_search_path_and_is_owned_by_the_migration_role()
