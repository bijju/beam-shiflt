"""EMULATION of anonymous-session behaviour (sign-in, JWT validation, expiry, refresh rotation, reuse detection).

This is NOT Supabase Auth. Supabase Auth could not run here (no Docker). This module only exercises the *contract*
the backend needs from an anonymous-auth provider: a stable account uuid, short-lived access tokens, rotating
refresh tokens with reuse detection. Whether Supabase Auth provides exactly these semantics is UNVERIFIED.
"""
import datetime as dt
import secrets
import time
import uuid

import jwt  # PyJWT

from common import JWT_SECRET, connect, sha256_hex


class AuthError(Exception):
    def __init__(self, code: str):
        super().__init__(code)
        self.code = code


class AnonAuth:
    def __init__(self, *, secret=JWT_SECRET, access_ttl=3600, refresh_ttl=60 * 86400, clock=time.time):
        self.secret, self.access_ttl, self.refresh_ttl, self.clock = secret, access_ttl, refresh_ttl, clock

    def _ts(self, t):
        return dt.datetime.fromtimestamp(t, dt.timezone.utc)

    def _access(self, account_id) -> str:
        now = int(self.clock())
        return jwt.encode({"sub": str(account_id), "role": "authenticated", "aud": "authenticated",
                           "is_anonymous": True, "iat": now, "exp": now + self.access_ttl}, self.secret, algorithm="HS256")

    def _issue_refresh(self, c, account_id, family):
        tok = secrets.token_urlsafe(32)
        now = self.clock()
        c.execute("insert into emu_auth.sessions(refresh_hash, family_id, account_id, issued_at, expires_at) "
                  "values (%s,%s,%s,%s,%s)",
                  (sha256_hex(tok), family, account_id, self._ts(now), self._ts(now + self.refresh_ttl)))
        return tok

    def sign_in_anonymous(self) -> dict:
        acct = uuid.uuid4()
        with connect("service") as c:
            c.execute("select app.create_account(%s)", (acct,))
            rt = self._issue_refresh(c, acct, uuid.uuid4())
            c.commit()
        return {"account_id": acct, "access_token": self._access(acct), "refresh_token": rt}

    def session_for_account(self, account_id) -> dict:
        """New session for an EXISTING account (used after a successful recovery-code redemption)."""
        with connect("service") as c:
            rt = self._issue_refresh(c, account_id, uuid.uuid4())
            c.commit()
        return {"account_id": account_id, "access_token": self._access(account_id), "refresh_token": rt}

    def validate(self, access_token: str) -> uuid.UUID:
        try:
            claims = jwt.decode(access_token, self.secret, algorithms=["HS256"], audience="authenticated",
                                options={"require": ["exp", "sub", "iat"], "verify_exp": False, "verify_iat": False})
        except jwt.PyJWTError:
            raise AuthError("INVALID_TOKEN")
        if claims["exp"] <= self.clock():   # explicit, so tests can drive the injected clock
            raise AuthError("TOKEN_EXPIRED")
        if claims.get("role") != "authenticated":
            raise AuthError("INVALID_TOKEN")
        try:
            return uuid.UUID(claims["sub"])
        except ValueError:
            raise AuthError("INVALID_TOKEN")

    def refresh(self, refresh_token: str) -> dict:
        h = sha256_hex(refresh_token)
        with connect("service") as c:
            row = c.execute("select family_id, account_id, expires_at, used_at, revoked_at from emu_auth.sessions "
                            "where refresh_hash=%s for update", (h,)).fetchone()
            if row is None:
                raise AuthError("INVALID_REFRESH")
            family, acct, exp, used, revoked = row
            if revoked is not None:
                raise AuthError("INVALID_REFRESH")
            if used is not None:   # reuse of a rotated token => assume theft, kill the whole family
                c.execute("update emu_auth.sessions set revoked_at=%s where family_id=%s", (self._ts(self.clock()), family))
                c.commit()
                raise AuthError("REFRESH_REUSE_DETECTED")
            if exp.timestamp() <= self.clock():
                raise AuthError("REFRESH_EXPIRED")
            c.execute("update emu_auth.sessions set used_at=%s where refresh_hash=%s", (self._ts(self.clock()), h))
            new_rt = self._issue_refresh(c, acct, family)
            c.commit()
        return {"account_id": acct, "access_token": self._access(acct), "refresh_token": new_rt}
