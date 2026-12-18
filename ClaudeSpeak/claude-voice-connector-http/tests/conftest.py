"""Pytest bootstrap for the voice HTTP/MCP service tests."""
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
STDIO_SRC = HERE.parent / "claude-voice-connector-stdio" / "src"
for p in (str(HERE), str(STDIO_SRC)):
    if p not in sys.path:
        sys.path.insert(0, p)

# Headless CI has no PortAudio/PulseAudio: importing sounddevice raises at import
# time. Tests never open a real device, so substitute an inert module.
try:
    import sounddevice  # noqa: F401
except Exception:  # pragma: no cover - environment dependent
    import types

    _sd = types.ModuleType("sounddevice")
    _sd.OutputStream = object
    _sd.query_devices = lambda *a, **k: []
    _sd.PortAudioError = RuntimeError
    sys.modules["sounddevice"] = _sd

import pytest  # noqa: E402


@pytest.fixture(autouse=True)
def _clean_env(monkeypatch, tmp_path):
    """Every test starts in open mode with a throw-away models dir."""
    for var in ("VOICE_API_TOKEN", "VOICE_ALLOWED_ORIGINS", "CLAUDE_SPEAK_HOST",
                "SPEECH_MCP_HOST", "VOICE_BIND_HOST", "VOICE_ALLOW_INSECURE"):
        monkeypatch.delenv(var, raising=False)
    # Most tests exercise behaviour, not auth: opt out explicitly (the secure default is
    # covered by test_secure_by_default.py, which removes this).
    monkeypatch.setenv("VOICE_ALLOW_INSECURE", "1")
    # The service warms a real Piper model at start; the fake model below cannot load.
    # test_narration_service.py turns it on where it is the subject.
    monkeypatch.setenv("VOICE_WARMUP", "0")
    models = tmp_path / "models"
    models.mkdir()
    (models / "en_GB-jenny_dioco-medium.onnx").write_bytes(b"x")
    monkeypatch.setenv("VOICE_MODELS_DIR", str(models))
    yield
