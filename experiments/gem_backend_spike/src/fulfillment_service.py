"""Service layer standing in for the (UNVERIFIED, not runnable here) Supabase Edge Function.

Request flow for a purchase claim:  session -> untrusted claim checks -> store verification (trusted double)
-> record attempt -> privileged DB fulfilment (single transaction) -> [store consume/finish: NOT performed in the spike].
It keeps the four states separate in its result: verified / fulfilled / store_completed / client_confirmed.
"""
import time
import uuid

import psycopg

from common import account_binding, apple_account_token, connect, err_code, sha256_hex
from identity import AuthError

PRODUCT_GEMS_CATALOG_CHECK = None  # the service never carries a gem amount; the DB catalog is the only source


class FulfillmentService:
    def __init__(self, auth, google_verifier=None, apple_verifier=None):
        self.auth, self.google, self.apple = auth, google_verifier, apple_verifier
        self.hooks = {"before_commit": None, "after_commit": None}   # fault injection for failure tests

    # -- helpers ---------------------------------------------------------------------------------------------
    def _result(self, state, **kw):
        base = {"state": state, "verified": False, "fulfilled": False, "store_completed": False,
                "client_confirmed": False, "error": None}
        base.update(kw)
        return base

    def _session(self, access_token, claim):
        try:
            acct = self.auth.validate(access_token)
        except AuthError as e:
            return None, self._result("REJECTED", error=e.code)
        if claim.get("account_id") not in (None, "", str(acct)):      # account-id substitution attempt
            return None, self._result("REJECTED", error="ACCOUNT_ID_MISMATCH")
        return acct, None

    def _attempt(self, c, acct, store, evidence, d_class, err, attempts, ms):
        c.execute("select app.record_verification_attempt(%s,%s,%s,%s,%s,%s,%s)",
                  (acct, store, evidence, d_class, err or None, attempts, ms))

    def _commit_with_hooks(self, c):
        if self.hooks["before_commit"]:
            self.hooks["before_commit"]()      # may raise: simulates timeout/crash BEFORE commit
        c.commit()
        if self.hooks["after_commit"]:
            self.hooks["after_commit"]()       # may raise: simulates a lost response AFTER commit

    # -- Google ----------------------------------------------------------------------------------------------
    def submit_google(self, access_token: str, claim: dict) -> dict:
        acct, bad = self._session(access_token, claim)
        if bad:
            return bad
        t0 = time.perf_counter()
        d = self.google.verify(token=claim.get("purchase_token") or "", claimed_package=claim.get("package_name", ""),
                               claimed_product=claim.get("product_id", ""), expected_binding=account_binding(acct))
        ms = int((time.perf_counter() - t0) * 1000)
        with connect("service") as c:
            self._attempt(c, acct, "google_play", d.token_hash or "none", d.result_class,
                          d.reason if d.outcome != "VERIFIED" else None, d.attempts, ms)
            c.commit()
        if d.outcome == "RETRY_LATER":
            return self._result("RETRY_LATER", error=d.reason)
        if d.outcome == "PENDING":
            return self._result("PENDING", error=d.reason)
        if d.outcome == "REFUNDED":
            return self._result("REFUNDED", error=d.reason, verified=False)
        if d.outcome != "VERIFIED":
            return self._result("REJECTED", error=d.reason)
        # The client may send a gem count; it is never used. A mismatch is treated as tampering and rejected.
        if "claimed_gems" in claim and not self._claimed_gems_match(d.product_id, claim["claimed_gems"]):
            return self._result("REJECTED", error="GEM_QUANTITY_MISMATCH")
        with connect("service") as c:
            try:
                res = c.execute("select app.fulfill_purchase(%s,'google_play',null,%s,%s,%s,'test',%s,true)",
                                (acct, d.token_hash, d.order_id, d.product_id, d.quantity)).fetchone()[0]
                self._commit_with_hooks(c)
            except psycopg.Error as e:
                c.rollback()
                return self._result("REJECTED", error=err_code(e), verified=True)
        return self._result("FULFILLED", verified=True, fulfilled=True, purchase_id=res["purchase_id"],
                            duplicate=res["duplicate"], wallet=res["wallet"],
                            store_completed=res["status"] == "store_completed")

    def _claimed_gems_match(self, product_id, claimed) -> bool:
        with connect("service") as c:
            row = c.execute("select gems from gem.products where product_id=%s", (product_id,)).fetchone()
        return row is not None and row[0] == claimed

    # -- Apple -----------------------------------------------------------------------------------------------
    def submit_apple(self, access_token: str, claim: dict) -> dict:
        acct, bad = self._session(access_token, claim)
        if bad:
            return bad
        v = self.apple.verify_transaction(claim.get("signed_transaction", ""), claimed_product=claim.get("product_id", ""),
                                          expected_account_token=apple_account_token(acct))
        evidence = v.get("txn") or sha256_hex(claim.get("signed_transaction", ""))[:32]
        if v["outcome"] != "VERIFIED":
            with connect("service") as c:
                self._attempt(c, acct, "app_store", evidence, "refunded" if v["outcome"] == "REFUNDED" else "invalid",
                              v.get("reason"), 1, 0)
                c.commit()
            return self._result(v["outcome"], error=v.get("reason"))
        with connect("service") as c:
            self._attempt(c, acct, "app_store", evidence, "ok", None, 1, 0)
            try:
                res = c.execute("select app.fulfill_purchase(%s,'app_store',%s,null,null,%s,%s,%s,true)",
                                (acct, v["txn"], v["product_id"], v["env"], v["quantity"])).fetchone()[0]
                self._commit_with_hooks(c)
            except psycopg.Error as e:
                c.rollback()
                return self._result("REJECTED", error=err_code(e), verified=True)
        return self._result("FULFILLED", verified=True, fulfilled=True, purchase_id=res["purchase_id"],
                            duplicate=res["duplicate"], wallet=res["wallet"])

    # -- store events (refund notifications) -----------------------------------------------------------------
    def apply_refund(self, *, store, event_id, txn=None, token=None, kind="refund", policy="debt") -> dict:
        with connect("service") as c:
            try:
                r = c.execute("select app.apply_refund(%s,%s,%s,%s,%s,%s)",
                              (store, event_id, txn, sha256_hex(token) if token else None, kind, policy)).fetchone()[0]
                c.commit()
                return r
            except psycopg.Error as e:
                c.rollback()
                return {"error": err_code(e)}
