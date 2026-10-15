"""DB-level proof of: one verified store transaction produces at most one durable wallet credit."""
import psycopg
import pytest

from common import connect, err_code, fulfill, sha256_hex
from helpers import ledger_rows, new_account, new_token, purchase_rows, violations, wallet, count


def test_valid_purchase_credits_catalog_amount_once():
    a, tok = new_account(), new_token()
    with connect() as c:
        r = fulfill(c, a, token=tok, product="beamshift_gems_750")
        c.commit()
    assert r["duplicate"] is False and r["status"] == "fulfilled" and r["gems"] == 750
    w = wallet(a)
    assert (w["purchased"], w["earned"], w["balance"], w["debt"]) == (750, 0, 750, 0)
    assert ledger_rows(a, "purchase_credit") == 1 and purchase_rows(a) == 1
    assert violations() == []


@pytest.mark.parametrize("product,gems", [("beamshift_gems_100", 100), ("beamshift_gems_300", 300),
                                          ("beamshift_gems_750", 750), ("beamshift_gems_1600", 1600)])
def test_every_catalog_pack_credits_exactly_its_amount(product, gems):
    a = new_account()
    with connect() as c:
        fulfill(c, a, token=new_token(), product=product)
        c.commit()
    assert wallet(a)["purchased"] == gems


def test_sequential_duplicate_returns_original_result_without_second_credit():
    a, tok = new_account(), new_token()
    with connect() as c:
        r1 = fulfill(c, a, token=tok)
        c.commit()
        r2 = fulfill(c, a, token=tok)
        c.commit()
    assert r1["duplicate"] is False and r2["duplicate"] is True and r1["purchase_id"] == r2["purchase_id"]
    assert wallet(a)["purchased"] == 300 and ledger_rows(a, "purchase_credit") == 1


def test_replayed_evidence_new_order_id_still_deduped_by_token_hash():
    """Google: orderId is NOT the identity. Same token with a different/absent orderId must not credit twice."""
    a, tok = new_account(), new_token()
    with connect() as c:
        fulfill(c, a, token=tok, order="GPA.1111")
        c.commit()
        r = fulfill(c, a, token=tok, order="GPA.2222")
        c.commit()
        r_none = fulfill(c, a, token=tok, order=None)
        c.commit()
    assert r["duplicate"] and r_none["duplicate"] and wallet(a)["purchased"] == 300


def test_same_order_id_with_different_tokens_are_distinct_purchases():
    """Complement: because orderId is not the key, two genuinely distinct tokens each credit (the store, not us, decides)."""
    a = new_account()
    with connect() as c:
        fulfill(c, a, token=new_token(), order="GPA.same")
        fulfill(c, a, token=new_token(), order="GPA.same")
        c.commit()
    assert wallet(a)["purchased"] == 600


@pytest.mark.parametrize("kwargs,code", [
    (dict(product="beamshift_gems_999999"), "UNKNOWN_PRODUCT"),
    (dict(product="not_a_pack"), "UNKNOWN_PRODUCT"),
    (dict(product=None), "UNKNOWN_PRODUCT"),
    (dict(qty=2), "INVALID_QUANTITY"),
    (dict(qty=0), "INVALID_QUANTITY"),
    (dict(qty=-1), "INVALID_QUANTITY"),
    (dict(qty=None), "INVALID_QUANTITY"),
    (dict(token="", token_hash=""), "MISSING_TRANSACTION_IDENTITY"),
    (dict(token=None), "MISSING_TRANSACTION_IDENTITY"),
    (dict(token_hash="abc"), "MISSING_TRANSACTION_IDENTITY"),
    (dict(binding=False), "ACCOUNT_BINDING_FAILED"),
    (dict(binding=None), "ACCOUNT_BINDING_FAILED"),
    (dict(env="live"), "INVALID_ENVIRONMENT"),
    (dict(store="amazon"), "INVALID_STORE"),
])
def test_invalid_inputs_are_rejected_and_leave_nothing_behind(kwargs, code):
    a = new_account()
    args = dict(token=new_token())
    args.update(kwargs)
    with connect() as c:
        with pytest.raises(psycopg.errors.RaiseException) as ei:
            fulfill(c, a, **args)
        assert err_code(ei.value) == code
        c.rollback()
    assert purchase_rows(a) == 0 and ledger_rows(a) == 0 and wallet(a)["balance"] == 0


def test_apple_missing_transaction_id_rejected():
    a = new_account()
    for txn in (None, ""):
        with connect() as c:
            with pytest.raises(psycopg.errors.RaiseException) as ei:
                fulfill(c, a, store="app_store", txn=txn)
            assert err_code(ei.value) == "MISSING_TRANSACTION_IDENTITY"
    assert wallet(a)["balance"] == 0


def test_unknown_account_rejected():
    import uuid
    with connect() as c:
        with pytest.raises(psycopg.errors.RaiseException) as ei:
            fulfill(c, uuid.uuid4(), token=new_token())
        assert err_code(ei.value) == "ACCOUNT_NOT_FOUND"


