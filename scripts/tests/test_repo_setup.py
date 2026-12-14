"""Static guards for fresh-clone setup (#47, #25, #48, #138, #139)."""
from __future__ import annotations

import fnmatch
import re
import subprocess
from pathlib import Path

import pytest
import yaml

REPO = Path(__file__).resolve().parents[2]


def git(*args):
    return subprocess.run(["git", *args], cwd=REPO, capture_output=True, text=True, check=True).stdout


def test_shell_scripts_are_executable_and_lf_in_the_index():
    """`./scripts/start_suite.sh` failed with Permission denied (mode 100644)."""
    bad_mode = []
    for line in git("ls-files", "-s", "*.sh").splitlines():
        mode, _sha, _stage, path = line.split(None, 3)
        if mode != "100755":
            bad_mode.append(path)
    assert not bad_mode, f"not executable in git: {bad_mode}"

    crlf = [
        l.split("\t")[1]
        for l in git("ls-files", "--eol", "*.sh").splitlines()
        if not l.split()[0].startswith("i/lf")
    ]
    assert not crlf, f"CRLF in the index breaks bash shebangs: {crlf}"


def test_gitattributes_pins_lf_for_shell_scripts():
    attrs = (REPO / ".gitattributes").read_text()
    assert re.search(r"^\*\.sh\s+text\s+eol=lf", attrs, re.M)


def test_runtime_state_files_are_not_tracked():
    assert ".qwen_port" not in git("ls-files", "Qwen3.6")


# ---- Docker build context (#25 #138 #139) ------------------------------------


def _dockerignore_allows(path: str, rules: list[str]) -> bool:
    """Minimal .dockerignore evaluation: last matching rule wins."""
    included = True
    for rule in rules:
        neg = rule.startswith("!")
        pat = rule[1:] if neg else rule
        pat = pat.strip("/")
        regex = re.escape(pat).replace(r"\*\*/", "(?:.*/)?").replace(r"\*\*", ".*").replace(r"\*", "[^/]*")
        # A rule matches the path itself or any parent directory of it.
        parts = path.split("/")
        if any(re.fullmatch(regex, "/".join(parts[:i])) for i in range(1, len(parts) + 1)):
            included = neg
    return included


def _context_copies():
    sources = []
    for line in (REPO / "Dockerfile").read_text().splitlines():
        line = line.strip()
        if not line.upper().startswith("COPY ") or "--from" in line:
            continue
        toks = [t for t in line.split()[1:] if not t.startswith("--")]
        sources.extend(toks[:-1])
    return sources


def test_every_dockerfile_copy_source_is_in_the_build_context():
    rules = [
        l.strip()
        for l in (REPO / ".dockerignore").read_text().splitlines()
        if l.strip() and not l.startswith("#")
    ]
    sources = _context_copies()
    assert {"learninglabs", "LICENSE", "NOTICE", "knowledgebase/jido"} <= set(sources)
    missing = [s for s in sources if not _dockerignore_allows(s.rstrip("/"), rules)]
    assert not missing, f".dockerignore excludes COPY sources: {missing}"
    for s in sources:
        assert (REPO / s).exists(), f"COPY source {s} does not exist"


def test_dockerfile_ships_licences_and_jido_guides():
    df = (REPO / "Dockerfile").read_text()
    assert "/licenses/" in df and "jido-LICENSE" in df
    assert "/jido/guides" in df and "/knowledgebase/jido" in df


def test_compose_healthcheck_does_not_use_rpc_without_distribution():
    compose = yaml.safe_load((REPO / "docker-compose.yml").read_text())
    test = " ".join(compose["services"]["workbench"]["healthcheck"]["test"])
    df = (REPO / "Dockerfile").read_text()
    if "RELEASE_DISTRIBUTION=none" in df:
        assert " rpc " not in f" {test} ", "rpc exits 1 when distribution is disabled"
    assert "wget" in test or "curl" in test or "eval" in test


def test_kbpaths_resolve_in_the_image_layout():
    """Release cwd is /app; KbPaths looks in `..` => the image paths must be /knowledgebase/jido, /jido/guides."""
    src = (REPO / "active_inference/apps/workbench_web/lib/workbench_web/kb_paths.ex").read_text()
    assert 'Path.expand("..", cwd)' in src
    df = (REPO / "Dockerfile").read_text()
    assert re.search(r"^WORKDIR /app", df, re.M)


# ---- notices (#139 #118) ------------------------------------------------------


def test_notice_files_ship_next_to_extracts():
    notice = (REPO / "NOTICE").read_text()
    for needle in ("Parr", "Pezzulo", "Friston", "CC BY-NC-ND 4.0", "Apache"):
        assert needle in notice
    for d in ("priv/book", "priv/static/book"):
        n = REPO / "active_inference/apps/workbench_web" / d / "NOTICE.md"
        assert n.exists(), n
        assert "CC BY-NC-ND 4.0" in n.read_text()


FORBIDDEN_TRACKED = re.compile(
    r"(^|/)(MnesiaCore\.[^/]*|erl_crash\.dump|[^/]*\.DCD|[^/]*\.DCL|[^/]*\.LOG|Mnesia\.[^/]+)(/|$)"
)


def test_no_mnesia_or_erlang_runtime_artefacts_are_tracked():
    """A Mnesia core dump slipped into master once (it can hold in-memory data)."""
    bad = [p for p in git("ls-files").splitlines() if FORBIDDEN_TRACKED.search(p)]
    assert not bad, f"runtime artefacts tracked in git: {bad}"
    ignore = (REPO / ".gitignore").read_text(encoding="utf-8")
    for pattern in ("MnesiaCore.*", "erl_crash.dump", "*.DCD", "*.DCL", "*.LOG"):
        assert pattern in ignore, f"{pattern} missing from .gitignore"


def test_the_artefact_pattern_matches_what_it_should():
    for p in ["active_inference/apps/workbench_web/MnesiaCore.nonode@nohost_1_2_3", "erl_crash.dump", "a/b.DCD", "x/y.LOG",
              "Mnesia.nonode@nohost/schema.DAT"]:
        assert FORBIDDEN_TRACKED.search(p), p
    for p in ["lib/mnesia_case.ex", "docs/logging.md", "scripts/start_suite.sh"]:
        assert not FORBIDDEN_TRACKED.search(p), p


def test_book_notices_say_the_material_is_modified():
    """#319: edited extracts must not be described as unmodified, and the
    change must be indicated wherever the attribution is (CC BY-NC-ND 3(a)(1)(B))."""
    web = REPO / "active_inference/apps/workbench_web"
    for path in (REPO / "NOTICE", web / "priv/book/NOTICE.md", web / "priv/static/book/NOTICE.md",
                 REPO / "docs/BOOK_AUDIO_PROVENANCE.md"):
        text = " ".join(path.read_text(encoding="utf-8").split()).lower()
        assert "unmodified" not in text, path
        assert "headings removed" not in text and "with headings," not in text, path
        for required in ("modified", "soft hyphen", "page numbers", "cropped", "by-nc-nd"):
            assert required in text, (path, required)
