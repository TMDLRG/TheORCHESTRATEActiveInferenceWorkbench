"""scripts/docker_smoke.sh against a stub container CLI that records its arguments.

* The script exports MSYS_NO_PATHCONV=1 (so `docker exec ... /licenses/...` reaches the
  container unchanged). Under Git Bash that also stopped the conversion of its own
  repository path: `docker build` got `/c/Users/...` and answered `unable to prepare
  context: path "/c/Users/..." not found`, so the smoke test could not run on Windows.
  This test, a native program like docker, must be able to open the context and the
  Dockerfile it was given.
* The image declares `VOLUME /data`, so `docker run` makes an anonymous volume; the
  cleanup must remove it with the container (`rm -f -v`), or every run leaves one behind.
"""
from __future__ import annotations

from pathlib import Path

import pytest

from conftest import REPO, needs_bash, run_bash

STUB = """#!/usr/bin/env bash
printf '%s\\n' "$@" > "$RECORD.$1"
[[ "$1" == build || "$1" == rm ]] && exit 0
exit 1
"""


@pytest.fixture
def smoke_run(tmp_path):
    """Run the script with the stub. `run` fails in the stub, so the script stops right
    after the build (set -e) and its EXIT trap cleans up."""
    record = tmp_path / "args"
    cli = tmp_path / "fakecli"
    cli.write_text(STUB, newline="\n")
    cli.chmod(0o755)
    result = run_bash(
        [(REPO / "scripts" / "docker_smoke.sh").as_posix(), "orcworkbench:test"],
        env={"CONTAINER_CLI": cli.as_posix(), "RECORD": record.as_posix()},
    )

    def args(command):
        path = Path(f"{record}.{command}")
        assert path.exists(), f"no `{command}` call; stderr: {result.stderr}"
        return path.read_text().splitlines()

    return args


@needs_bash
def test_build_context_is_a_path_the_container_cli_can_open(smoke_run):
    args = smoke_run("build")
    context = Path(args[-1])
    dockerfile = Path(args[args.index("-f") + 1])
    assert context.is_dir(), f"build context {args[-1]!r} cannot be opened"
    assert (context / "Dockerfile").is_file()
    assert dockerfile.is_file(), f"Dockerfile {dockerfile} cannot be opened"
    assert context.resolve() == REPO.resolve()


@needs_bash
def test_cleanup_removes_the_containers_anonymous_volume(smoke_run):
    args = smoke_run("rm")
    assert "-f" in args and "-v" in args, f"cleanup ran `rm {' '.join(args)}`"
