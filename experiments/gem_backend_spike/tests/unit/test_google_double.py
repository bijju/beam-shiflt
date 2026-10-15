import uuid

import pytest

from common import account_binding, sha256_hex
from google_sim import EXPECTED_PACKAGE, GooglePlaySimulator, GoogleVerifier, SCENARIOS


def setup(scenario="valid", **kw):
    sim = GooglePlaySimulator()
    acct = uuid.uuid4()
    tok = "t-" + str(uuid.uuid4())
    sim.register(tok, scenario, binding=kw.pop("binding", account_binding(acct)), **kw)
    sleeps = []
    return sim, GoogleVerifier(sim, sleep=sleeps.append), acct, tok, sleeps


def verify(v, acct, tok, product="beamshift_gems_300", package=EXPECTED_PACKAGE):
    return v.verify(token=tok, claimed_package=package, claimed_product=product, expected_binding=account_binding(acct))


def test_valid():
    sim, v, a, t, _ = setup()
    d = verify(v, a, t)
    assert (d.outcome, d.product_id, d.quantity, d.attempts, d.result_class) == ("VERIFIED", "beamshift_gems_300", 1, 1, "ok")
    assert d.token_hash == sha256_hex(t)


@pytest.mark.parametrize("scenario,outcome,reason", [
    ("invalid", "REJECTED", "VERIFICATION_REJECTED"), ("pending", "PENDING", "PURCHASE_PENDING"),
    ("cancelled", "REJECTED", "PURCHASE_NOT_COMPLETED"), ("refunded", "REFUNDED", "STORE_REFUNDED"),
    ("wrong_package", "REJECTED", "VERIFICATION_REJECTED"), ("wrong_product", "REJECTED", "PRODUCT_MISMATCH"),
    ("expired", "REJECTED", "VERIFICATION_REJECTED"), ("permanent_error", "REJECTED", "VERIFICATION_REJECTED"),
    ("unavailable", "RETRY_LATER", "VERIFIER_UNAVAILABLE"), ("timeout", "RETRY_LATER", "VERIFIER_UNAVAILABLE"),
    ("retryable_error", "RETRY_LATER", "VERIFIER_UNAVAILABLE")])
def test_scenarios(scenario, outcome, reason):
    sim, v, a, t, _ = setup(scenario)
    d = verify(v, a, t)
    assert d.outcome == outcome and d.reason.startswith(reason)


def test_all_declared_scenarios_are_covered():
    assert set(SCENARIOS) == {"valid", "invalid", "pending", "cancelled", "refunded", "wrong_package", "wrong_product",
                              "expired", "unavailable", "timeout", "retryable_error", "permanent_error"}


def test_retryable_errors_retry_with_backoff_then_give_up():
    sim, v, a, t, sleeps = setup("timeout")
    d = verify(v, a, t)
    assert d.attempts == 3 and len(sim.calls) == 3 and len(sleeps) == 3 and d.outcome == "RETRY_LATER"


def test_transient_failure_then_success():
    sim, v, a, t, sleeps = setup("valid", transient_failures=2)
    d = verify(v, a, t)
    assert d.outcome == "VERIFIED" and d.attempts == 3 and len(sleeps) == 2


def test_permanent_error_is_not_retried():
    sim, v, a, t, sleeps = setup("permanent_error")
    verify(v, a, t)
    assert len(sim.calls) == 1 and sleeps == []


def test_unknown_token_rejected_and_reused_token_verifies_identically():
    sim, v, a, t, _ = setup()
    assert verify(v, a, "never-registered").outcome == "REJECTED"
    # Verification is stateless: deduplication of a reused token is the DATABASE's job (see test_atomic_fulfillment).
    assert verify(v, a, t).outcome == verify(v, a, t).outcome == "VERIFIED"


def test_client_claims_are_untrusted():
    sim, v, a, t, _ = setup()
    assert verify(v, a, t, package="com.evil.app").reason == "WRONG_PACKAGE" and sim.calls == []
    assert verify(v, a, t, product="beamshift_gems_1600").reason == "PRODUCT_MISMATCH"
    d = v.verify(token="", claimed_package=EXPECTED_PACKAGE, claimed_product="x", expected_binding="")
    assert d.reason == "MISSING_TRANSACTION_IDENTITY"


def test_binding_mismatch_rejected():
    sim, v, a, t, _ = setup(binding="someone-elses-binding")
    assert verify(v, a, t).reason == "ACCOUNT_BINDING_FAILED"


def test_quantity_mismatch_rejected():
    sim, v, a, t, _ = setup(quantity=3)
    assert verify(v, a, t).reason == "INVALID_QUANTITY"


def test_simulator_never_records_raw_tokens():
    sim, v, a, t, _ = setup()
    verify(v, a, t)
    assert t not in "".join(sim.calls)
