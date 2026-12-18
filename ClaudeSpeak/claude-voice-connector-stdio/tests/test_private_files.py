"""#129 on Windows: transcripts, their WAVs and the UI token are readable by the current user only.

chmod 0600 / 0700 cannot hide a file from other accounts on Windows, so there the connector sets
an ACL with icacls. The Windows tests read the real ACL; the POSIX mode bits are checked in
test_voice_hardening.py. The fail-closed tests run everywhere (they fake a refusing icacls)."""

from __future__ import annotations

import os
import re
import subprocess
import sys
from pathlib import Path

import pytest

from claude_voice_connector import transcript_store, ui_server
from claude_voice_connector.transcript_store import TranscriptStore
from claude_voice_connector.ui_server import TranscriptUIServer, load_or_create_token

windows_only = pytest.mark.skipif(
    sys.platform != "win32",
    reason="reads a Windows ACL with icacls; test_voice_hardening.py checks the POSIX mode bits",
)

# Everyone, BUILTIN\Users, Authenticated Users (SDDL alias or SID), SYSTEM, Administrators
_BROAD = {"WD", "BU", "AU", "SY", "BA", "S-1-1-0", "S-1-5-32-545", "S-1-5-11", "S-1-5-18", "S-1-5-32-544"}


def _pcm(n=1000):
    return b"\x00\x01" * n


def _windows_dacl(path, scratch):
    """(DACL flags, entries) of ``path``, read from the SDDL text that ``icacls /save`` writes.

    An entry is [type, flags, rights, object, inherited object, trustee]. SDDL does not depend on
    the display language: the trustee is a SID, or an alias for a well-known group."""
    scratch.mkdir(exist_ok=True)
    saved = scratch / (path.name + ".acl")
    icacls = Path(os.environ.get("SystemRoot", r"C:\Windows")) / "System32" / "icacls.exe"
    subprocess.run([str(icacls), str(path), "/save", str(saved)], check=True, capture_output=True, timeout=30)
    sddl = saved.read_bytes().decode("utf-16-le").splitlines()[1]
    flags, entries = re.search(r"D:([A-Z]*)((?:\([^)]*\))*)", sddl).groups()
    return flags, [entry.split(";") for entry in re.findall(r"\(([^)]*)\)", entries)]


def _assert_only_me(path, scratch, inherit=""):
    """Inheritance removed and one allow entry, for the current user's SID."""
    me = transcript_store._current_user_sid()
    flags, entries = _windows_dacl(path, scratch)
    assert "P" in flags, f"{path.name}: access is still inherited from the parent folder ({flags})"
    assert [(e[0], e[1], e[5]) for e in entries] == [("A", inherit, me)], (path.name, entries)


@windows_only
def test_transcript_folder_database_and_audio_are_readable_only_by_the_current_windows_user(tmp_path):
    store = TranscriptStore(tmp_path / "data", max_entries=0)
    eid = store.add_entry("SECRET: my bank PIN is 1234", "v", "", _pcm(), 22050, 10)
    acls = tmp_path / "acls"
    _assert_only_me(store.data_dir, acls, inherit="OICI")
    _assert_only_me(store.audio_dir, acls, inherit="OICI")
    _assert_only_me(store.db_path, acls)
    _assert_only_me(store.get_audio_path(eid), acls)
    # The restricted store still works: list, replay, delete.
    assert store.list_entries()[0]["text"].startswith("SECRET")
    assert store.delete_entry(eid) is True and store.count() == 0


@windows_only
def test_ui_token_and_sign_in_page_are_readable_only_by_the_current_windows_user(tmp_path, monkeypatch):
    monkeypatch.delenv("VOICE_UI_TOKEN", raising=False)
    store = TranscriptStore(tmp_path / "data", max_entries=0)
    ui = TranscriptUIServer(store, host="127.0.0.1", port=0)
    ui.start()
    ui.stop()
    assert ui.token
    acls = tmp_path / "acls"
    _assert_only_me(store.data_dir / "ui_token", acls)

    monkeypatch.setattr("webbrowser.open", lambda url: None)
    assert ui_server.main(["--data-dir", str(store.data_dir), "--open"]) == 0
    assert ui_server.main(["--data-dir", str(store.data_dir), "--open"]) == 0  # a private page can be rewritten
    page = store.data_dir / "ui_sign_in.html"
    assert ui.token in page.read_text(encoding="utf-8")
    _assert_only_me(page, acls)


