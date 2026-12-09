#!/usr/bin/env python3
"""
Set usage for a `manual` provider - one that has no local telemetry to read.

    set_manual.py grok 40                       # 40% used, no reset time
    set_manual.py grok 40 --window "2-hour" --resets-in 90
    set_manual.py grok 40 --plan "My Plan"
    set_manual.py grok --clear

Writes ~/.aiusage/manual/<id>.json, then refreshes the snapshot.
"""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path.home() / ".aiusage"
MANUAL = ROOT / "manual"
COLLECTOR = Path(__file__).with_name("aiusage_collect.py")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("provider", help="provider id, e.g. grok")
    parser.add_argument("percent", nargs="?", type=float,
                        help="percent USED, 0-100")
    parser.add_argument("--window", default="Usage", help="window label")
    parser.add_argument("--resets-in", type=float, metavar="MINUTES",
                        help="minutes until this window resets")
    parser.add_argument("--plan", help="plan name shown in the panel")
    parser.add_argument("--clear", action="store_true",
                        help="remove this provider's reading")
    args = parser.parse_args()

    target = MANUAL / f"{args.provider}.json"

    if args.clear:
        target.unlink(missing_ok=True)
        print(f"cleared {target}")
    else:
        if args.percent is None:
            parser.error("percent is required unless --clear is given")
        if not 0 <= args.percent <= 100:
            parser.error("percent must be between 0 and 100")

        resets_at = (int(time.time() + args.resets_in * 60)
                     if args.resets_in is not None else None)
        MANUAL.mkdir(parents=True, exist_ok=True)
        target.write_text(json.dumps({
            "updated_at": int(time.time()),
            "plan": args.plan,
            "windows": [{
                "id": "manual",
                "label": args.window,
                "used_percent": args.percent,
                "resets_at": resets_at,
            }],
        }, indent=2) + "\n")
        print(f"{args.provider}: {args.percent:g}% used -> {target}")

    # Reflect it immediately rather than waiting for the 5-minute tick.
    try:
        python = (ROOT / "python-path").read_text().strip() or sys.executable
    except OSError:
        python = sys.executable
    subprocess.run([python, str(COLLECTOR)], check=False)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
