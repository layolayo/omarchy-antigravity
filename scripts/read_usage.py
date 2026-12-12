#!/usr/bin/env python3
"""
Bounded, hardened reader for Omarchy's native Antigravity usage record
(~/.local/state/omarchy/agents/usage/agy.json).

Enforces symlink/FIFO resistance, a strict 256 KiB file size ceiling before
reading, and strict collection/string bounds so an oversized or corrupted
usage file can never exhaust shell memory or stall QML.
"""

from __future__ import annotations

import fcntl
import json
import os
from pathlib import Path
import stat
import sys
from typing import Any, Dict, List, Optional

sys.path.insert(0, str(Path(__file__).resolve().parent))
from secure_fs import open_verified_chain

MAX_USAGE_BYTES = 256 * 1024  # 256 KiB hard ceiling
MAX_LIMITS = 16
MAX_MODELS = 64


def _default_usage_dir() -> Path:
    state_home = os.environ.get("XDG_STATE_HOME")
    if state_home:
        return Path(state_home) / "omarchy" / "agents" / "usage"
    return Path.home() / ".local" / "state" / "omarchy" / "agents" / "usage"


def _clamp01(value: Any) -> float:
    try:
        n = float(value)
    except (TypeError, ValueError):
        return 0.0
    if n != n:  # NaN
        return 0.0
    return max(0.0, min(1.0, n))


def _bound_int(value: Any) -> int:
    try:
        n = int(round(float(value)))
    except (TypeError, ValueError):
        return 0
    return max(0, min(n, 10**15))


def _bound_str(value: Any, max_len: int) -> str:
    if not isinstance(value, str):
        return ""
    return value[:max_len]


def read_bounded_usage(
    usage_dir: Optional[Path] = None,
    filename: str = "agy.json",
) -> Optional[Dict[str, Any]]:
    """Safely read, bound, and sanitise agy.json without loading oversized files."""
    if "/" in filename or "\\" in filename or filename in ("", ".", ".."):
        return None

    target_dir = usage_dir or _default_usage_dir()
    dir_fd = open_verified_chain(target_dir, want_dir=True, require_root=False)
    if dir_fd is None:
        return None

    raw_bytes: Optional[bytes] = None
    try:
        flags = os.O_RDONLY | getattr(os, "O_CLOEXEC", 0) | getattr(os, "O_NOFOLLOW", 0) | os.O_NONBLOCK
        try:
            fd = os.open(filename, flags, dir_fd=dir_fd)
        except OSError:
            return None
        try:
            st = os.fstat(fd)
            if not stat.S_ISREG(st.st_mode):
                return None
            if st.st_size > MAX_USAGE_BYTES:
                return None

            fl = fcntl.fcntl(fd, fcntl.F_GETFL)
            fcntl.fcntl(fd, fcntl.F_SETFL, fl & ~os.O_NONBLOCK)

            chunks: List[bytes] = []
            total = 0
            while total <= MAX_USAGE_BYTES:
                chunk = os.read(fd, min(65536, MAX_USAGE_BYTES + 1 - total))
                if not chunk:
                    break
                chunks.append(chunk)
                total += len(chunk)
            if total > MAX_USAGE_BYTES:
                return None
            raw_bytes = b"".join(chunks)
        finally:
            try:
                os.close(fd)
            except OSError:
                pass
    finally:
        try:
            os.close(dir_fd)
        except OSError:
            pass

    if not raw_bytes:
        return None

    try:
        parsed = json.loads(raw_bytes.decode("utf-8", errors="strict"))
    except (UnicodeDecodeError, json.JSONDecodeError, ValueError):
        return None

    if not isinstance(parsed, dict):
        return None

    raw_limits = parsed.get("limits")
    clean_limits: List[Dict[str, Any]] = []
    if isinstance(raw_limits, list):
        for item in raw_limits[:MAX_LIMITS]:
            if not isinstance(item, dict):
                continue
            clean_limits.append({
                "title": _bound_str(item.get("title") or item.get("label") or "Limit", 48),
                "label": _bound_str(item.get("label") or item.get("title") or "Limit", 64),
                "percent": _clamp01(item.get("percent")),
                "resetsAt": _bound_str(item.get("resetsAt"), 64),
            })

    raw_models = parsed.get("todayTokensByModel")
    clean_models: Dict[str, int] = {}
    if isinstance(raw_models, dict):
        for idx, (k, v) in enumerate(raw_models.items()):
            if idx >= MAX_MODELS:
                break
            if isinstance(k, str) and 0 < len(k) <= 64:
                clean_models[k] = _bound_int(v)

    return {
        "ready": bool(parsed.get("ready", False)),
        "tierLabel": _bound_str(parsed.get("tierLabel"), 48),
        "limitsStale": bool(parsed.get("limitsStale", False)),
        "limitsFetchedAt": _bound_int(parsed.get("limitsFetchedAt")),
        "usageStatusText": _bound_str(parsed.get("usageStatusText"), 160),
        "authHelpText": _bound_str(parsed.get("authHelpText"), 160),
        "limits": clean_limits,
        "todayPrompts": _bound_int(parsed.get("todayPrompts")),
        "todaySessions": _bound_int(parsed.get("todaySessions")),
        "todayTotalTokens": _bound_int(parsed.get("todayTotalTokens")),
        "todayTokensByModel": clean_models,
    }


def main() -> None:
    record = read_bounded_usage()
    if record is None:
        print(json.dumps({"status": "unavailable"}))
        return
    record["status"] = "ok"
    print(json.dumps(record, separators=(",", ":")))


if __name__ == "__main__":
    main()
