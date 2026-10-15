"""S4 package hygiene + privilege model: static scans of the deployable package and catalog audits of the database."""
import pathlib
import re

import lib4 as lib
from lib4 import dbq, dbval

ROOT = lib.ROOT
SUP = ROOT / "supabase"
MIG = sorted((SUP / "migrations").glob("*.sql"))
FUNCS = SUP / "functions"
ALLOWED_FUNCTIONS = {"register-device", "recovery", "fulfill-purchase", "_shared"}
RAW = {p: p.read_text(encoding="utf-8") for p in list(FUNCS.rglob("*.ts")) + MIG + [SUP / "config.toml"]}


def _code(p, t):
    """Executable text only: comments may legitimately NAME what the package removed."""
    if p.suffix == ".sql":
        return re.sub(r"--[^\n]*", "", t)
    if p.suffix == ".ts":
        return re.sub(r"(?<!:)//[^\n]*", "", re.sub(r"/[*][\s\S]*?[*]/", "", t))
    return t


SRC = {p: _code(p, t) for p, t in RAW.items()}


def _sql():
    return "\n".join(SRC[p] for p in MIG)


# ---------------- static: deployable package ----------------
def test_function_allow_list_has_no_diagnostic_endpoint():
    names = {p.name for p in FUNCS.iterdir() if p.is_dir()}
    assert names == ALLOWED_FUNCTIONS, names
    assert not any("probe" in n or "debug" in n or "echo" in n for n in names)


def test_no_function_echoes_headers_cookies_or_secrets():
    bad = [r"headers\.forEach", r"Object\.fromEntries\(\s*req\.headers", r"JSON\.stringify\(\s*req\b", r"Deno\.env\.toObject",
           r"console\.(log|error|info|warn)\([^)]*(authorization|cookie|apikey|token|password|secret|pepper|Authorization)",
           r"\.\.\.\s*req\.headers"]
    for p, t in SRC.items():
        if p.suffix != ".ts":
            continue
        for b in bad:
            assert not re.search(b, t, re.I), (p.name, b)


def test_functions_never_use_the_legacy_service_role_key_or_service_role_db_user():
    for p, t in SRC.items():
        if p.suffix == ".ts":
            assert "SUPABASE_SERVICE_ROLE_KEY" not in t and "SERVICE_ROLE" not in t.upper().replace("SECRETKEY", ""), p.name
            assert "SUPABASE_ANON_KEY" not in t and "SUPABASE_DB_URL" not in t, p.name
            assert "postgres:" not in t and "service_role" not in t, p.name


def test_secret_key_is_read_only_by_register_device():
    users = [p.parent.name for p, t in SRC.items() if p.suffix == ".ts" and "secretKey(" in t and p.name == "index.ts"]
    assert users == ["register-device"], users


def test_migrations_contain_no_password_fixed_role_or_emulation():
    t = _sql()
    low = t.lower()
    assert not re.search(r"password\s+'", low), "a migration must never carry a password"
    assert not re.search(r"create\s+role[^;]*\blogin\b", low) and "spike_" not in low
    assert "emu_auth" not in low and "app_owner" not in low
    assert not re.search(r"\bprobe\b|debug_", low)
    assert "svc_read_" not in low, "no service_role read-policies: the Edge role has zero table privileges"
    assert "grant select" not in low and "grant insert" not in low and "grant update" not in low, "no table grants at all"
    assert "redeem_recovery_code" not in low and "redeem_and_link" not in low, "legacy non-atomic paths are gone"


def test_no_raw_network_address_column_or_function_argument():
    t = _sql().lower()
    assert not re.search(r"\b(ip|ip_address|remote_addr|client_ip|raw_ip)\b\s+(text|inet|cidr|varchar)", t)
    assert "inet" not in t
    assert "origin_hmac" in t and "client_key" not in t


def test_no_secret_or_token_material_committed():
    for p, t in RAW.items():
        for pat in (r"eyJ[A-Za-z0-9_-]{20,}\.[A-Za-z0-9_-]{20,}", r"sb_secret_[A-Za-z0-9_-]{20,}", r"-----BEGIN [A-Z ]*PRIVATE KEY-----"):
            assert not re.search(pat, t), (p.name, pat)
    assert (ROOT / ".gitignore").read_text().count("functions/.env") == 1


def test_config_closes_public_signup_and_exposes_only_api():
    t = (SUP / "config.toml").read_text()
    assert re.search(r"\[auth\][\s\S]*?\nenable_signup = false", t)
    assert "enable_anonymous_sign_ins = false" in t
    assert 'schemas = ["api"]' in t
    for f in ("register-device", "recovery", "fulfill-purchase"):
        assert re.search(rf"\[functions\.{f}\]\s*\nverify_jwt = false", t)
    assert "probe-headers" not in t


# ---------------- catalog: functions ----------------
def test_every_security_definer_function_pins_search_path_and_is_owned_by_the_migration_role():
    rows = dbq("""select n.nspname||'.'||p.proname, p.prosecdef, p.proconfig, r.rolname, r.rolsuper
                  from pg_proc p join pg_namespace n on n.oid=p.pronamespace join pg_roles r on r.oid=p.proowner
                  where n.nspname in ('gem','app','api')""")
    assert len(rows) >= 30
    for name, secdef, cfg, owner, _ in rows:
        assert cfg and any(c.startswith("search_path=pg_catalog, pg_temp") for c in cfg), (name, cfg)
        assert owner == "postgres", (name, owner)
    assert all(s for n, s, *_ in rows if n.startswith(("app.", "api.")) and "account_links_guard" not in n), "app/api functions are SECURITY DEFINER"


