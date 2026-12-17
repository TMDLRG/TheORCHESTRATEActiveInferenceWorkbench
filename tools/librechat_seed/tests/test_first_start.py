"""Seeding on a new host: the RAG service starts later than LibreChat, and tutors do not need it.

On the first start every chapter upload failed, because the service was not listening yet, and
seed.py stopped there: no agents, no prompts, no access for learners."""
from __future__ import annotations

import http.server
import os
import shutil
import subprocess
import threading

import pytest
import requests

import files
import seed


class Clock:
    """Stands in for `time` in files.py: sleeping only moves the clock."""

    def __init__(self):
        self.now = 0.0

    def monotonic(self):
        return self.now

    def sleep(self, seconds):
        self.now += seconds


@pytest.fixture
def host(tmp_path, monkeypatch):
    """files.py with two chapters, a LibreChat that answers, and a RAG service that says `answers`."""
    class Host:
        clock = Clock()
        answers = ["rag:up"]     # one per question; the last one repeats
        questions = 0
        uploads: list[tuple[str, float]] = []
        existing: dict[str, str] = {}

    h = Host()
    h.uploads = []
    for slug in ("ch01", "ch02"):
        (tmp_path / f"{slug}.txt").write_text(slug)

    def container_cli(argv, **kw):
        assert argv[1] == "exec"
        answer = h.answers[min(h.questions, len(h.answers) - 1)]
        h.questions += 1
        if isinstance(answer, Exception):
            raise answer
        return subprocess.CompletedProcess(argv, 0 if answer.startswith("rag:") else 1, answer, "")

    def upload(token, holder, slug, filename):
        h.uploads.append((slug, h.clock.now))
        return f"id-{slug}"

    monkeypatch.setattr(files, "CHAPTERS", {"ch01": "ch01.txt", "ch02": "ch02.txt"})
    monkeypatch.setattr(files, "CHAPTER_DIR", tmp_path)
    monkeypatch.setattr(files, "STATE_FILE", tmp_path / "state.json")
    monkeypatch.setattr(files, "HASH_FILE", tmp_path / "hash.json")
    monkeypatch.setattr(files, "load_admin", lambda: type("A", (), {"token": "t", "email": "e"})())
    monkeypatch.setattr(files, "_holder_agent_id", lambda t: "holder")
    monkeypatch.setattr(files, "_existing_files", lambda t: dict(h.existing))
    monkeypatch.setattr(files, "_upload", upload)
    monkeypatch.setattr(files, "time", h.clock, raising=False)
    monkeypatch.setattr(files, "subprocess", type("S", (), {
        "run": staticmethod(container_cli), "TimeoutExpired": subprocess.TimeoutExpired}), raising=False)
    return h


def test_upload_waits_until_librechat_reaches_the_rag_service(host):
    host.answers = ["rag:down ECONNREFUSED"] * 5 + ["rag:up"]
    assert files.main() == 0
    assert host.questions == 6
    assert [slug for slug, _ in host.uploads] == ["ch01", "ch02"]
    assert all(at > 0 for _, at in host.uploads), "uploaded before the service listened"


def test_the_wait_has_a_limit_and_the_message_says_what_is_missing(host, capsys):
    host.answers = ["rag:down ECONNREFUSED"]
    assert files.main() == 1
    assert 0 < host.clock.now <= files.RAG_WAIT_SECONDS + 10
    assert host.uploads == [], "nothing to gain from uploads that cannot work"
    said = " ".join(capsys.readouterr())
    assert "CHAPTER SEARCH IS MISSING for: ch01, ch02" in said
    assert "ECONNREFUSED" in said


def test_other_output_of_the_container_does_not_hide_the_answer(host):
    host.answers = ["[dotenv] injecting env (3) from .env\nrag:down ECONNREFUSED\n", "[dotenv] injecting env\nrag:up\n"]
    assert files.main() == 0
    assert host.questions == 2 and len(host.uploads) == 2


