import os
import subprocess

import pytest

from common import ROOT
import helpers


@pytest.fixture(scope="session", autouse=True)
def fresh_database():
    """Recreate the throwaway gem_spike database from the migrations before the run (assumes scripts/pg.sh start)."""
    if os.environ.get("SPIKE_SKIP_RESET") or os.environ.get("SPIKE_TARGET") == "supabase":   # supabase: run `supabase db reset` first
        yield
        return
    env = dict(os.environ)
    r = subprocess.run(["bash", "scripts/pg.sh", "reset"], cwd=ROOT, capture_output=True, text=True, env=env)
    assert "reset-ok" in r.stdout, r.stdout + r.stderr
    yield
    helpers.write_metrics()