def test_execute_grants_are_exactly_the_reviewed_set():
    def who(role):
        return sorted(r[0] for r in dbq(
            """select n.nspname||'.'||p.proname||'('||pg_get_function_identity_arguments(p.oid)||')' from pg_proc p
               join pg_namespace n on n.oid=p.pronamespace where n.nspname in ('gem','app','api')
               and has_function_privilege(%s, p.oid, 'EXECUTE')""", (role,)))
    assert who("anon") == []
    assert who("service_role") == [], who("service_role")
    assert [x.split("(")[0] for x in who("authenticated")] == ["api.claim_level_reward", "api.get_wallet", "api.spend_gems"]
    edge = {x.split("(")[0] for x in who("gem_edge")}
    assert edge == {"app.session_is_live", "app.resolve_account", "app.product_gems", "app.fulfill_purchase", "app.record_verification_attempt",
                    "app.mark_store_completed", "app.signup_gate", "app.rl_hit", "app.issue_recovery_code", "app.redeem_lost_device",
                    "app.redeem_add_device"}, edge
    forbidden = {"app.spend_gems", "app.claim_reward", "app.apply_refund", "app.create_account", "app.redeem_recovery", "app.cleanup_expired",
                 "app.wallet_consistency_violations", "app.assert_session_valid", "app.rl_add", "app.rl_lock", "app.rec_fail"}
    assert not (edge & forbidden)


def test_public_has_no_execute_on_any_gem_app_api_function():
    n = dbval("""select count(*) from pg_proc p join pg_namespace s on s.oid=p.pronamespace
                 where s.nspname in ('gem','app','api') and exists (select 1 from aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
                 where a.grantee=0 and a.privilege_type='EXECUTE')""")
    assert n == 0


# ---------------- catalog: tables ----------------
def test_no_api_or_edge_role_has_any_table_or_sequence_privilege():
    for role in ("anon", "authenticated", "service_role", "gem_edge"):
        n = dbval("""select count(*) from information_schema.role_table_grants where grantee=%s and table_schema in ('gem','app','api')""", (role,))
        assert n == 0, (role, n)
        for tbl in dbq("select tablename from pg_tables where schemaname='gem'"):
            for priv in ("SELECT", "INSERT", "UPDATE", "DELETE", "TRUNCATE"):
                assert not dbval("select has_table_privilege(%s, %s, %s)", (role, f"gem.{tbl[0]}", priv)), (role, tbl, priv)


def test_rls_is_enabled_on_every_gem_table_and_there_are_no_policies():
    rows = dbq("select c.relname, c.relrowsecurity from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='gem' and c.relkind='r'")
    assert len(rows) >= 15 and all(r[1] for r in rows), [r for r in rows if not r[1]]
    assert dbval("select count(*) from pg_policies where schemaname='gem'") == 0


def test_nothing_in_gem_app_api_is_owned_by_or_granted_to_a_login_role_with_extra_power():
    r = dbq("select rolsuper, rolbypassrls, rolcreaterole, rolcreatedb, rolcanlogin, rolinherit, rolconnlimit from pg_roles where rolname='gem_edge'")[0]
    assert r[0] is False and r[1] is False and r[2] is False and r[3] is False and r[5] is False
    assert r[4] is True and 0 < r[6] <= 30, "login enabled by the provisioning step, with a connection cap"
    assert dbval("select count(*) from pg_auth_members m join pg_roles r on r.oid=m.member where r.rolname='gem_edge'") == 0


def test_gem_edge_cannot_touch_tables_auth_or_other_schemas_and_cannot_set_role():
    with lib.edge_db() as c:
        for q in ("select 1 from gem.wallets", "insert into gem.wallets(account_id) values (gen_random_uuid())",
                  "update gem.wallets set earned_balance=999", "delete from gem.wallet_ledger", "truncate gem.wallet_ledger",
                  "select 1 from auth.users", "select 1 from auth.sessions", "select 1 from public.pg_stat_statements",
                  "set role postgres", "set role service_role", "select app.spend_gems(gen_random_uuid(),'k','r',1)",
                  "select app.claim_reward(gen_random_uuid(),'p|1|3')", "select app.cleanup_expired()",
                  "select app.apply_refund('google_play','e',null,'x','refund','debt')"):
            try:
                c.execute(q)
                raise AssertionError("allowed: " + q)
            except AssertionError:
                raise
            except Exception as e:
                assert "permission denied" in str(e).lower() or "does not exist" in str(e).lower() or "must be member" in str(e).lower(), (q, e)
            c.rollback()


def test_trigger_functions_are_not_callable_and_public_schema_holds_nothing_of_ours():
    assert dbval("select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname like any (array['%%gem%%','%%rl_%%','%%wallet%%'])") == 0
    assert dbval("select count(*) from pg_tables where schemaname='public'") == 0
    assert dbval("select count(*) from pg_trigger where tgname in ('on_auth_user_created','on_auth_user_deleted') and not tgisinternal") == 2


# ---------------- controlled diagnostics template ----------------
def test_diagnostic_template_lives_outside_the_package_is_gated_and_echoes_no_values():
    probe = ROOT / "diagnostics" / "header_probe" / "index.ts"
    t = probe.read_text(encoding="utf-8")
    assert not (FUNCS / "header_probe").exists() and not (FUNCS / "header-probe").exists()
    code = _code(probe, t)
    assert "DIAG_TOKEN" in code and "DIAG_EXPIRES_AT" in code and "safeEqual" in code and "status: 404" in code
    for bad in (r"headers\.forEach", r"Object\.fromEntries", r"JSON\.stringify\(\s*req", r"get\(\"authorization\"\)\s*\}", r"cookie\"\)\s*\?\?"):
        assert not re.search(bad, code, re.I), bad
    assert not re.search(r"\b(x_real_ip|x_forwarded_for|authorization|cookie)\s*:\s*req\.headers\.get", code, re.I)