def test_function_signature_has_no_gem_quantity_parameter():
    """Client-supplied gem quantities cannot determine the credit: no function that credits accepts one."""
    with connect("admin") as c:
        rows = c.execute("""select p.proname, pg_get_function_arguments(p.oid) from pg_proc p
                            join pg_namespace n on n.oid=p.pronamespace
                            where n.nspname in ('app','api') and p.proname in
                            ('fulfill_purchase','claim_reward','spend_gems','claim_level_reward','apply_refund')""").fetchall()
    assert len(rows) == 6   # apply_refund, claim_reward, claim_level_reward, fulfill_purchase, spend_gems x2
    for name, args in rows:
        assert "gems" not in args.lower() and "amount" not in args.lower(), (name, args)
    assert dict(r for r in rows if r[0] == "spend_gems" and "p_cost" not in r[1])["spend_gems"] == "p_key text, p_reason text"



def test_catalog_not_request_determines_credit_even_if_catalog_changes():
    a = new_account()
    with connect("admin") as c:
        c.execute("update gem.products set gems=111 where product_id='beamshift_gems_100'")
        c.commit()
    try:
        with connect() as c:
            fulfill(c, a, token=new_token(), product="beamshift_gems_100")
            c.commit()
        assert wallet(a)["purchased"] == 111
    finally:
        with connect("admin") as c:
            c.execute("update gem.products set gems=100 where product_id='beamshift_gems_100'")
            c.commit()


def test_cross_account_replay_is_rejected():
    a, b, tok = new_account(), new_account(), new_token()
    with connect() as c:
        fulfill(c, a, token=tok)
        c.commit()
        with pytest.raises(psycopg.errors.RaiseException) as ei:
            fulfill(c, b, token=tok)
        assert err_code(ei.value) == "PURCHASE_OWNED_BY_OTHER_ACCOUNT"
        c.rollback()
    assert wallet(a)["purchased"] == 300 and wallet(b)["balance"] == 0 and ledger_rows(b) == 0


def test_replay_with_different_product_is_evidence_mismatch():
    a, tok = new_account(), new_token()
    with connect() as c:
        fulfill(c, a, token=tok, product="beamshift_gems_100")
        c.commit()
        with pytest.raises(psycopg.errors.RaiseException) as ei:
            fulfill(c, a, token=tok, product="beamshift_gems_1600")
        assert err_code(ei.value) == "PURCHASE_EVIDENCE_MISMATCH"
        c.rollback()
    assert wallet(a)["purchased"] == 100


def test_apple_transaction_identity_unique_across_accounts():
    a, b, txn = new_account(), new_account(), "2000000" + new_token("t")[-8:]
    with connect() as c:
        fulfill(c, a, store="app_store", txn=txn)
        c.commit()
        with pytest.raises(psycopg.errors.RaiseException) as ei:
            fulfill(c, b, store="app_store", txn=txn)
        assert err_code(ei.value) == "PURCHASE_OWNED_BY_OTHER_ACCOUNT"
        c.rollback()
        r = fulfill(c, a, store="app_store", txn=txn)
        c.commit()
    assert r["duplicate"] and wallet(a)["purchased"] == 300 and wallet(b)["balance"] == 0


def test_same_string_google_and_apple_identities_do_not_collide():
    a, sid = new_account(), new_token("shared")     # unique per run: the suite must not depend on a freshly reset database
    with connect() as c:
        fulfill(c, a, store="google_play", token=sid)
        fulfill(c, a, store="app_store", txn=sid)
        c.commit()
    assert wallet(a)["purchased"] == 600


# ---- the same invariant enforced by the DATABASE itself (bypassing the function), as the table owner/admin ----
def test_db_unique_index_blocks_second_credit_for_one_purchase():
    a, tok = new_account(), new_token()
    with connect() as c:
        r = fulfill(c, a, token=tok)
        c.commit()
    with connect("admin") as c:
        with pytest.raises(psycopg.errors.UniqueViolation):
            c.execute("""insert into gem.wallet_ledger(account_id,entry_type,purchased_delta,earned_after,purchased_after,
                         debt_after,reason,purchase_id,idempotency_key) values (%s,'purchase_credit',300,0,600,0,'x',%s,'dup-credit')""",
                      (a, r["purchase_id"]))
        c.rollback()
    assert ledger_rows(a, "purchase_credit") == 1


def test_db_unique_index_blocks_duplicate_purchase_row_and_duplicate_idempotency_key():
    a, tok = new_account(), new_token()
    with connect() as c:
        r = fulfill(c, a, token=tok)
        c.commit()
    with connect("admin") as c:
        with pytest.raises(psycopg.errors.UniqueViolation):
            c.execute("""insert into gem.store_purchases(account_id,store,purchase_token_hash,product_id,gems,environment,status,
                         quantity,binding_ok,fulfilled_at) values (%s,'google_play',%s,'beamshift_gems_100',100,'test','fulfilled',1,true,now())""",
                      (a, sha256_hex(tok)))
        c.rollback()
        with pytest.raises(psycopg.errors.UniqueViolation):
            c.execute("""insert into gem.wallet_ledger(account_id,entry_type,earned_delta,earned_after,purchased_after,debt_after,
                         reason,idempotency_key) values (%s,'reward',10,10,300,0,'x','purchase:'||%s)""", (a, r["purchase_id"]))
        c.rollback()