@windows_only
def test_files_left_by_an_earlier_version_are_made_private_on_start(tmp_path, monkeypatch):
    """A data folder from before this fix inherited the access of its parent folder."""
    monkeypatch.delenv("VOICE_UI_TOKEN", raising=False)
    data = tmp_path / "data"
    (data / "audio").mkdir(parents=True)
    old_wav = data / "audio" / "1.wav"
    old_wav.write_bytes(b"RIFF old audio")
    (data / "ui_token").write_text("t" * 43 + "\n", encoding="ascii")
    acls = tmp_path / "acls"
    _, before = _windows_dacl(old_wav, acls)
    assert {e[5] for e in before} - {transcript_store._current_user_sid()}, (
        f"precondition: the test folder should give access to more than the current user ({before})"
    )

    store = TranscriptStore(data, max_entries=0)
    assert load_or_create_token(store.data_dir) == "t" * 43
    for path, inherit in ((data, "OICI"), (data / "audio", "OICI"), (store.db_path, ""), (data / "ui_token", "")):
        _assert_only_me(path, acls, inherit)
    # The old WAV keeps no entry of its own: it now inherits only the current user's.
    me = transcript_store._current_user_sid()
    _, entries = _windows_dacl(old_wav, acls)
    assert [e[5] for e in entries] == [me] and not {e[5] for e in entries} & _BROAD, entries


@windows_only
def test_restricting_fails_loudly_when_icacls_cannot_apply_it(tmp_path):
    with pytest.raises(PermissionError, match=r"Could not restrict .*missing\.wav"):
        transcript_store.restrict_to_current_user(tmp_path / "missing.wav", "(F)")


# ---------------------------------------------------------------- fail closed (any platform)


@pytest.fixture
def icacls_refuses(monkeypatch):
    """Pretend to be on Windows with an icacls that cannot apply the ACL."""
    refused = []

    def refuse(path, rights):
        refused.append(Path(path).name)
        raise PermissionError(f"Could not restrict {path}")

    monkeypatch.setattr(transcript_store, "_WINDOWS", True)
    monkeypatch.setattr(transcript_store, "restrict_to_current_user", refuse)
    return refused


def test_no_transcript_store_when_its_folder_cannot_be_made_private(tmp_path, icacls_refuses):
    with pytest.raises(PermissionError, match="Could not restrict"):
        TranscriptStore(tmp_path / "data", max_entries=0)
    assert icacls_refuses == ["data"]
    assert not (tmp_path / "data" / "transcripts.db").exists()


def test_no_audio_or_row_is_kept_when_a_wav_cannot_be_made_private(tmp_path, monkeypatch):
    store = TranscriptStore(tmp_path / "data", max_entries=0)
    monkeypatch.setattr(transcript_store, "_WINDOWS", True)
    sizes = []

    def refuse(path, rights):
        sizes.append(os.path.getsize(path))  # restricted before the audio goes in
        raise PermissionError(f"Could not restrict {path}")

    monkeypatch.setattr(transcript_store, "restrict_to_current_user", refuse)
    with pytest.raises(PermissionError):
        store.add_entry("SECRET", "v", "", _pcm(), 22050, 10)
    assert sizes == [0]
    assert list(store.audio_dir.iterdir()) == [] and store.count() == 0


def test_no_token_and_no_ui_when_the_token_file_cannot_be_made_private(tmp_path, monkeypatch, icacls_refuses):
    monkeypatch.delenv("VOICE_UI_TOKEN", raising=False)
    data = tmp_path / "data"
    data.mkdir()
    with pytest.raises(OSError, match="Could not restrict"):
        load_or_create_token(data)
    assert list(data.iterdir()) == []  # neither the token nor a temporary copy of it

    monkeypatch.setattr(transcript_store, "_WINDOWS", False)
    store = TranscriptStore(data, max_entries=0)
    monkeypatch.setattr(transcript_store, "_WINDOWS", True)
    ui = TranscriptUIServer(store, host="127.0.0.1", port=0)
    ui.start()
    try:
        assert ui._httpd is None and ui.token is None  # the UI stays off rather than running open
    finally:
        ui.stop()
    assert not (data / "ui_token").exists()


def test_sign_in_page_is_not_left_behind_when_it_cannot_be_made_private(tmp_path, monkeypatch, capsys, icacls_refuses):
    monkeypatch.setenv("VOICE_UI_TOKEN", "mine-0123456789")
    opened = []
    monkeypatch.setattr("webbrowser.open", opened.append)
    assert ui_server.main(["--data-dir", str(tmp_path), "--open"]) == 1
    assert "could not write a private sign-in page" in capsys.readouterr().err
    assert opened == [] and not (tmp_path / "ui_sign_in.html").exists()
