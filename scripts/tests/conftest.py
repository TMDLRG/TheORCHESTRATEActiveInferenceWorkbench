import shutil
import subprocess
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "scripts"))
BASH = shutil.which("bash")

needs_bash = pytest.mark.skipif(BASH is None, reason="bash not available")


def run_bash(args, cwd=None, env=None, timeout=60, **kw):
    import os

    full_env = dict(os.environ)
    full_env.update(env or {})
    return subprocess.run(
        [BASH, *args], cwd=cwd, env=full_env, capture_output=True, text=True, timeout=timeout, **kw
    )


@pytest.fixture
def repo():
    return REPO
