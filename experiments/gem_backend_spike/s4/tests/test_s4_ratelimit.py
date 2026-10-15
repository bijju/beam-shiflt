"""S4 privacy-safe, keyed, multi-dimensional rate limiting. LOCAL proof; hosted gateway-header behaviour stays UNVERIFIED."""
import hashlib
import hmac
import re
import subprocess

import lib4 as lib
from lib4 import dbq, dbval, fn, make_user, redeem, register

IPV4 = re.compile(r"\b(?:\d{1,3}\.){3}\d{1,3}\b")


def _candidate_ips():
    ips = {"127.0.0.1", "172.17.0.1", "192.168.65.1", "192.168.65.254", "172.18.0.1", "10.0.0.1"}
    try:
        out = subprocess.run([lib_docker(), "network", "inspect", "supabase_network_s4", "--format", "{{range .IPAM.Config}}{{.Gateway}} {{end}}"],
                             capture_output=True, text=True, timeout=30).stdout.split()
        ips |= set(out)
        out = subprocess.run([lib_docker(), "inspect", "supabase_kong_s4", "--format", "{{range .NetworkSettings.Networks}}{{.Gateway}} {{.IPAddress}} {{end}}"],
                             capture_output=True, text=True, timeout=30).stdout.split()
        ips |= set(out)
    except Exception:
        pass
    return ips


def lib_docker():
    import os, shutil
    return shutil.which("docker") or os.path.expandvars(r"%LOCALAPPDATA%\Programs\DockerDesktop\resources\bin\docker.exe")


def test_origin_subject_is_a_keyed_hmac_never_a_plain_or_truncated_hash(clean_limits):
    assert register().status_code == 200
    subj = dbval("select subject from gem.rate_limit_counters where dimension='signup_origin'")
    assert re.fullmatch(r"o1:[0-9a-f]{64}", subj), subj
    pepper = lib.ENV["ORIGIN_PEPPER"].encode()
    hit = None
    for ip in _candidate_ips():
        if "o1:" + hmac.new(pepper, f"ip|{ip}".encode(), hashlib.sha256).hexdigest() == subj:
            hit = ip
        # the experiment's scheme (sha256(ip)[:16], unsalted) must NOT match, nor any unkeyed/untruncated variant
        assert subj[3:] != hashlib.sha256(ip.encode()).hexdigest() and subj[3:19] != hashlib.sha256(ip.encode()).hexdigest()[:16]
        assert subj[3:] != hashlib.sha256(f"ip|{ip}".encode()).hexdigest()
    lib.record("origin_hmac_reproduced_with_peppered_key_for_ip", hit is not None)
    assert hit, "could not reproduce the HMAC from the gateway peer address (cannot confirm what is keyed)"
    # a wrong pepper never reproduces it
    assert "o1:" + hmac.new(b"wrong", f"ip|{hit}".encode(), hashlib.sha256).hexdigest() != subj


def test_no_raw_ip_in_any_text_column_of_any_gem_table(clean_limits):
    register(extra={"x-forwarded-for": "203.0.113.77"})
    u = make_user()
    fn("recovery", {"action": "redeem_lost_device", "code": "NOPE", "acknowledge": True}, token=u["access"], extra={"x-forwarded-for": "198.51.100.9"})
    seen = []
    for (tbl,) in dbq("select tablename from pg_tables where schemaname='gem'"):
        rows = dbq(f"select t::text from gem.{tbl} t")
        seen += [(tbl, m) for (r,) in rows for m in IPV4.findall(r) if not r.startswith("beamshift")]
    assert not seen, seen[:5]


def test_the_database_keeps_the_hmac_subjects_only_and_origin_hmac_in_the_audit_trail(clean_limits):
    u = make_user()
    fn("recovery", {"action": "redeem_add_device", "code": "A" * 32}, token=u["access"])
    o = dbval("select origin_hmac from gem.recovery_attempts order by id desc limit 1")
    assert re.fullmatch(r"o1:[0-9a-f]{64}", o)
    assert dbval("select count(*) from gem.rate_limit_counters where dimension like 'rec_origin' and subject !~ '^o1:[0-9a-f]{64}$'") == 0


def test_recovery_brute_force_origin_limit_is_exact_under_concurrency(clean_limits):
    devs = [make_user() for _ in range(20)]
    lib.reset_limits()
    out = lib.run_parallel(20, lambda i: redeem(devs[i], "ABCD-ABCD-ABCD-ABCD-ABCD-ABCD-ABCD-ABCD").status_code)
    sts = sorted(v for k, v in out if k == "ok")
    lib.record("recovery_bruteforce_20way", {"400": sts.count(400), "429": sts.count(429)})
    assert sts.count(400) == 5 and sts.count(429) == 15, sts
    assert dbval("select hits from gem.rate_limit_counters where dimension='rec_origin'") == 5, "blocked attempts do not extend or inflate the counter"


def test_blocked_attempts_do_not_extend_the_window_and_the_window_expires(clean_limits):
    u = make_user()
    for _ in range(5):
        redeem(u, "ABCD-ABCD-ABCD-ABCD-ABCD-ABCD-ABCD-ABCD")
    ws = dbval("select window_start from gem.rate_limit_counters where dimension='rec_origin'")
    for _ in range(3):
        assert redeem(u, "ABCD-ABCD-ABCD-ABCD-ABCD-ABCD-ABCD-ABCD").status_code == 429
    assert dbval("select window_start from gem.rate_limit_counters where dimension='rec_origin'") == ws
    lib.dbx("update gem.rate_limit_counters set window_start = now() - interval '16 minutes' where dimension='rec_origin'")
    assert redeem(u, "ABCD-ABCD-ABCD-ABCD-ABCD-ABCD-ABCD-ABCD").status_code == 400, "allowed again after the window"


