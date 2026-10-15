"""Apple verification FEASIBILITY harness (EXPERIMENTAL, synthetic only).

Generates a throwaway P-256 CA chain (root -> intermediate -> leaf, with the Apple marker OIDs the official library
checks) and signs synthetic StoreKit-2 style JWS transactions/notifications. Verification is done by the OFFICIAL
`app-store-server-library` (SignedDataVerifier) pinned to OUR synthetic root, with online OCSP checks disabled.
No Apple credential is used and no Apple endpoint is contacted. Apple's real roots, OCSP behaviour, and the real
payload edge-cases are UNVERIFIED. The iOS CLIENT plugin blocker (godot-store-kit never exposes consumables and
auto-finishes them) is NOT addressed by anything here.
"""
import base64
import datetime as dt
import json
import time
import uuid

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.asymmetric.utils import decode_dss_signature
from cryptography.x509.oid import NameOID

from appstoreserverlibrary.models.Environment import Environment
from appstoreserverlibrary.signed_data_verifier import SignedDataVerifier, VerificationException

BUNDLE_ID = "com.foursagez.beamshift"
LEAF_OID = x509.ObjectIdentifier("1.2.840.113635.100.6.11.1")          # Apple "Mac App Store receipt signing" marker
INTERMEDIATE_OID = x509.ObjectIdentifier("1.2.840.113635.100.6.2.1")   # Apple WWDR intermediate marker


def _b64u(b: bytes) -> str:
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


class SyntheticChain:
    def __init__(self, *, root_name="Spike Synthetic Root", valid_days=30, not_before_offset_days=-1):
        now = dt.datetime.now(dt.timezone.utc)
        nb, na = now + dt.timedelta(days=not_before_offset_days), now + dt.timedelta(days=valid_days)
        self.root_key, self.int_key, self.leaf_key = (ec.generate_private_key(ec.SECP256R1()) for _ in range(3))

        def cert(subject_cn, key, issuer_cn, issuer_key, *, ca, oid=None, path_len=None):
            b = (x509.CertificateBuilder()
                 .subject_name(x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, subject_cn)]))
                 .issuer_name(x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, issuer_cn)]))
                 .public_key(key.public_key()).serial_number(x509.random_serial_number())
                 .not_valid_before(nb).not_valid_after(na)
                 .add_extension(x509.BasicConstraints(ca=ca, path_length=path_len), critical=True)
                 .add_extension(x509.SubjectKeyIdentifier.from_public_key(key.public_key()), critical=False)
                 .add_extension(x509.AuthorityKeyIdentifier.from_issuer_public_key(issuer_key.public_key()), critical=False))
            b = b.add_extension(x509.KeyUsage(digital_signature=not ca, key_cert_sign=ca, crl_sign=ca, content_commitment=False,
                                              key_encipherment=False, data_encipherment=False, key_agreement=False,
                                              encipher_only=False, decipher_only=False), critical=True)
            if oid:
                b = b.add_extension(x509.UnrecognizedExtension(oid, b"\x05\x00"), critical=False)
            return b.sign(issuer_key, hashes.SHA256())

        self.root = cert(root_name, self.root_key, root_name, self.root_key, ca=True)
        self.inter = cert("Spike Synthetic Intermediate", self.int_key, root_name, self.root_key, ca=True,
                          oid=INTERMEDIATE_OID, path_len=0)
        self.leaf = cert("Spike Synthetic Leaf", self.leaf_key, "Spike Synthetic Intermediate", self.int_key, ca=False,
                         oid=LEAF_OID)

    def root_der(self) -> bytes:
        return self.root.public_bytes(serialization.Encoding.DER)

    def sign(self, payload: dict, *, key=None, include_chain=True) -> str:
        header = {"alg": "ES256", "typ": "JWT"}
        if include_chain:
            header["x5c"] = [base64.b64encode(c.public_bytes(serialization.Encoding.DER)).decode()
                             for c in (self.leaf, self.inter, self.root)]
        h, p = _b64u(json.dumps(header).encode()), _b64u(json.dumps(payload).encode())
        der = (key or self.leaf_key).sign(f"{h}.{p}".encode(), ec.ECDSA(hashes.SHA256()))
        r, s = decode_dss_signature(der)
        return f"{h}.{p}.{_b64u(r.to_bytes(32, 'big') + s.to_bytes(32, 'big'))}"


