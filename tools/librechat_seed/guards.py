"""Guards against a truncated content snapshot wiping the catalogue (#330)."""
from __future__ import annotations

import json
import os
from pathlib import Path

#: Collections every content snapshot must carry, each non-empty.
REQUIRED = ("chapters", "equations", "models", "sessions", "glossary", "labs", "paths")
#: Set to 1 when content was removed on purpose.
ALLOW_SHRINK = "SEED_ALLOW_SHRINK"


def shrink_allowed() -> bool:
    return os.environ.get(ALLOW_SHRINK, "").strip() == "1"


def load_suite_content(path: Path) -> dict:
    """The snapshot, or ``ValueError`` when it is not a complete one."""
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError(f"{path} is not a JSON object")
    missing = [k for k in REQUIRED if not (isinstance(data.get(k), list) and data[k])]
    if missing:
        raise ValueError(f"{path} is incomplete: empty or missing {', '.join(missing)}")
    return data


def shrunk(old: dict[str, int], new: dict[str, int]) -> str | None:
    """Why ``new`` must not replace ``old``, else None."""
    lost = [f"{k} {old[k]} -> {new.get(k, 0)}" for k in old if new.get(k, 0) < old[k]]
    if lost and not shrink_allowed():
        return f"the catalogue would shrink ({', '.join(lost)}); set {ALLOW_SHRINK}=1 if that is intended"
    return None


def mass_removal(removing: int, total: int) -> str | None:
    """Why a reconcile must not delete ``removing`` of ``total`` items, else None.

    A rename or a retired entry or two is normal; more than a quarter looks
    like a broken catalogue."""
    if removing > max(2, total // 4) and not shrink_allowed():
        return f"refusing to delete {removing} of {total}; set {ALLOW_SHRINK}=1 if that is intended"
    return None
