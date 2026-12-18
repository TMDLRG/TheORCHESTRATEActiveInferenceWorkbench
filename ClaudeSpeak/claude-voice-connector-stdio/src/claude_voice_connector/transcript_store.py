"""Transcript store - persists every spoken utterance with audio + metadata.

Each call to ``speak`` is recorded:
  * Text, voice, rate, duration, timestamp in a SQLite DB
  * Raw PCM saved as a .wav file on disk so it can be replayed later

Storage lives under ``~/.claude-voice-connector/`` by default so it survives
across MCP server restarts. The folder and its files are readable by the current
user only (#129): mode 0700 / 0600 on POSIX, an ACL for the current user on Windows.
"""

from __future__ import annotations

import os
import re
import sqlite3
import subprocess
import threading
import time
import wave
from pathlib import Path
from typing import Optional

from .logging_setup import get_logger

logger = get_logger("transcript_store")


# Storage under user home so it persists across MCP restarts
DEFAULT_DATA_DIR = Path.home() / ".claude-voice-connector"

#: Keep at most this many transcripts (oldest pruned first); 0 disables the cap.
DEFAULT_MAX_ENTRIES = int(os.environ.get("VOICE_TRANSCRIPT_MAX_ENTRIES", "1000"))


_WINDOWS = os.name == "nt"
_USER_SID: Optional[str] = None


def _system32(tool: str, *args: str) -> subprocess.CompletedProcess:
    """Run a Windows system tool by its full path (Git Bash has its own ``whoami`` on PATH).

    Without a console window: the connector usually runs without one, under an MCP client."""
    exe = Path(os.environ.get("SystemRoot", r"C:\Windows")) / "System32" / tool
    return subprocess.run(
        [str(exe), *args],
        capture_output=True,
        text=True,
        errors="replace",
        timeout=30,
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
    )


def _current_user_sid() -> str:
    """The SID of the account running this process; an account *name* can be ambiguous."""
    global _USER_SID
    if _USER_SID is None:
        out = _system32("whoami.exe", "/user", "/fo", "csv", "/nh")
        found = re.search(r'"(S-1-\d+(?:-\d+)+)"\s*$', out.stdout)
        if out.returncode != 0 or not found:
            raise PermissionError(f"`whoami /user` did not name the current Windows user (exit code {out.returncode})")
        _USER_SID = found.group(1)
    return _USER_SID


def restrict_to_current_user(path: Path, rights: str) -> None:
    """Windows: remove inherited access to ``path`` and grant ``rights`` to the current user only.

    The counterpart of chmod 0600 / 0700, which cannot hide a file from other accounts on
    Windows (#129). Same approach as ``restrict_to_current_user`` in
    tools/librechat_seed/common.py (#46). Raises PermissionError (an OSError) when icacls
    cannot apply it, so that no transcript, audio or token goes where other accounts can read it."""
    try:
        done = _system32("icacls.exe", str(path), "/inheritance:r", "/grant:r", f"*{_current_user_sid()}:{rights}")
    except (OSError, subprocess.SubprocessError) as exc:
        problem = f"{type(exc).__name__}: {exc}"
    else:
        problem = "" if done.returncode == 0 else (done.stderr or done.stdout).strip() or f"exit code {done.returncode}"
    if problem:
        raise PermissionError(
            f"Could not restrict {path} to the current Windows user with icacls: {problem}. "
            "Stopping, because spoken transcripts, their audio and the UI token must not be "
            "readable by other accounts."
        )


def make_private(path: Path, mode: int) -> None:
    """Give only the current user access to ``path``; call it before anything secret goes in.

    POSIX: ``chmod`` to ``mode`` (0o600 for a file, 0o700 for a folder), best effort.
    Windows, where chmod cannot hide a file from other accounts: an ACL for the current
    user only, without inherited entries; a folder's entry is inherited by what is later
    created in it. Raises PermissionError on Windows when that cannot be applied."""
    if _WINDOWS:
        restrict_to_current_user(path, "(OI)(CI)(F)" if Path(path).is_dir() else "(F)")
        return
    try:
        os.chmod(path, mode)
    except OSError:  # pragma: no cover - e.g. FAT volumes
        pass


