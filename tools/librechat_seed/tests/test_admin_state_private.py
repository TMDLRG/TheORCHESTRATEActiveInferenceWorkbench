"""LibreChat admin state: private from the first byte and after an upgrade (#46), and the
LC_ADMIN_EMAIL / LC_ADMIN_PASSWORD variables honoured one at a time (#127).

The Windows tests read the real ACL with icacls; test_seed_tooling.py checks the POSIX mode bits.
No LibreChat is needed: login, token checks and promotion are faked."""
from __future__ import annotations

import json
import os
import re
import subprocess
import sys
from pathlib import Path

import pytest

import common

windows_only = pytest.mark.skipif(
    sys.platform != "win32",
    reason="reads a Windows ACL with icacls; test_seed_tooling.py checks the POSIX mode bits",
)


def _windows_dacl(path, scratch):
    """(DACL flags, entries) of ``path``, read from the SDDL text that ``icacls /save`` writes.

    An entry is [type, flags, rights, object, inherited object, trustee]; the trustee is a SID
    or an alias for a well-known group, whatever the display language."""
    scratch.mkdir(exist_ok=True)
    saved = scratch / (path.name + ".acl")
    icacls = Path(os.environ.get("SystemRoot", r"C:\Windows")) / "System32" / "icacls.exe"
    subprocess.run([str(icacls), str(path), "/save", str(saved)], check=True, capture_output=True, timeout=30)
    sddl = saved.read_bytes().decode("utf-16-le").splitlines()[1]
    flags, entries = re.search(r"D:([A-Z]*)((?:\([^)]*\))*)", sddl).groups()
    return flags, [entry.split(";") for entry in re.findall(r"\(([^)]*)\)", entries)]


def _assert_only_me(path, scratch, inherit=""):
    flags, entries = _windows_dacl(path, scratch)
    assert "P" in flags, f"{path.name}: access is still inherited from the parent folder ({flags})"
    assert [(e[0], e[1], e[5]) for e in entries] == [("A", inherit, common._current_user_sid())], entries


@pytest.fixture
def state(tmp_path, monkeypatch):
    """Point the admin state at a fresh folder; no LC_ADMIN_* variables, no cached state."""
    import librechat_bootstrap as b

    d = tmp_path / "state"
    for module in (common, b):
        monkeypatch.setattr(module, "STATE_DIR", d)
        monkeypatch.setattr(module, "STATE_FILE", d / "admin.json")
    monkeypatch.setattr(common, "_CACHED", None)
    monkeypatch.delenv("LC_ADMIN_EMAIL", raising=False)
    monkeypatch.delenv("LC_ADMIN_PASSWORD", raising=False)
    return d


def _old_state_file(d, **fields):
    """A state file as an earlier version left it: plain write, the parent folder's access."""
    d.mkdir(parents=True, exist_ok=True)
    data = {"email": "old@x", "password": "oldpw", "token": "oldtok", "user_id": "u0", **fields}
    (d / "admin.json").write_text(json.dumps(data), encoding="utf-8")


# ------------------------------------------------------------ #46: private from the first byte


@windows_only
def test_first_state_write_creates_its_temp_file_inside_the_restricted_folder(state, tmp_path, monkeypatch):
    """mkstemp's empty file used to inherit the parent folder's ACL until icacls ran on it."""
    acls = tmp_path / "acls"
    real = common.restrict_to_current_user
    born = {}

    def spy(path, rights):
        if Path(path).is_file():
            born[Path(path).name] = _windows_dacl(Path(path), acls)  # before icacls touches it
        real(path, rights)

    monkeypatch.setattr(common, "restrict_to_current_user", spy)
    assert not state.exists()  # the very first write
    common._write_state(common.AdminState("e", "p", "t", "u"))
    (name, (_, entries)), = born.items()
    assert name.startswith("admin.json.") and name.endswith(".tmp")
    me = common._current_user_sid()
    assert [(e[0], e[5]) for e in entries] == [("A", me)], f"the temp file was born readable by others: {entries}"
    _assert_only_me(state / "admin.json", acls)
    _assert_only_me(state, acls, inherit="OICI")


# ------------------------------------------------------------ #46: a state file from an earlier version


@windows_only
def test_load_admin_restricts_an_old_state_file_it_reuses(state, tmp_path, monkeypatch):
    _old_state_file(state)
    acls = tmp_path / "acls"
    _, before = _windows_dacl(state / "admin.json", acls)
    assert {e[5] for e in before} - {common._current_user_sid()}, f"precondition: others had access ({before})"
    monkeypatch.setattr(common, "_token_valid", lambda t: True)
    monkeypatch.setattr(common, "_login", lambda e, p: pytest.fail("the stored token works: no login"))
    assert common.load_admin().token == "oldtok"  # the early return that skips _write_state
    _assert_only_me(state / "admin.json", acls)
    _assert_only_me(state, acls, inherit="OICI")


