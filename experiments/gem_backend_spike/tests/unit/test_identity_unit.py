import jwt
import pytest

from common import JWT_SECRET
from identity import AnonAuth, AuthError


class Clock:
    def __init__(self, t=1_800_000_000.0):
        self.t = t

    def __call__(self):
        return self.t


def test_sign_in_validate_and_isolation():
    auth = AnonAuth()
    s1, s2 = auth.sign_in_anonymous(), auth.sign_in_anonymous()
    assert auth.validate(s1["access_token"]) == s1["account_id"] != auth.validate(s2["access_token"])


def test_expiry_and_refresh_rotation():
    clk = Clock()
    auth = AnonAuth(access_ttl=3600, clock=clk)
    s = auth.sign_in_anonymous()
    clk.t += 3599
    assert auth.validate(s["access_token"]) == s["account_id"]
    clk.t += 2
    with pytest.raises(AuthError) as e:
        auth.validate(s["access_token"])
    assert e.value.code == "TOKEN_EXPIRED"
    s2 = auth.refresh(s["refresh_token"])
    assert s2["account_id"] == s["account_id"] and auth.validate(s2["access_token"]) == s["account_id"]
    assert s2["refresh_token"] != s["refresh_token"]


def test_refresh_reuse_revokes_the_family():
    auth = AnonAuth(clock=Clock())
    s = auth.sign_in_anonymous()
    s2 = auth.refresh(s["refresh_token"])
    with pytest.raises(AuthError) as e:
        auth.refresh(s["refresh_token"])           # replay of an already-rotated token
    assert e.value.code == "REFRESH_REUSE_DETECTED"
    with pytest.raises(AuthError):
        auth.refresh(s2["refresh_token"])          # the legitimate successor is dead too


def test_refresh_expiry_and_garbage():
    clk = Clock()
    auth = AnonAuth(refresh_ttl=100, clock=clk)
    s = auth.sign_in_anonymous()
    clk.t += 101
    with pytest.raises(AuthError) as e:
        auth.refresh(s["refresh_token"])
    assert e.value.code == "REFRESH_EXPIRED"
    with pytest.raises(AuthError):
        auth.refresh("nonsense")


def test_tampered_forged_and_alg_none_tokens_rejected():
    auth = AnonAuth()
    good = auth.sign_in_anonymous()["access_token"]
    other = auth.sign_in_anonymous()["account_id"]
    claims = {"sub": str(other), "role": "authenticated", "aud": "authenticated", "iat": 1, "exp": 4_000_000_000}
    forged = jwt.encode(claims, "wrong-secret", algorithm="HS256")
    none_tok = jwt.encode(claims, None, algorithm="none")
    svc_role = jwt.encode(dict(claims, role="service_role"), JWT_SECRET, algorithm="HS256")
    head, body, sig = good.split(".")
    for bad in (forged, none_tok, svc_role, head + "." + body + "." + sig[:-3] + "AAA", "", "a.b.c", good + "x"):
        with pytest.raises(AuthError):
            auth.validate(bad)
