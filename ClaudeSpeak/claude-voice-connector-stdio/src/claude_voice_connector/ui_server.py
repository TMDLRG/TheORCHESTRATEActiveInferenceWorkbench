"""Local HTTP UI for browsing and replaying spoken transcripts.

Runs in a background thread inside the MCP server process.  Uses only the
Python standard library (``http.server``) to avoid adding dependencies.

Replay is deliberately handled in the browser via an HTML5 ``<audio>``
element: the MCP server streams the WAV bytes and the browser plays them on
its own audio pipeline.  This means replays NEVER touch the sounddevice
output stream used for live MCP speech, so the two can coexist without
colliding.

Access (#129): every transcript, audio and delete endpoint needs a token, also
from loopback, so another local user or process cannot read what was spoken.
The token is ``VOICE_UI_TOKEN`` when set; otherwise one is generated on first
start and kept in ``<data dir>/ui_token``, readable by the current user only
(mode 0600; on Windows an ACL for the current user).  A browser signs in once
with the link ``http://127.0.0.1:5858/?token=...`` (print or open it with
``python -m claude_voice_connector.ui_server --url`` / ``--open``) or by pasting
the token into the sign-in form; either sets an HttpOnly, SameSite=Strict cookie.
"""

from __future__ import annotations

import hmac
import json
import os
import re
import secrets
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Optional
from urllib.parse import parse_qs, quote, unquote

from .logging_setup import get_logger
from .transcript_store import TranscriptStore, make_private

logger = get_logger("ui_server")

DEFAULT_HOST = "127.0.0.1"
DEFAULT_PORT = 5858
TOKEN_ENV = "VOICE_UI_TOKEN"
TOKEN_FILE = "ui_token"
_TOKEN_CHARS = re.compile(r"[A-Za-z0-9_.~-]{32,256}")


def allowed_hosts(port: int) -> set[str]:
    """Host header values accepted by the transcript UI.

    Anything else (``Host: attacker.example`` after DNS rebinding) is refused
    with 403 so a web page cannot read transcripts through the browser (#129).
    Extra names may be added via ``VOICE_UI_ALLOWED_HOSTS`` (comma separated)."""
    names = {"localhost", "127.0.0.1", "[::1]"}
    extra = os.environ.get("VOICE_UI_ALLOWED_HOSTS", "")
    names |= {h.strip().lower() for h in extra.split(",") if h.strip()}
    return {n for n in names} | {f"{n}:{port}" for n in names}


def request_allowed(headers, port: int, token: Optional[str]) -> bool:
    """:func:`same_site_request` and the UI's token (there is always one)."""
    return same_site_request(headers, port) and token_ok(presented_token(headers), token)


def same_site_request(headers, port: int) -> bool:
    """Host must be allow-listed; a present Origin must be same-origin."""
    host = (headers.get("Host") or "").strip().lower()
    if host not in allowed_hosts(port):
        return False
    origin = headers.get("Origin")
    if origin:
        origin_host = origin.split("://", 1)[-1].strip().lower()
        if origin_host not in allowed_hosts(port):
            return False
    return True


COOKIE_NAME = "voice_ui_token"
_ENTRY_ID = re.compile(r"[0-9]{1,18}")  # fits SQLite's signed 64-bit rowid

LOGIN_HTML = """<!DOCTYPE html>
<meta charset="utf-8"><title>ClaudeSpeak - Sign in</title>
<p>The spoken history is private. Open the sign-in link printed by
<code>python -m claude_voice_connector.ui_server --url</code>, or paste the token
from the file <code>ui_token</code> in the transcript data folder
(by default <code>~/.claude-voice-connector/</code>), or your <code>VOICE_UI_TOKEN</code>.</p>
<form method="post" action="/login">
  <label>Token <input type="password" name="token" autofocus></label>
  <button>Open history</button>
</form>
"""


def token_ok(presented: str, token: Optional[str]) -> bool:
    """True only when ``presented`` matches ``token``; no token means no access."""
    if not token or not presented:
        return False
    return hmac.compare_digest(presented.encode(), token.encode())


