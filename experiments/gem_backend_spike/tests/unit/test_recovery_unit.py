import inspect
import re

import recovery
from recovery import CODE_BYTES, generate_code, hash_code, normalise


def test_code_format_and_entropy():
    codes = {generate_code() for _ in range(2000)}
    assert len(codes) == 2000
    assert all(re.fullmatch(r"([A-Z2-7]{4}-){7}[A-Z2-7]{4}", c) for c in codes)
    assert CODE_BYTES * 8 == 160


def test_hash_is_peppered_deterministic_and_not_plaintext():
    c = generate_code()
    assert hash_code(c) == hash_code(c.lower()) == hash_code(c.replace("-", " "))
    assert hash_code(c) != hash_code(c, pepper=b"other") and len(hash_code(c)) == 64
    assert normalise(c) not in hash_code(c)


def test_uses_csprng_module():
    src = inspect.getsource(recovery)
    assert "secrets.token_bytes" in src and "import random" not in src
