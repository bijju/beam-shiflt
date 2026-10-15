"""Apple server-side verification FEASIBILITY: official app-store-server-library + synthetic chain. No Apple endpoint is contacted.
Passing here says nothing about the iOS client plugin blocker, real Apple roots/OCSP, or live payloads."""
import uuid

import pytest

from apple_jws import (AppleVerifier, SyntheticChain, notification_payload, transaction_payload)
from common import apple_account_token, connect, fulfill
from fulfillment_service import FulfillmentService
from helpers import ledger_rows, new_account, wallet
from identity import AnonAuth


@pytest.fixture(scope="module")
def chain():
    return SyntheticChain()


@pytest.fixture()
def env(chain):
    auth = AnonAuth()
    s = auth.sign_in_anonymous()
    svc = FulfillmentService(auth, apple_verifier=AppleVerifier(chain.root_der()))
    return auth, s, svc


def claim(chain, s, *, product="beamshift_gems_300", txn=None, **kw):
    txn = txn or str(uuid.uuid4().int)[:12]
    p = transaction_payload(txn_id=txn, product_id=product, account_token=apple_account_token(s["account_id"]), **kw)
    return {"signed_transaction": chain.sign(p), "product_id": product}, txn


def test_chain_verified_by_official_library_and_fulfilled_once(chain, env):
    auth, s, svc = env
    cl, txn = claim(chain, s)
    r = svc.submit_apple(s["access_token"], cl)
    assert r["state"] == "FULFILLED" and r["verified"] and r["fulfilled"] and not r["duplicate"]
    r2 = svc.submit_apple(s["access_token"], cl)
    assert r2["duplicate"] and wallet(s["account_id"])["purchased"] == 300
    assert r["store_completed"] is False and r["client_confirmed"] is False   # finish/consume NOT performed by the spike


def test_jws_signature_tampering_rejected(chain, env):
    auth, s, svc = env
    cl, _ = claim(chain, s)
    h, p, sig = cl["signed_transaction"].split(".")
    forged_payload = transaction_payload(txn_id="999", product_id="beamshift_gems_1600", account_token=apple_account_token(s["account_id"]))
    import base64, json
    p2 = base64.urlsafe_b64encode(json.dumps(forged_payload).encode()).rstrip(b"=").decode()
    for bad in (f"{h}.{p2}.{sig}", f"{h}.{p}.{sig[:-4]}AAAA", "garbage", ""):
        r = svc.submit_apple(s["access_token"], {"signed_transaction": bad, "product_id": "beamshift_gems_1600"})
        assert r["state"] == "REJECTED", r
    assert wallet(s["account_id"])["balance"] == 0


def test_untrusted_chain_rejected(chain, env):
    auth, s, svc = env
    attacker = SyntheticChain(root_name="Attacker Root")
    p = transaction_payload(txn_id="777", account_token=apple_account_token(s["account_id"]))
    r = svc.submit_apple(s["access_token"], {"signed_transaction": attacker.sign(p), "product_id": "beamshift_gems_300"})
    assert r["state"] == "REJECTED" and wallet(s["account_id"])["balance"] == 0


def test_expired_chain_rejected(chain, env):
    auth, s, svc = env
    old = SyntheticChain(valid_days=-1, not_before_offset_days=-5)
    svc2 = FulfillmentService(auth, apple_verifier=AppleVerifier(old.root_der()))
    p = transaction_payload(txn_id="888", account_token=apple_account_token(s["account_id"]))
    r = svc2.submit_apple(s["access_token"], {"signed_transaction": old.sign(p), "product_id": "beamshift_gems_300"})
    assert r["state"] == "REJECTED"


@pytest.mark.parametrize("kw,reason", [(dict(bundle_id="com.evil.app"), "VERIFICATION_FAILED"),
                                       (dict(quantity=2), "INVALID_QUANTITY"),
                                       (dict(environment="Production"), "VERIFICATION_FAILED")])
def test_payload_field_checks(chain, env, kw, reason):
    auth, s, svc = env
    cl, _ = claim(chain, s, **kw)
    r = svc.submit_apple(s["access_token"], cl)
    assert r["state"] == "REJECTED" and r["error"].startswith(reason), r