@pytest.mark.skipif(shutil.which("node") is None, reason="node not available")
@pytest.mark.parametrize("where", ["environment", ".env"])
def test_the_question_uses_the_address_librechat_uses(tmp_path, where):
    """LibreChat takes RAG_API_URL from its environment or, through dotenv, from /app/.env."""
    class Health(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(200 if self.path == "/health" else 404)
            self.end_headers()

        def log_message(self, *a):
            pass

    srv = http.server.HTTPServer(("127.0.0.1", 0), Health)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    url = f"http://127.0.0.1:{srv.server_port}"
    dotenv = tmp_path / "node_modules" / "dotenv"
    dotenv.mkdir(parents=True)
    (dotenv / "index.js").write_text(
        "exports.config = () => { for (const l of require('fs').readFileSync('.env', 'utf8').split('\\n')) {"
        "const [k, v] = l.split('='); if (v && !(k in process.env)) process.env[k] = v; } };")
    (tmp_path / ".env").write_text(f"RAG_API_URL={url}\n" if where == ".env" else "RAG_API_URL=http://127.0.0.1:9\n")
    env = {k: v for k, v in os.environ.items() if k != "RAG_API_URL"} | ({"RAG_API_URL": url} if where == "environment" else {})
    ask = lambda: subprocess.run(["node", "-e", files.RAG_PROBE_JS], cwd=tmp_path, env=env, capture_output=True, text=True, timeout=30).stdout  # noqa: E731
    try:
        assert ask().strip() == "rag:up"
    finally:
        srv.shutdown()
        srv.server_close()
    assert ask().startswith("rag:down ECONN")


def test_no_wait_when_librechat_has_no_rag_service_configured(host):
    host.answers = ["rag:unset"]
    assert files.main() == 1
    assert host.clock.now == 0 and host.uploads == []


@pytest.mark.parametrize("answer", [
    "Error: No such container: LibreChat",
    FileNotFoundError("docker"),
    subprocess.TimeoutExpired("docker", 30),
])
def test_without_a_container_to_ask_the_upload_is_simply_tried(host, answer):
    host.answers = [answer]
    assert files.main() == 0
    assert len(host.uploads) == 2 and host.clock.now == 0


def test_chapters_that_are_up_to_date_need_no_rag_service(host):
    assert files.main() == 0
    host.existing = {"ch01.txt": "id-ch01", "ch02.txt": "id-ch02"}
    host.answers, host.questions = ["rag:down ECONNREFUSED"], 0
    assert files.main() == 0
    assert host.questions == 0


def test_a_failed_update_is_not_reported_as_a_missing_chapter(host, tmp_path, monkeypatch, capsys):
    assert files.main() == 0
    host.existing = {"ch01.txt": "id-ch01", "ch02.txt": "id-ch02"}
    (tmp_path / "ch01.txt").write_text("corrected")
    monkeypatch.setattr(files, "_upload", lambda *a: None)
    capsys.readouterr()
    assert files.main() == 1
    said = " ".join(capsys.readouterr())
    assert "MISSING" not in said and "earlier text for: ch01" in said


def test_a_chapter_without_a_text_file_is_not_blamed_on_the_rag_service(host, tmp_path, capsys):
    (tmp_path / "ch02.txt").unlink()
    assert files.main() == 1
    said = " ".join(capsys.readouterr())
    assert "CHAPTER SEARCH IS MISSING for: ch02." in said
    assert f"Cause: no text file for ch02 in {tmp_path}" in said and "rag_api" not in said


def test_an_upload_without_an_answer_fails_that_chapter_only(tmp_path, monkeypatch):
    (tmp_path / "ch01.txt").write_text("x")

    def post(*a, **k):
        raise requests.ReadTimeout("no answer in 180 s")

    monkeypatch.setattr(files, "CHAPTER_DIR", tmp_path)
    monkeypatch.setattr(files.requests, "post", post)
    assert files._upload("t", "holder", "ch01", "ch01.txt") is None


# ------------------------------------------------------------ seed.py


@pytest.fixture
def steps(tmp_path, monkeypatch):
    """The real seed.py with stand-ins for the steps; each notes that it ran."""
    def write(**bodies):
        for name in seed.STEPS:
            body = bodies.get(name.removesuffix(".py"), "sys.exit(0)")
            (tmp_path / name).write_text(
                f"import sys\nopen(r'{tmp_path / 'ran'}', 'a').write('{name}\\n')\n{body}\n")

    monkeypatch.setattr(seed, "HERE", tmp_path)
    monkeypatch.setattr(seed, "should_skip", lambda name, here=None: None)
    write.ran = lambda: (tmp_path / "ran").read_text().splitlines()
    return write


@pytest.mark.parametrize("body", [
    "sys.exit(1)",
    "raise ConnectionError('LibreChat closed the connection')",
])
def test_tutors_prompts_and_access_are_set_up_without_the_chapters(steps, capsys, body):
    steps(files=body)
    assert seed.main() != 0, "the run still counts as failed"
    assert steps.ran() == list(seed.STEPS)
    out = capsys.readouterr()
    last = (out.out + out.err).strip().splitlines()[-1]
    assert last.startswith("[seed]") and "CHAPTER SEARCH" in last


def test_the_last_lines_repeat_which_chapters_are_missing(steps, capsys):
    steps(files="from common import SUMMARY\nSUMMARY.append('CHAPTER SEARCH IS MISSING for: ch07')\nsys.exit(1)")
    assert seed.main() == 1
    out = capsys.readouterr()
    assert "[seed] CHAPTER SEARCH IS MISSING for: ch07" in (out.out + out.err).strip().splitlines()[-2:]


@pytest.mark.parametrize("body", ["sys.exit(4)", "raise ValueError('broken catalogue')"])
def test_a_failure_of_any_other_step_still_stops_the_run(steps, capsys, body):
    steps(agents=body)
    assert seed.main() != 0
    assert steps.ran() == ["files.py", "agents_from_content.py", "agents.py"]
    out = capsys.readouterr()
    assert "[seed] agents.py failed" in (out.out + out.err).strip().splitlines()[-1]


def test_a_complete_run_succeeds(steps):
    steps()
    assert seed.main() == 0
    assert steps.ran() == list(seed.STEPS)


# ------------------------------------------------------------ verify_suite.py


@pytest.mark.parametrize("embedded,verdict", [
    (["ch01.txt", "ch02.txt"], "[ok] chapter search (2 chapters)"),
    (["ch01.txt"], "[FAIL] chapter search: missing ['ch02']"),
])
def test_verify_suite_looks_at_chapter_search(monkeypatch, capsys, embedded, verdict):
    import verify_suite

    class Answer:
        status_code = 200

        def __init__(self, body):
            self.json = lambda: body

        def raise_for_status(self):
            pass

    everything = [{"filename": f"ch0{n}.txt", "file_id": str(n), "embedded": f"ch0{n}.txt" in embedded} for n in (1, 2)]
    monkeypatch.setattr(files, "CHAPTERS", {"ch01": "ch01.txt", "ch02": "ch02.txt"})
    monkeypatch.setattr(files, "lc_curl", lambda *a, **k: Answer(everything))
    monkeypatch.setattr(verify_suite, "load_admin", lambda: type("A", (), {"token": "t", "email": "e"})())
    monkeypatch.setattr(verify_suite.requests, "get", lambda *a, **k: Answer({}))
    assert verify_suite.main() == 1  # this LibreChat has no agents either
    assert verdict in capsys.readouterr().out
