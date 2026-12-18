"""Pytest configuration and fixtures."""

import sys
from pathlib import Path

import pytest

# Add src to path for imports
src_path = Path(__file__).parent.parent / "src"
sys.path.insert(0, str(src_path))

# A machine without PortAudio (headless CI) cannot import sounddevice, and the
# package imports it. No test opens a real device, so substitute an inert module.
try:
    import sounddevice  # noqa: F401
except Exception:  # pragma: no cover - environment dependent
    import types

    _sd = types.ModuleType("sounddevice")
    _sd.OutputStream = object
    _sd.query_devices = lambda *a, **k: []
    _sd.PortAudioError = RuntimeError
    sys.modules["sounddevice"] = _sd


@pytest.fixture
def sample_ssml():
    """Simple SSML for testing."""
    return '<speak version="1.0" xmlns="http://www.w3.org/2001/10/synthesis" xml:lang="en-US">Hello world</speak>'


@pytest.fixture
def long_ssml():
    """Long SSML that requires segmentation."""
    content = "This is a test sentence. " * 200
    return f'<speak version="1.0" xmlns="http://www.w3.org/2001/10/synthesis" xml:lang="en-US">{content}</speak>'


@pytest.fixture
def ssml_with_prosody():
    """SSML with prosody elements."""
    return '''<speak version="1.0" xmlns="http://www.w3.org/2001/10/synthesis" xml:lang="en-US">
        <prosody rate="fast">This is fast.</prosody>
        <break time="500ms"/>
        <prosody rate="slow">This is slow.</prosody>
    </speak>'''
