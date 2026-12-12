"""Copy the seeded `{slug -> agent_id}` map to Phoenix's priv/ dir so the
chat-bridge controller can resolve `?agent=<slug>` -> `?agent_id=<id>`.

The source is parsed and validated *before* anything is written, and the
destination is replaced atomically, so Phoenix never sees a truncated or
undecodable agents.json (#127)."""
from __future__ import annotations

import json
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

from common import atomic_write_text  # noqa: E402

REPO_ROOT = HERE.parent.parent
SRC = REPO_ROOT / "scripts" / ".suite" / "state" / "librechat.agents.json"
DST_DIR = REPO_ROOT / "active_inference" / "apps" / "workbench_web" / "priv" / "librechat"
DST = DST_DIR / "agents.json"


def export(src: Path = SRC, dst: Path = DST) -> int:
    if not src.exists():
        print(f"[export] {src} missing -- run agents.py first", file=sys.stderr)
        return 1
    try:
        mapping = json.loads(src.read_text(encoding="utf-8"))
    except json.JSONDecodeError as e:
        print(f"[export] {src} is not valid JSON ({e}); leaving {dst} untouched", file=sys.stderr)
        return 1
    if not isinstance(mapping, dict) or not all(isinstance(k, str) and isinstance(v, str) for k, v in mapping.items()):
        print(f"[export] {src} is not a {{slug: id}} map; leaving {dst} untouched", file=sys.stderr)
        return 1
    atomic_write_text(dst, json.dumps(mapping, indent=2))
    print(f"[export] wrote {dst} ({len(mapping)} slugs)")
    return 0


def main() -> int:
    return export()


if __name__ == "__main__":
    sys.exit(main())