class TranscriptStore:
    """Persistent store for spoken-transcript history.

    Writes are synchronous but fast (single SQLite row + one small WAV file
    per utterance).  The store is thread-safe via a single internal lock,
    which is fine because TTS throughput is bounded by audio playback anyway.
    """

    def __init__(
        self, data_dir: Optional[Path] = None, max_entries: Optional[int] = None
    ) -> None:
        self.data_dir = Path(data_dir) if data_dir else DEFAULT_DATA_DIR
        self.audio_dir = self.data_dir / "audio"
        self.max_entries = DEFAULT_MAX_ENTRIES if max_entries is None else max_entries
        self.data_dir.mkdir(parents=True, exist_ok=True)
        self.audio_dir.mkdir(parents=True, exist_ok=True)
        # Before anything is stored. On Windows this also takes away the inherited
        # access of what an earlier version left in the folder (#129).
        make_private(self.data_dir, 0o700)
        make_private(self.audio_dir, 0o700)
        self.db_path = self.data_dir / "transcripts.db"
        self._lock = threading.Lock()
        self._init_db()
        make_private(self.db_path, 0o600)
        logger.info(f"TranscriptStore ready at {self.data_dir}")

    def _init_db(self) -> None:
        with self._lock:
            conn = sqlite3.connect(str(self.db_path))
            try:
                conn.execute(
                    """
                    CREATE TABLE IF NOT EXISTS transcripts (
                        id           INTEGER PRIMARY KEY AUTOINCREMENT,
                        timestamp    REAL    NOT NULL,
                        text         TEXT    NOT NULL,
                        voice        TEXT,
                        rate         TEXT,
                        duration_ms  INTEGER,
                        sample_rate  INTEGER,
                        audio_path   TEXT
                    )
                    """
                )
                conn.execute(
                    "CREATE INDEX IF NOT EXISTS idx_transcripts_ts "
                    "ON transcripts(timestamp DESC)"
                )
                conn.commit()
            finally:
                conn.close()

    # --- writes --------------------------------------------------------

    def add_entry(
        self,
        text: str,
        voice: str,
        rate: str,
        audio_pcm: bytes,
        sample_rate: int,
        duration_ms: int,
    ) -> int:
        """Record an utterance and write its audio to disk.

        Returns the new row id.
        """
        ts = time.time()
        with self._lock:
            conn = sqlite3.connect(str(self.db_path))
            try:
                cursor = conn.execute(
                    "INSERT INTO transcripts "
                    "(timestamp, text, voice, rate, duration_ms, sample_rate, audio_path) "
                    "VALUES (?, ?, ?, ?, ?, ?, ?)",
                    (ts, text, voice or "", rate or "", duration_ms, sample_rate, ""),
                )
                entry_id = cursor.lastrowid

                audio_path = self.audio_dir / f"{entry_id}.wav"
                self._write_wav(audio_path, audio_pcm, sample_rate)

                conn.execute(
                    "UPDATE transcripts SET audio_path = ? WHERE id = ?",
                    (str(audio_path), entry_id),
                )
                conn.commit()
            finally:
                conn.close()

        logger.info(f"Transcript #{entry_id} saved ({duration_ms}ms)")
        if self.max_entries > 0:
            self.prune(self.max_entries)
        return entry_id

    def delete_entry(self, entry_id: int) -> bool:
        """Delete one transcript row and its WAV. Returns False if unknown."""
        with self._lock:
            conn = sqlite3.connect(str(self.db_path))
            try:
                row = conn.execute(
                    "SELECT audio_path FROM transcripts WHERE id = ?", (entry_id,)
                ).fetchone()
                if row is None:
                    return False
                conn.execute("DELETE FROM transcripts WHERE id = ?", (entry_id,))
                conn.commit()
            finally:
                conn.close()
        self._unlink(row[0])
        return True

    def prune(self, keep: int) -> int:
        """Keep only the newest ``keep`` entries; returns how many were removed."""
        with self._lock:
            conn = sqlite3.connect(str(self.db_path))
            try:
                rows = conn.execute(
                    "SELECT id, audio_path FROM transcripts ORDER BY id DESC LIMIT -1 OFFSET ?",
                    (max(keep, 0),),
                ).fetchall()
                if rows:
                    conn.executemany("DELETE FROM transcripts WHERE id = ?", [(r[0],) for r in rows])
                    conn.commit()
            finally:
                conn.close()
        for _id, audio_path in rows:
            self._unlink(audio_path)
        return len(rows)

    @staticmethod
    def _unlink(audio_path: Optional[str]) -> None:
        if audio_path:
            try:
                Path(audio_path).unlink()
            except OSError:
                pass

    @staticmethod
    def _write_wav(path: Path, pcm: bytes, sample_rate: int) -> None:
        """Write the WAV owner-only: the file is made private before the audio goes in."""
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | getattr(os, "O_BINARY", 0), 0o600)
        try:
            with os.fdopen(fd, "wb") as fh:
                make_private(path, 0o600)
                with wave.open(fh, "wb") as w:
                    w.setnchannels(1)
                    w.setsampwidth(2)  # int16
                    w.setframerate(sample_rate)
                    w.writeframes(pcm)
        except BaseException:
            TranscriptStore._unlink(str(path))
            raise

    # --- reads ---------------------------------------------------------

    def list_entries(self, limit: int = 500, offset: int = 0) -> list[dict]:
        with self._lock:
            conn = sqlite3.connect(str(self.db_path))
            conn.row_factory = sqlite3.Row
            try:
                rows = conn.execute(
                    "SELECT id, timestamp, text, voice, rate, duration_ms, sample_rate "
                    "FROM transcripts ORDER BY id DESC LIMIT ? OFFSET ?",
                    (limit, offset),
                ).fetchall()
            finally:
                conn.close()
        return [dict(r) for r in rows]

    def get_entry(self, entry_id: int) -> Optional[dict]:
        with self._lock:
            conn = sqlite3.connect(str(self.db_path))
            conn.row_factory = sqlite3.Row
            try:
                row = conn.execute(
                    "SELECT id, timestamp, text, voice, rate, duration_ms, "
                    "sample_rate, audio_path FROM transcripts WHERE id = ?",
                    (entry_id,),
                ).fetchone()
            finally:
                conn.close()
        return dict(row) if row else None

    def get_audio_path(self, entry_id: int) -> Optional[Path]:
        entry = self.get_entry(entry_id)
        if not entry or not entry.get("audio_path"):
            return None
        p = Path(entry["audio_path"])
        return p if p.exists() else None

    def count(self) -> int:
        with self._lock:
            conn = sqlite3.connect(str(self.db_path))
            try:
                (n,) = conn.execute("SELECT COUNT(*) FROM transcripts").fetchone()
            finally:
                conn.close()
        return int(n)
