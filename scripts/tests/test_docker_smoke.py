"""scripts/docker_smoke.sh hands the build context to the container CLI.

The script exports MSYS_NO_PATHCONV=1 (so `docker exec ... /licenses/...` reaches the
container unchanged). Under Git Bash that also stopped the conversion of its own
repository path: `docker build` got `/c/Users/...` and answered `unable to prepare
context: path "/c/Users/..." not found`, so the smoke test could not run on Windows.
A stub CLI records the arguments; this test, a native program like docker, must be able
to open the context and the Dockerfile it was given.
"""
from __future__ import annotations

from pathlib import Path

from conftest import REPO, needs_bash, run_bash

STUB = """#!/usr/bin/env bash
if [[ "$1" == build ]]; then printf '%s\\n' "$@" > "$RECORD"; exit 0; fi
[[ "$1" == rm ]] && exit 0
exit 1
"""


@needs_bash
def test_build_context_is_a_path_the_container_cli_can_open(tmp_path):
    record = tmp_path / "args.txt"
    cli = tmp_path / "fakecli"
    cli.write_text(STUB, newline="\n")
    cli.chmod(0o755)

    # `run` fails in the stub, so the script stops right after the build (set -e).
    result = run_bash(
        [(REPO / "scripts" / "docker_smoke.sh").as_posix(), "orcworkbench:test"],
        env={"CONTAINER_CLI": cli.as_posix(), "RECORD": record.as_posix()},
    )

    assert record.exists(), result.stderr
    args = record.read_text().splitlines()
    context = Path(args[-1])
    dockerfile = Path(args[args.index("-f") + 1])
    assert context.is_dir(), f"build context {args[-1]!r} cannot be opened"
    assert (context / "Dockerfile").is_file()
    assert dockerfile.is_file(), f"Dockerfile {dockerfile} cannot be opened"
    assert context.resolve() == REPO.resolve()