def test_db_checks_block_negative_balance_and_bad_quantity():
    a = new_account()
    with connect("admin") as c:
        with pytest.raises(psycopg.errors.CheckViolation):
            c.execute("update gem.wallets set earned_balance=-1 where account_id=%s", (a,))
        c.rollback()
        with pytest.raises(psycopg.errors.CheckViolation):
            c.execute("update gem.wallets set purchased_balance=1000000000 where account_id=%s", (a,))
        c.rollback()
        with pytest.raises(psycopg.errors.CheckViolation):
            c.execute("""insert into gem.store_purchases(account_id,store,purchase_token_hash,product_id,gems,environment,status,
                         quantity,binding_ok,fulfilled_at) values (%s,'google_play',%s,'beamshift_gems_100',100,'test','fulfilled',2,true,now())""",
                      (a, sha256_hex("q2")))
        c.rollback()
        with pytest.raises(psycopg.errors.ForeignKeyViolation):
            c.execute("""insert into gem.store_purchases(account_id,store,purchase_token_hash,product_id,gems,environment,status,
                         quantity,binding_ok,fulfilled_at) values (%s,'google_play',%s,'beamshift_gems_5','100','test','fulfilled',1,true,now())""",
                      (a, sha256_hex("fk")))
        c.rollback()


@pytest.mark.parametrize("sql", ["update gem.wallet_ledger set reason='tamper' where id=(select min(id) from gem.wallet_ledger)",
                                 "delete from gem.wallet_ledger where id=(select min(id) from gem.wallet_ledger)",
                                 "truncate gem.wallet_ledger"])
def test_ledger_is_append_only_even_for_admin(sql):
    a = new_account()
    with connect() as c:
        fulfill(c, a, token=new_token())
        c.commit()
    with connect("admin") as c:
        with pytest.raises(psycopg.errors.RaiseException) as ei:
            c.execute(sql)
        assert err_code(ei.value) == "LEDGER_APPEND_ONLY"
        c.rollback()


def test_rollback_during_fulfilment_leaves_no_partial_state_and_retry_succeeds_once():
    """Fault injected at the LAST statement of the function (after purchase insert, ledger insert, wallet update)."""
    a, tok = new_account(), new_token()
    with connect("admin") as c:
        c.execute("""create or replace function gem.spike_fault() returns trigger language plpgsql as
                     $$ begin if current_setting('spike.fault', true) = '1' then raise exception 'INJECTED_FAULT'; end if;
                        return new; end $$""")
        c.execute("create trigger spike_fault_trg before update on gem.store_purchases for each row execute function gem.spike_fault()")
        c.commit()
    try:
        with connect() as c:
            c.execute("select set_config('spike.fault','1',false)")
            with pytest.raises(psycopg.errors.RaiseException) as ei:
                fulfill(c, a, token=tok)
            assert err_code(ei.value) == "INJECTED_FAULT"
            c.rollback()
        assert purchase_rows(a) == 0 and ledger_rows(a) == 0 and wallet(a) == {"earned": 0, "purchased": 0, "debt": 0, "balance": 0, "version": 0}
        with connect() as c:   # fault cleared: retry credits exactly once
            r = fulfill(c, a, token=tok)
            c.commit()
        assert r["duplicate"] is False and wallet(a)["purchased"] == 300
    finally:
        with connect("admin") as c:
            c.execute("drop trigger spike_fault_trg on gem.store_purchases")
            c.execute("drop function gem.spike_fault()")
            c.commit()
    assert violations() == []


def test_failed_transaction_after_success_in_same_txn_rolls_back_both():
    """Two purchases in one outer transaction; the second fails -> the whole outer transaction (incl. the first) rolls back."""
    a = new_account()
    with connect() as c:
        fulfill(c, a, token=new_token())
        with pytest.raises(psycopg.errors.RaiseException):
            fulfill(c, a, token=new_token(), product="nope")
        c.rollback()
    assert purchase_rows(a) == 0 and wallet(a)["balance"] == 0


def test_mark_store_completed_is_idempotent_and_does_not_credit():
    a, tok = new_account(), new_token()
    with connect() as c:
        r = fulfill(c, a, token=tok)
        c.commit()
        for _ in range(3):
            c.execute("select app.mark_store_completed(%s)", (r["purchase_id"],))
            c.commit()
        r2 = fulfill(c, a, token=tok)
        c.commit()
    assert r2["status"] == "store_completed" and r2["duplicate"] and wallet(a)["purchased"] == 300