def test_wrong_product_and_wrong_account_binding_rejected(chain, env):
    auth, s, svc = env
    cl, _ = claim(chain, s, product="beamshift_gems_100")
    cl["product_id"] = "beamshift_gems_1600"                         # claim says the big pack, receipt says the small one
    assert svc.submit_apple(s["access_token"], cl)["error"] == "PRODUCT_MISMATCH"
    other = auth.sign_in_anonymous()
    cl2, _ = claim(chain, other)                                      # receipt bound to ANOTHER account
    assert svc.submit_apple(s["access_token"], cl2)["error"] == "ACCOUNT_BINDING_FAILED"
    assert wallet(s["account_id"])["balance"] == 0 and wallet(other["account_id"])["balance"] == 0


def test_revoked_transaction_is_not_credited(chain, env):
    auth, s, svc = env
    cl, _ = claim(chain, s, revoked=True)
    r = svc.submit_apple(s["access_token"], cl)
    assert r["state"] == "REFUNDED" and wallet(s["account_id"])["balance"] == 0


def test_same_transaction_cannot_credit_two_accounts(chain, env):
    auth, s, svc = env
    other = auth.sign_in_anonymous()
    txn = str(__import__("uuid").uuid4().int)[:15]      # unique per run (no dependency on a freshly reset database)
    p = transaction_payload(txn_id=txn, account_token=apple_account_token(s["account_id"]))
    jws = chain.sign(p)
    assert svc.submit_apple(s["access_token"], {"signed_transaction": jws, "product_id": "beamshift_gems_300"})["fulfilled"]
    r = svc.submit_apple(other["access_token"], {"signed_transaction": jws, "product_id": "beamshift_gems_300"})
    assert r["state"] == "REJECTED"      # binding fails first; the DB uniqueness is the backstop (tested directly elsewhere)
    with connect() as c:
        with pytest.raises(Exception) as ei:
            fulfill(c, other["account_id"], store="app_store", txn=txn)
        assert "PURCHASE_OWNED_BY_OTHER_ACCOUNT" in str(ei.value)
    assert wallet(other["account_id"])["balance"] == 0


def test_refund_notification_flow(chain, env):
    auth, s, svc = env
    cl, txn = claim(chain, s, product="beamshift_gems_300")
    svc.submit_apple(s["access_token"], cl)
    n = notification_payload(chain, "REFUND", transaction_payload(txn_id=txn, product_id="beamshift_gems_300",
                                                                  account_token=apple_account_token(s["account_id"]), revoked=True))
    notif, t = svc.apple.verify_notification(chain.sign(n))
    assert str(notif.notificationType.value) == "REFUND" and t.transactionId == txn
    r = svc.apply_refund(store="app_store", event_id=notif.notificationUUID, txn=t.transactionId, policy="debt")
    assert r["debited"] == 300 and r["shortfall"] == 0 and r["duplicate"] is False
    again = svc.apply_refund(store="app_store", event_id=notif.notificationUUID, txn=t.transactionId, policy="debt")
    assert again["duplicate"] is True
    assert wallet(s["account_id"])["purchased"] == 0
    # a repeated purchase callback after the refund must not re-credit
    r3 = svc.submit_apple(s["access_token"], cl)     # library now sees the original (unrevoked) JWS: DB dedupe still blocks
    assert r3["duplicate"] is True and wallet(s["account_id"])["purchased"] == 0
    assert r3["fulfilled"] is True  # reports the existing fulfilment record, not a new credit
    assert ledger_rows(s["account_id"], "purchase_credit") == 1


def test_unfinished_transaction_recovery_is_idempotent(chain, env):
    """Models StoreKit redelivering an unfinished transaction after a crash: the same JWS is submitted again later."""
    auth, s, svc = env
    cl, _ = claim(chain, s)
    svc.hooks["after_commit"] = lambda: (_ for _ in ()).throw(TimeoutError("response lost after commit"))
    with pytest.raises(TimeoutError):
        svc.submit_apple(s["access_token"], cl)
    svc.hooks["after_commit"] = None
    r = svc.submit_apple(s["access_token"], cl)
    assert r["duplicate"] is True and wallet(s["account_id"])["purchased"] == 300


def test_library_exposes_what_the_plan_needs():
    from appstoreserverlibrary.signed_data_verifier import SignedDataVerifier
    for m in ("verify_and_decode_signed_transaction", "verify_and_decode_notification",
              "verify_and_decode_renewal_info", "verify_and_decode_app_transaction"):
        assert hasattr(SignedDataVerifier, m), m