def load_or_create_token(data_dir: Path) -> str:
    """The UI's token: ``VOICE_UI_TOKEN`` if set, else the one kept in the data dir.

    Generated on first start (``secrets.token_urlsafe``) and written owner-only (0600;
    on Windows an ACL for the current user, set before the token goes in), so the
    sign-in link and the browser cookie keep working across restarts. Delete the
    file to issue a new token. Raises ``OSError`` when the file cannot be written or
    made private: the UI then stays off rather than running open (#129)."""
    env = os.environ.get(TOKEN_ENV, "").strip()
    if env:
        return env
    path = Path(data_dir) / TOKEN_FILE
    try:
        kept = path.read_text(encoding="ascii").strip()
    except (OSError, UnicodeDecodeError):
        kept = ""
    if _TOKEN_CHARS.fullmatch(kept):
        make_private(path, 0o600)  # also a token file from before the Windows ACL (#129)
        return kept
    token = secrets.token_urlsafe(32)
    tmp = path.with_name(f"{TOKEN_FILE}.{os.getpid()}.tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        with os.fdopen(fd, "w", encoding="ascii") as f:
            make_private(tmp, 0o600)
            f.write(token + "\n")
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise
    return token


def sign_in_url(token: str, host: str = DEFAULT_HOST, port: int = DEFAULT_PORT) -> str:
    """The link that signs a browser in (the server swaps it for a cookie)."""
    return f"http://{host}:{port}/?token={quote(token, safe='')}"


def presented_token(headers) -> str:
    """Token from the Authorization / X-Voice-Token header, else the login cookie.

    A browser cannot put headers on a page load or an ``<audio>`` element (#327)."""
    auth = headers.get("Authorization") or ""
    if auth.lower().startswith("bearer "):
        return auth[7:].strip()
    if headers.get("X-Voice-Token"):
        return headers.get("X-Voice-Token").strip()
    for part in (headers.get("Cookie") or "").split(";"):
        name, _, value = part.strip().partition("=")
        if name == COOKIE_NAME:
            return unquote(value)
    return ""


INDEX_HTML = """<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>ClaudeSpeak - Transcript</title>
<style>
  :root {
    --bg: #0f1115;
    --panel: #1a1d24;
    --border: #2a2f3a;
    --text: #e6e9ef;
    --muted: #8a92a3;
    --accent: #7fc7ff;
    --accent-hover: #a4d7ff;
  }
  * { box-sizing: border-box; }
  body {
    font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
    margin: 0;
    padding: 0;
    background: var(--bg);
    color: var(--text);
    min-height: 100vh;
  }
  header {
    position: sticky;
    top: 0;
    background: var(--panel);
    border-bottom: 1px solid var(--border);
    padding: 16px 24px;
    display: flex;
    align-items: center;
    justify-content: space-between;
    z-index: 10;
  }
  h1 {
    margin: 0;
    font-size: 18px;
    color: var(--accent);
    font-weight: 600;
  }
  .status {
    color: var(--muted);
    font-size: 13px;
  }
  main {
    max-width: 960px;
    margin: 0 auto;
    padding: 20px;
  }
  .controls {
    display: flex;
    gap: 12px;
    margin-bottom: 16px;
    align-items: center;
  }
  input[type="search"] {
    flex: 1;
    background: var(--panel);
    border: 1px solid var(--border);
    color: var(--text);
    padding: 8px 12px;
    border-radius: 6px;
    font-size: 14px;
    outline: none;
  }
  input[type="search"]:focus { border-color: var(--accent); }
  button {
    background: var(--panel);
    color: var(--text);
    border: 1px solid var(--border);
    padding: 8px 14px;
    border-radius: 6px;
    cursor: pointer;
    font-size: 13px;
  }
  button:hover { background: #242832; border-color: var(--accent); }
  .entry {
    background: var(--panel);
    border: 1px solid var(--border);
    border-left: 3px solid var(--accent);
    padding: 14px 18px;
    margin-bottom: 10px;
    border-radius: 6px;
  }
  .entry-head {
    display: flex;
    justify-content: space-between;
    align-items: center;
    margin-bottom: 8px;
  }
  .ts { color: var(--muted); font-size: 12px; font-variant-numeric: tabular-nums; }
  .id { color: var(--muted); font-size: 11px; }
  .text {
    margin: 6px 0 10px 0;
    font-size: 15px;
    line-height: 1.5;
    white-space: pre-wrap;
    word-wrap: break-word;
  }
  .meta {
    display: flex;
    gap: 14px;
    color: var(--muted);
    font-size: 11px;
    margin-bottom: 8px;
  }
  .player-row {
    display: flex;
    align-items: center;
    gap: 10px;
  }
  audio {
    flex: 1;
    height: 32px;
  }
  .empty {
    text-align: center;
    color: var(--muted);
    padding: 60px 20px;
  }
</style>
</head>
<body>
<header>
  <h1>&#x1F5E3; ClaudeSpeak &mdash; Spoken History</h1>
  <div class="status" id="status">Loading...</div>
</header>
<main>
  <div class="controls">
    <input type="search" id="search" placeholder="Filter transcripts..." />
    <button onclick="load()">Refresh</button>
    <label style="color:var(--muted);font-size:12px;display:flex;align-items:center;gap:6px;">
      <input type="checkbox" id="auto" checked />Auto
    </label>
  </div>
  <div id="list"></div>
</main>

<script>
// Keep a map of id -> DOM element so we can update the list incrementally
// without replacing existing .entry nodes.  Replacing nodes would destroy
// any currently playing <audio> element, cutting off playback mid-stream.
const rendered = new Map();
let filterText = "";

function escapeHtml(s) {
  return (s || '').replace(/[&<>]/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;'}[c]));
}

function buildEntry(e) {
  const div = document.createElement('div');
  div.className = 'entry';
  div.dataset.id = e.id;
  const d = new Date(e.timestamp * 1000);
  const ts = d.toLocaleString();
  const dur = (e.duration_ms / 1000).toFixed(1) + 's';
  div.innerHTML = `
    <div class="entry-head">
      <span class="ts">${ts}</span>
      <span class="id">#${e.id}</span>
    </div>
    <div class="text">${escapeHtml(e.text)}</div>
    <div class="meta">
      <span>voice: ${escapeHtml(e.voice) || '-'}</span>
      <span>rate: ${escapeHtml(e.rate) || '-'}</span>
      <span>duration: ${dur}</span>
    </div>
    <div class="player-row">
      <audio controls preload="metadata" src="/api/transcripts/${e.id}/audio"></audio>
    </div>
  `;
  return div;
}

function applyFilter() {
  const q = filterText.toLowerCase();
  for (const [, node] of rendered) {
    const text = node.querySelector('.text').textContent.toLowerCase();
    node.style.display = q && !text.includes(q) ? 'none' : '';
  }
}

async function load() {
  try {
    const r = await fetch('/api/transcripts');
    if (!r.ok) throw new Error('HTTP ' + r.status);
    const data = await r.json();
    const entries = data.entries || [];
    document.getElementById('status').textContent = entries.length + ' entries';

    const list = document.getElementById('list');
    const empty = list.querySelector('.empty');
    if (empty) empty.remove();

    if (entries.length === 0 && rendered.size === 0) {
      list.innerHTML = '<div class="empty">No transcripts yet. Speak something from Claude.</div>';
      return;
    }

    // Entries come newest-first from the API.
    const seen = new Set();
    // Walk from oldest to newest so prepending yields the correct order.
    for (let i = entries.length - 1; i >= 0; i--) {
      const e = entries[i];
      seen.add(e.id);
      if (!rendered.has(e.id)) {
        const node = buildEntry(e);
        list.prepend(node);
        rendered.set(e.id, node);
      }
    }
    // Remove entries that have vanished from the backend (e.g. DB pruned).
    for (const [id, node] of rendered) {
      if (!seen.has(id)) {
        node.remove();
        rendered.delete(id);
      }
    }
    applyFilter();
  } catch (e) {
    document.getElementById('status').textContent = 'Error: ' + e.message;
  }
}

document.getElementById('search').addEventListener('input', e => {
  filterText = e.target.value;
  applyFilter();
});

setInterval(() => {
  if (document.getElementById('auto').checked) load();
}, 3000);

load();
</script>
</body>
</html>
"""


class TranscriptUIServer:
    """Background HTTP server exposing transcript list + audio replay."""

    def __init__(
        self,
        store: TranscriptStore,
        host: str = DEFAULT_HOST,
        port: int = DEFAULT_PORT,
    ) -> None:
        self.store = store
        self.host = host
        self.port = port
        #: Required on every data endpoint; set by :meth:`start` (#129).
        self.token: Optional[str] = None
        self._httpd: Optional[ThreadingHTTPServer] = None
        self._thread: Optional[threading.Thread] = None

    def start(self) -> None:
        store_ref = self.store
        ui = self
        _logger = logger

        class Handler(BaseHTTPRequestHandler):
            # Silence the default stderr access log
            def log_message(self, format, *args):  # noqa: A002
                return

            def _guard(self) -> bool:
                if request_allowed(self.headers, self.server.server_port, ui.token):
                    return True
                self.send_error(403, "Forbidden")
                return False

            def _sign_in(self, token: str) -> None:
                """Swap a valid token for the cookie and drop it from the address bar."""
                self.send_response(303)
                self.send_header("Location", "/")
                self.send_header(
                    "Set-Cookie",
                    f"{COOKIE_NAME}={quote(token, safe='')}; HttpOnly; SameSite=Strict; Path=/",
                )
                self.send_header("Cache-Control", "no-store")
                self.send_header("Referrer-Policy", "no-referrer")
                self.send_header("Content-Length", "0")
                self.end_headers()

            def do_POST(self):
                if self.path != "/login" or not same_site_request(self.headers, self.server.server_port):
                    self.send_error(403, "Forbidden")
                    return
                length = self.headers.get("Content-Length") or ""
                if not (length.isascii() and length.isdigit() and int(length) <= 4096):
                    self.send_error(400, "Bad Request")
                    return
                form = parse_qs(self.rfile.read(int(length)).decode("utf-8", "replace"))
                token = (form.get("token") or [""])[0].strip()
                if not token_ok(token, ui.token):
                    self.send_error(403, "Forbidden")
                    return
                self._sign_in(token)

            def do_DELETE(self):
                if not self._guard():
                    return
                path = unquote(self.path.split("?", 1)[0])
                parts = path.split("/")
                if len(parts) == 4 and parts[1:3] == ["api", "transcripts"] and _ENTRY_ID.fullmatch(parts[3]):
                    if store_ref.delete_entry(int(parts[3])):
                        self._send_json({"deleted": int(parts[3])})
                    else:
                        self.send_error(404, "Not Found")
                else:
                    self.send_error(404, "Not Found")

            # --- routes ---
            def do_GET(self):
                route, _, query = self.path.partition("?")
                if route in ("/", "/index.html") and same_site_request(self.headers, self.server.server_port):
                    # The sign-in link: /?token=... sets the cookie, then redirects to /.
                    link_token = (parse_qs(query).get("token") or [""])[0].strip()
                    if link_token and token_ok(link_token, ui.token):
                        self._sign_in(link_token)
                        return
                    # A browser without the token gets a sign-in form, never data.
                    if not token_ok(presented_token(self.headers), ui.token):
                        self._send_html(LOGIN_HTML, status=403 if link_token else 200)
                        return
                if not self._guard():
                    return
                try:
                    path = unquote(self.path.split("?", 1)[0])
                    if path in ("/", "/index.html"):
                        self._send_html(INDEX_HTML)
                    elif path == "/api/transcripts":
                        self._send_json(
                            {"entries": store_ref.list_entries(limit=500)}
                        )
                    elif path.startswith("/api/transcripts/") and path.endswith(
                        "/audio"
                    ):
                        self._serve_audio(path)
                    elif path == "/api/health":
                        self._send_json(
                            {"ok": True, "count": store_ref.count()}
                        )
                    else:
                        self.send_error(404, "Not Found")
                except Exception as e:  # pragma: no cover - defensive
                    _logger.warning(f"UI handler error: {e}")
                    try:
                        self.send_error(500, "Internal Error")
                    except Exception:
                        pass

            def _serve_audio(self, path: str) -> None:
                parts = path.split("/")
                # /api/transcripts/{id}/audio -> ['', 'api', 'transcripts', '{id}', 'audio']
                if len(parts) < 5:
                    self.send_error(404)
                    return
                try:
                    entry_id = int(parts[3])
                except ValueError:
                    self.send_error(404)
                    return

                audio_path = store_ref.get_audio_path(entry_id)
                if not audio_path:
                    self.send_error(404, "Audio not found")
                    return

                file_size = audio_path.stat().st_size

                # Parse Range header - Chrome's <audio> element requires a
                # proper 206 Partial Content response, otherwise playback
                # cuts out after a few seconds.
                range_header = self.headers.get("Range")
                start, end = 0, file_size - 1
                is_range = False

                if range_header and range_header.startswith("bytes="):
                    try:
                        spec = range_header[len("bytes=") :].split(",", 1)[0].strip()
                        s, _, e = spec.partition("-")
                        if s == "" and e:
                            # Suffix range: last N bytes
                            length = int(e)
                            start = max(0, file_size - length)
                            end = file_size - 1
                        else:
                            start = int(s)
                            end = int(e) if e else file_size - 1
                        if start > end or start >= file_size:
                            self.send_response(416)
                            self.send_header(
                                "Content-Range", f"bytes */{file_size}"
                            )
                            self.end_headers()
                            return
                        end = min(end, file_size - 1)
                        is_range = True
                    except ValueError:
                        # Malformed Range - fall back to full response
                        start, end, is_range = 0, file_size - 1, False

                length = end - start + 1

                if is_range:
                    self.send_response(206)
                    self.send_header("Content-Range", f"bytes {start}-{end}/{file_size}")
                else:
                    self.send_response(200)

                self.send_header("Content-Type", "audio/wav")
                self.send_header("Accept-Ranges", "bytes")
                self.send_header("Content-Length", str(length))
                self.send_header("Cache-Control", "no-store")
                self.end_headers()

                # Stream from disk so we don't hold large files in memory
                # and so large Range responses don't exhaust the socket buffer.
                try:
                    with audio_path.open("rb") as f:
                        if start:
                            f.seek(start)
                        remaining = length
                        chunk = 64 * 1024
                        while remaining > 0:
                            buf = f.read(min(chunk, remaining))
                            if not buf:
                                break
                            self.wfile.write(buf)
                            remaining -= len(buf)
                except (BrokenPipeError, ConnectionAbortedError, ConnectionResetError):
                    # Browser closed the connection (normal during seek) - ignore
                    pass

            def _send_html(self, body: str, status: int = 200) -> None:
                data = body.encode("utf-8")
                self.send_response(status)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Content-Length", str(len(data)))
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                self.wfile.write(data)

            def _send_json(self, obj: dict) -> None:
                data = json.dumps(obj).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/json; charset=utf-8")
                self.send_header("Content-Length", str(len(data)))
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                self.wfile.write(data)

        try:
            self._httpd = ThreadingHTTPServer((self.host, self.port), Handler)
        except OSError as e:
            logger.warning(
                f"Transcript UI could not bind {self.host}:{self.port}: {e}"
            )
            self._httpd = None
            return

        # Only the process that holds the port reads or creates the token, so two
        # connector processes never race to write different ones.
        try:
            self.token = load_or_create_token(self.store.data_dir)
        except OSError as e:
            logger.warning(f"Transcript UI disabled: no access token ({e})")
            self._httpd.server_close()
            self._httpd = None
            return

        self._thread = threading.Thread(
            target=self._httpd.serve_forever,
            name="transcript-ui",
            daemon=True,
        )
        self._thread.start()
        source = TOKEN_ENV if os.environ.get(TOKEN_ENV, "").strip() else str(Path(self.store.data_dir) / TOKEN_FILE)
        logger.info(
            f"Transcript UI serving on http://{self.host}:{self._httpd.server_port} "
            f"(token required: {source}; sign-in link: python -m claude_voice_connector.ui_server --url)"
        )

    def stop(self) -> None:
        if self._httpd is not None:
            try:
                self._httpd.shutdown()
                self._httpd.server_close()
            except Exception as e:  # pragma: no cover - defensive
                logger.warning(f"UI server shutdown error: {e}")
            self._httpd = None
            self._thread = None


def main(argv: Optional[list[str]] = None) -> int:
    """``python -m claude_voice_connector.ui_server [--open]``: the way into the UI.

    Prints the sign-in link (``VOICE_UI_TOKEN`` if set, else the token the running
    connector keeps in its data dir). ``--open`` also opens it in the default browser
    through a private redirect file (0600; on Windows an ACL for the current user), so
    the token is not on a command line."""
    import argparse
    import html
    import sys
    import webbrowser

    from .transcript_store import DEFAULT_DATA_DIR

    ap = argparse.ArgumentParser(
        prog="python -m claude_voice_connector.ui_server",
        description="Print (or open) the sign-in link of the ClaudeSpeak transcript UI.",
    )
    ap.add_argument("--url", action="store_true", help="print the sign-in link (the default)")
    ap.add_argument("--open", action="store_true", help="also open it in the default browser")
    ap.add_argument("--data-dir", type=Path, default=DEFAULT_DATA_DIR, help="transcript data folder")
    ap.add_argument("--port", type=int, default=DEFAULT_PORT, help="transcript UI port")
    args = ap.parse_args(argv)

    token = os.environ.get(TOKEN_ENV, "").strip()
    if not token:
        try:
            token = (args.data_dir / TOKEN_FILE).read_text(encoding="ascii").strip()
        except (OSError, UnicodeDecodeError):
            token = ""
    if not token:
        print(
            f"No token yet: the connector writes {args.data_dir / TOKEN_FILE} when its transcript UI "
            "first starts (or set VOICE_UI_TOKEN).",
            file=sys.stderr,
        )
        return 1
    url = sign_in_url(token, port=args.port)
    print(url)
    if args.open:
        page = args.data_dir / "ui_sign_in.html"
        try:
            fd = os.open(page, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                make_private(page, 0o600)  # before the token goes in
                f.write(f'<!DOCTYPE html><meta http-equiv="refresh" content="0;url={html.escape(url)}">\n')
        except OSError as e:
            try:
                page.unlink()
            except OSError:
                pass
            print(f"Did not open the browser: could not write a private sign-in page ({e})", file=sys.stderr)
            return 1
        webbrowser.open(page.resolve().as_uri())
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
