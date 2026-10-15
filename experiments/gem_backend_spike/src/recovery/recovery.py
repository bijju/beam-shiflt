"""Recovery-code design (EXPERIMENTAL).

* 160 bits from `secrets` (CSPRNG), rendered as 8 groups of 4 base32 chars (Crockford-free RFC4648 alphabet).
* Stored only as HMAC-SHA256(server pepper, normalised code). The code has so much entropy that rate limiting, not
  hash cost, is what stops online guessing; the pepper stops an offline attacker with only a DB dump from confirming guesses.
* Single use + automatic rotation: redeeming a code returns the account and a NEW code; the old one is dead (replay rejected).
* One code maps to exactly one account (UNIQUE code_hash); one active code per account (partial unique index).
"""
import base64
import hashlib
import hmac
import secrets

from common import RECOVERY_PEPPER, connect

CODE_BYTES = 20  # 160 bits


def generate_code() -> str:
    raw = base64.b32encode(secrets.token_bytes(CODE_BYTES)).decode().rstrip("=")   # 32 chars
    return "-".join(raw[i:i + 4] for i in range(0, len(raw), 4))


def normalise(code: str) -> str:
    return "".join(code.upper().split()).replace("-", "")


def hash_code(code: str, pepper: bytes = RECOVERY_PEPPER) -> str:
    return hmac.new(pepper, normalise(code).encode(), hashlib.sha256).hexdigest()


class RecoveryService:
    def __init__(self, pepper: bytes = RECOVERY_PEPPER):
        self.pepper = pepper

    def issue(self, account_id) -> str:
        """Create (or rotate to) a fresh recovery code. Returns the plaintext ONCE; only its hash is stored."""
        code = generate_code()
        with connect("service") as c:
            c.execute("select app.create_recovery_code(%s,%s)", (account_id, hash_code(code, self.pepper)))
            c.commit()
        return code

    def redeem(self, code: str, client_key: str, *, max_fail=5, global_max=200) -> dict:
        """Reinstall flow: a fresh install with no session presents the code. On success the caller creates a new session
        for the returned account and shows the NEW code to the player."""
        new_code = generate_code()
        with connect("service") as c:
            res = c.execute("select app.redeem_recovery_code(%s,%s,%s,%s,'15 minutes',%s)",
                            (hash_code(code, self.pepper), hash_code(new_code, self.pepper), client_key, max_fail,
                             global_max)).fetchone()[0]
            c.commit()
        if res.get("ok"):
            res["new_code"] = new_code
        return res