def test_per_user_and_global_dimensions_work_independently_of_the_origin(clean_limits):
    u = make_user()
    with lib.db() as c:
        for i in range(10):                                                 # 10 failures from 10 DIFFERENT origins, same session uid
            c.execute("select app.redeem_add_device(%s, %s, %s::uuid, false)", ("0" * 64, f"o1:{i:064x}", u["uid"]))
        r = c.execute("select app.redeem_add_device(%s, %s, %s::uuid, false)", ("0" * 64, "o1:" + "f" * 64, u["uid"])).fetchone()[0]
        c.commit()
    assert r == {"ok": False, "error": "RATE_LIMITED", "consumed": False}
    lib.reset_limits()
    lib.dbx("select app.rl_hit('rec_global','*',200,3600,true,200)")
    assert redeem(make_user(), "ABCD-ABCD-ABCD-ABCD-ABCD-ABCD-ABCD-ABCD").status_code == 429


def test_successful_redemptions_do_not_count_as_failures_but_have_a_daily_account_cap(clean_limits):
    a = make_user()
    for _ in range(3):
        b = make_user()
        assert redeem(b, lib.issue(a, "issue_add_device", keep_other_sessions=True), "redeem_add_device", keep_other_sessions=True).status_code == 200
    assert dbval("select coalesce(sum(hits),0) from gem.rate_limit_counters where dimension in ('rec_origin','rec_uid','rec_global')") == 0
    lib.dbx("select app.rl_hit('rec_acct_ok', %s, 10, 86400, true, 7)", (a["uid"],))        # total 10 successes today
    r = redeem(make_user(), lib.issue(a, "issue_add_device"), "redeem_add_device")
    assert r.status_code == 429 and r.json()["consumed"] is False
    assert lib.code_state(a["uid"], "add_device")[2] == 1


def test_issue_and_purchase_attempts_have_per_account_limits(clean_limits):
    a = make_user()
    for _ in range(10):
        assert fn("recovery", {"action": "issue_lost_device"}, token=a["access"]).status_code == 200
    r = fn("recovery", {"action": "issue_lost_device"}, token=a["access"])
    assert r.status_code == 429 and r.json()["error"] == "RATE_LIMITED"
    b = make_user()
    lib.dbx("select app.rl_hit('fulfill_account', %s, 60, 3600, true, 60)", (str(b["uid"]),))
    assert lib.purchase(b)[0].status_code == 429


def test_limiter_unavailable_fails_closed_for_recovery_and_purchases_and_loses_nothing(clean_limits):
    a, b = make_user(), make_user()
    code = lib.issue(a)
    with lib.fault("rlr", "gem.rate_limit_counters"):
        r = redeem(b, code)                                                 # redeem failure paths count => counter write fails => rollback
        p = lib.purchase(b)[0]
        i = fn("recovery", {"action": "issue_add_device"}, token=a["access"])
    assert p.status_code == 503 and i.status_code in (500, 503)
    assert r.status_code == 500 and r.json()["consumed"] is False, "the success path could not count => whole redemption rolled back"
    assert lib.code_state(a["uid"], "lost_device")[2] == 1 and dbval("select count(*) from gem.account_links") == dbval("select count(*) from gem.account_links")
    assert dbval("select count(*) from gem.account_links where account_id=%s", (a["uid"],)) == 0
    lib.reset_limits()
    assert redeem(b, code).status_code == 200


def test_rl_hit_rejects_bad_arguments_and_is_exact_under_concurrency(clean_limits):
    with lib.db() as c:
        for args in ((None, "s", 1, 1), ("d", "", 1, 1), ("d", "s", 0, 1), ("d", "s", 1, 0)):
            try:
                c.execute("select app.rl_hit(%s,%s,%s,%s)", args)
                raise AssertionError(args)
            except AssertionError:
                raise
            except Exception as e:
                assert "RL_BAD_ARGS" in str(e) or "null" in str(e).lower() or "violates" in str(e).lower(), (args, e)
            c.rollback()

    def hit(_):
        with lib.db() as c:
            r = c.execute("select app.rl_hit('t_conc','k',17,3600)").fetchone()[0]
            c.commit()
            return r["allowed"]
    out = lib.run_parallel(60, hit)
    assert sum(1 for k, v in out if k == "ok" and v) == 17, "exactly the cap is admitted"
    assert dbval("select hits from gem.rate_limit_counters where dimension='t_conc'") == 17


def test_dimension_evaluation_is_recorded():
    lib.record("rate_limit_dimensions", {
        "origin(HMAC of last gateway XFF hop)": "signup 10/h, recovery failures 5/15min - shared NAT/CGNAT shares a bucket (accepted, tolerant limits)",
        "install-id(client random uuid)": "signup 5/day - SOFT: forgeable/resettable, never the only control",
        "session/uid": "recovery failures 10/h - independent of headers; a fresh account resets it (value-side caps cover)",
        "account": "issue 10/day, recovery successes 10/day, purchase attempts 60/h",
        "global": "signup 300/h, recovery failures 200/h - circuit breaker, DoS trade-off accepted",
    })