@windows_only
def test_bootstrap_restricts_an_old_state_file_it_reuses(state, tmp_path, monkeypatch, capsys):
    import librechat_bootstrap as b

    _old_state_file(state)
    monkeypatch.setattr(b, "_token_valid", lambda t: True)
    monkeypatch.setattr(b, "_is_admin", lambda t: True)
    monkeypatch.setattr(b, "_login", lambda e, p: pytest.fail("the stored token works: no login"))
    assert b.main() == 0
    assert "stored token still valid" in capsys.readouterr().out
    acls = tmp_path / "acls"
    _assert_only_me(state / "admin.json", acls)
    _assert_only_me(state, acls, inherit="OICI")


def test_a_state_file_that_cannot_be_restricted_is_not_used(state, monkeypatch):
    _old_state_file(state)
    monkeypatch.setattr(common, "_WINDOWS", True)

    def refuse(path, rights):
        raise RuntimeError(f"Could not restrict {path}")

    monkeypatch.setattr(common, "restrict_to_current_user", refuse)
    monkeypatch.setattr(common, "_token_valid", lambda t: pytest.fail("must stop before using the token"))
    with pytest.raises(RuntimeError, match="Could not restrict"):
        common.load_admin()


def test_bootstrap_says_how_the_state_file_is_private_on_this_platform():
    import librechat_bootstrap as b

    expected = "readable only by the current Windows user" if os.name == "nt" else "mode 0600"
    assert b.private_file_note() == expected


# ------------------------------------------------------------ #127: one variable at a time


def _fake_bootstrap(b, monkeypatch, token_valid=True):
    calls = {"register": [], "login": [], "written": []}
    monkeypatch.setattr(b, "_token_valid", lambda t: token_valid)
    monkeypatch.setattr(b, "_is_admin", lambda t: True)
    monkeypatch.setattr(b, "_register", lambda e, p, **k: calls["register"].append((e, p)) or True)
    monkeypatch.setattr(b, "_promote_to_admin", lambda e: None)
    monkeypatch.setattr(b, "_login", lambda e, p: calls["login"].append((e, p)) or ("newtok", "u1"))
    monkeypatch.setattr(b, "_write_state", lambda s: calls["written"].append(s))
    return calls


def test_bootstrap_honours_lc_admin_email_alone(state, monkeypatch):
    import librechat_bootstrap as b

    _old_state_file(state)
    monkeypatch.setenv("LC_ADMIN_EMAIL", "new@x")
    email, password, explicit = b.resolve_credentials()
    assert email == "new@x" and explicit
    assert password != "oldpw" and len(password) >= 16  # old@x's password is not reused for new@x

    calls = _fake_bootstrap(b, monkeypatch)
    assert b.main() == 0
    assert [e for e, _ in calls["register"]] == ["new@x"] and [e for e, _ in calls["login"]] == ["new@x"]
    assert [s.email for s in calls["written"]] == ["new@x"]


def test_bootstrap_honours_lc_admin_password_alone(state, monkeypatch):
    import librechat_bootstrap as b

    _old_state_file(state)
    monkeypatch.setenv("LC_ADMIN_PASSWORD", "newpw")
    assert b.resolve_credentials() == ("old@x", "newpw", True)

    calls = _fake_bootstrap(b, monkeypatch)  # the stored token still works, but is for the old password
    assert b.main() == 0
    assert calls["login"] == [("old@x", "newpw")]
    assert [(s.email, s.password) for s in calls["written"]] == [("old@x", "newpw")]


def test_bootstrap_keeps_the_stored_credentials_when_the_variables_match_them(state, monkeypatch):
    import librechat_bootstrap as b

    _old_state_file(state)
    monkeypatch.setenv("LC_ADMIN_EMAIL", "old@x")
    assert b.resolve_credentials() == ("old@x", "oldpw", False)
    calls = _fake_bootstrap(b, monkeypatch)
    assert b.main() == 0
    assert calls == {"register": [], "login": [], "written": []}  # reused, nothing burned


def test_load_admin_honours_lc_admin_password_alone(state, monkeypatch):
    _old_state_file(state)
    monkeypatch.setenv("LC_ADMIN_PASSWORD", "newpw")
    logins = []
    monkeypatch.setattr(common, "_token_valid", lambda t: True)  # the stored token still works
    monkeypatch.setattr(common, "_login", lambda e, p: logins.append((e, p)) or ("newtok", "u1"))
    admin = common.load_admin()
    assert logins == [("old@x", "newpw")] and (admin.email, admin.token) == ("old@x", "newtok")
    assert json.loads((state / "admin.json").read_text(encoding="utf-8"))["password"] == "newpw"


def test_load_admin_honours_lc_admin_email_alone(state, monkeypatch):
    _old_state_file(state)
    monkeypatch.setattr(common, "_token_valid", lambda t: True)
    monkeypatch.setattr(common, "_login", lambda e, p: pytest.fail(f"no password is known for {e}"))
    monkeypatch.setenv("LC_ADMIN_EMAIL", "new@x")
    with pytest.raises(RuntimeError, match="for new@x.*bootstrap"):
        common.load_admin()  # not old@x's token: that is another account

    monkeypatch.setenv("LC_ADMIN_EMAIL", "old@x")  # the stored account: its token is reused
    assert common.load_admin().token == "oldtok"
