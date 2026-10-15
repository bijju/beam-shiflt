"""Google Play verification TEST DOUBLE + the verifier that consumes it (EXPERIMENTAL).

No network, no Google credentials, no real purchase is read, acknowledged or consumed. The response shape is modelled on
the public Play Developer API `purchases.productsv2.getproductpurchasev2` from memory of the docs and is UNVERIFIED against
the live API. Production interface (NOT implemented here): the same `GooglePlayClient.get_purchase(package, token)`
protocol backed by a service-account-authenticated HTTPS client, followed (after durable fulfilment) by consume/acknowledge.

Trust model: every value arriving from the client (token, product id, package name, claimed gems) is an untrusted claim.
Only the verifier's Decision may authorise fulfilment, and the DB function re-checks product/identity/quantity itself.
"""
from dataclasses import dataclass, field
from typing import Callable, Optional

from common import sha256_hex

EXPECTED_PACKAGE = "com.foursagez.beamshift"


class GoogleError(Exception):
    retryable = False


class GoogleTimeout(GoogleError):
    retryable = True


class GoogleServerError(GoogleError):      # HTTP 5xx / 429
    retryable = True


class GooglePermanentError(GoogleError):   # HTTP 4xx: invalid token, not found, gone
    retryable = False


SCENARIOS = ("valid", "invalid", "pending", "cancelled", "refunded", "wrong_package", "wrong_product", "expired",
             "unavailable", "timeout", "retryable_error", "permanent_error")


class GooglePlaySimulator:
    def __init__(self):
        self.records: dict[str, dict] = {}
        self.calls: list[str] = []          # token hashes seen, never raw tokens

    def register(self, token: str, scenario: str = "valid", *, product_id="beamshift_gems_300", binding="",
                 order_id=None, quantity=1, transient_failures=0):
        assert scenario in SCENARIOS, scenario
        self.records[token] = dict(scenario=scenario, product_id=product_id, binding=binding,
                                   order_id=order_id or "GPA.synthetic-" + sha256_hex(token)[:12], quantity=quantity,
                                   failures_left=transient_failures)

    def get_purchase(self, package: str, token: str) -> dict:
        self.calls.append(sha256_hex(token))
        rec = self.records.get(token)
        if rec is None:
            raise GooglePermanentError("404 purchase token not found")
        sc = rec["scenario"]
        if rec["failures_left"] > 0:        # transient failures first, then the scenario's real answer
            rec["failures_left"] -= 1
            raise GoogleServerError("503 transient")
        if sc == "timeout":
            raise GoogleTimeout("deadline exceeded")
        if sc in ("retryable_error", "unavailable"):
            raise GoogleServerError("503 backend unavailable")
        if sc == "permanent_error":
            raise GooglePermanentError("400 invalid argument")
        if sc == "expired":
            raise GooglePermanentError("410 purchase no longer available")
        if sc in ("invalid",) or (sc == "wrong_package" and package == EXPECTED_PACKAGE):
            raise GooglePermanentError("400 token does not belong to this package")
        state = {"pending": "PENDING", "cancelled": "CANCELLED", "refunded": "CANCELLED"}.get(sc, "PURCHASED")
        product = "beamshift_gems_9999" if sc == "wrong_product" else rec["product_id"]
        return {
            "kind": "androidpublisher#productPurchaseV2",
            "orderId": rec["order_id"],
            "purchaseStateContext": {"purchaseState": state},
            "productLineItem": [{"productId": product, "productOfferDetails": {"quantity": rec["quantity"]}}],
            "obfuscatedExternalAccountId": rec["binding"],
            "refunded": sc == "refunded",
            "testPurchaseContext": {"fopType": "TEST"},
        }


@dataclass
class Decision:
    outcome: str                      # VERIFIED | PENDING | REJECTED | REFUNDED | RETRY_LATER
    reason: str = ""
    product_id: Optional[str] = None
    quantity: int = 0
    order_id: Optional[str] = None
    token_hash: str = ""
    attempts: int = 0
    result_class: str = "invalid"     # purchase_verification_attempts.result value
    events: list = field(default_factory=list)


class GoogleVerifier:
    def __init__(self, client, *, expected_package=EXPECTED_PACKAGE, max_attempts=3,
                 sleep: Callable[[float], None] = lambda s: None):
        self.client, self.expected_package, self.max_attempts, self.sleep = client, expected_package, max_attempts, sleep

    def verify(self, *, token: str, claimed_package: str, claimed_product: str, expected_binding: str) -> Decision:
        th = sha256_hex(token) if token else ""
        if not token:
            return Decision("REJECTED", "MISSING_TRANSACTION_IDENTITY", token_hash=th)
        if claimed_package != self.expected_package:
            return Decision("REJECTED", "WRONG_PACKAGE", token_hash=th)
        resp, attempts, last = None, 0, None
        for attempts in range(1, self.max_attempts + 1):
            try:
                resp = self.client.get_purchase(self.expected_package, token)
                break
            except GoogleError as e:
                last = e
                if not e.retryable:
                    return Decision("REJECTED", "VERIFICATION_REJECTED:" + str(e)[:3], token_hash=th, attempts=attempts,
                                    result_class="permanent_error")
                self.sleep(min(2 ** attempts * 0.1, 2.0))
        if resp is None:   # retryable errors exhausted: nothing is credited, the claim stays recoverable
            return Decision("RETRY_LATER", "VERIFIER_UNAVAILABLE", token_hash=th, attempts=attempts,
                            result_class="retryable_error")
        state = resp["purchaseStateContext"]["purchaseState"]
        items = resp["productLineItem"]
        if resp.get("refunded"):
            return Decision("REFUNDED", "STORE_REFUNDED", token_hash=th, attempts=attempts, result_class="refunded")
        if state == "PENDING":
            return Decision("PENDING", "PURCHASE_PENDING", token_hash=th, attempts=attempts, result_class="pending")
        if state != "PURCHASED":
            return Decision("REJECTED", "PURCHASE_NOT_COMPLETED", token_hash=th, attempts=attempts)
        if len(items) != 1:
            return Decision("REJECTED", "UNEXPECTED_LINE_ITEMS", token_hash=th, attempts=attempts)
        pid, qty = items[0]["productId"], items[0]["productOfferDetails"]["quantity"]
        if pid != claimed_product:
            return Decision("REJECTED", "PRODUCT_MISMATCH", token_hash=th, attempts=attempts)
        if qty != 1:
            return Decision("REJECTED", "INVALID_QUANTITY", token_hash=th, attempts=attempts)
        if resp.get("obfuscatedExternalAccountId") != expected_binding:
            return Decision("REJECTED", "ACCOUNT_BINDING_FAILED", token_hash=th, attempts=attempts)
        return Decision("VERIFIED", "", product_id=pid, quantity=qty, order_id=resp["orderId"], token_hash=th,
                        attempts=attempts, result_class="ok")