def transaction_payload(*, txn_id, product_id="beamshift_gems_300", account_token="", bundle_id=BUNDLE_ID, quantity=1,
                        environment="Sandbox", revoked=False, kind="Consumable") -> dict:
    now_ms = int(time.time() * 1000)
    p = {"transactionId": str(txn_id), "originalTransactionId": str(txn_id), "bundleId": bundle_id,
         "productId": product_id, "purchaseDate": now_ms, "originalPurchaseDate": now_ms, "quantity": quantity,
         "type": kind, "inAppOwnershipType": "PURCHASED", "signedDate": now_ms, "environment": environment,
         "storefront": "IND", "storefrontId": "143467", "transactionReason": "PURCHASE"}
    if account_token:
        p["appAccountToken"] = account_token
    if revoked:
        p["revocationDate"] = now_ms
        p["revocationReason"] = 0
    return p


def notification_payload(chain: SyntheticChain, ntype: str, txn_payload: dict, *, subtype=None, uuid_=None,
                         bundle_id=BUNDLE_ID) -> dict:
    return {"notificationType": ntype, "subtype": subtype, "notificationUUID": uuid_ or str(uuid.uuid4()),
            "version": "2.0", "signedDate": int(time.time() * 1000),
            "data": {"environment": txn_payload["environment"], "bundleId": bundle_id,
                     "signedTransactionInfo": chain.sign(txn_payload)}}


class AppleVerifier:
    """Thin wrapper over the official library. Outcome vocabulary matches GoogleVerifier's Decision for the service layer."""

    def __init__(self, root_der: bytes, *, environment=Environment.SANDBOX, bundle_id=BUNDLE_ID):
        self.v = SignedDataVerifier([root_der], False, environment, bundle_id)

    def verify_transaction(self, jws: str, *, claimed_product: str, expected_account_token: str) -> dict:
        try:
            t = self.v.verify_and_decode_signed_transaction(jws)
        except VerificationException as e:
            return {"outcome": "REJECTED", "reason": "VERIFICATION_FAILED:" + type(e.status).__name__ if hasattr(e, "status") else "VERIFICATION_FAILED"}
        except Exception as e:  # malformed JWS etc.
            return {"outcome": "REJECTED", "reason": "MALFORMED:" + type(e).__name__}
        if t.revocationDate:
            return {"outcome": "REFUNDED", "reason": "REVOKED", "txn": t.transactionId}
        if t.productId != claimed_product:
            return {"outcome": "REJECTED", "reason": "PRODUCT_MISMATCH"}
        if (t.quantity or 1) != 1:
            return {"outcome": "REJECTED", "reason": "INVALID_QUANTITY"}
        if t.appAccountToken != expected_account_token:
            return {"outcome": "REJECTED", "reason": "ACCOUNT_BINDING_FAILED"}
        if not t.transactionId:
            return {"outcome": "REJECTED", "reason": "MISSING_TRANSACTION_IDENTITY"}
        env = "sandbox" if getattr(t.environment, "value", t.environment) in ("Sandbox", "Xcode") else "production"
        return {"outcome": "VERIFIED", "txn": t.transactionId, "product_id": t.productId, "quantity": 1, "env": env}

    def verify_notification(self, jws: str):
        """Returns (notification, decoded transaction) or raises VerificationException."""
        n = self.v.verify_and_decode_notification(jws)
        t = self.v.verify_and_decode_signed_transaction(n.data.signedTransactionInfo)
        return n, t
