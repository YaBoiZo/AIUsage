#!/usr/bin/env python3
"""
Claude Code statusLine command.

Two jobs:
  1. Cache the subscription rate-limit block to ~/.aiusage/raw/claude.json so
     the AI Usage menu bar app and iPhone widget have fresh Claude numbers.
  2. Print a compact status line for the Claude Code footer.

Claude Code only includes `rate_limits` for subscription accounts, and only
after the first API response of a session - so an absent block is normal, not
an error. When it is absent we leave the previous cache untouched rather than
overwrite good data with nothing.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path.home() / ".aiusage"
RAW = ROOT / "raw"
COLLECTOR = Path(__file__).with_name("aiusage_collect.py")


def cache(payload: dict) -> None:
    limits = payload.get("rate_limits")
    if not limits:
        return

    RAW.mkdir(parents=True, exist_ok=True)
    record = {
        "captured_at": int(time.time()),
        "rate_limits": limits,
        "model": (payload.get("model") or {}).get("display_name"),
        "version": payload.get("version"),
    }
    tmp = RAW / "claude.json.tmp"
    tmp.write_text(json.dumps(record, indent=2) + "\n")
    tmp.replace(RAW / "claude.json")

    # Refresh the merged snapshot without blocking the status line render.
    try:
        subprocess.Popen(
            [sys.executable, str(COLLECTOR)],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
    except OSError:
        pass


def render(payload: dict) -> str:
    parts = []

    model = (payload.get("model") or {}).get("display_name")
    if model:
        parts.append(model)

    cwd = payload.get("workspace", {}).get("current_dir") or payload.get("cwd")
    if cwd:
        parts.append(Path(cwd).name)

    ctx = (payload.get("context_window") or {}).get("used_percentage")
    if ctx is not None:
        parts.append(f"ctx {ctx:.0f}%")

    limits = payload.get("rate_limits") or {}
    five = (limits.get("five_hour") or {}).get("used_percentage")
    week = (limits.get("seven_day") or {}).get("used_percentage")
    if five is not None:
        parts.append(f"5h {five:.0f}%")
    if week is not None:
        parts.append(f"7d {week:.0f}%")

    return "  ".join(parts)


def main() -> int:
    try:
        payload = json.load(sys.stdin)
    except (json.JSONDecodeError, ValueError):
        return 0

    cache(payload)
    line = render(payload)
    if line:
        print(line)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
