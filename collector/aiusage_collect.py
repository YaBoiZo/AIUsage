#!/usr/bin/env python3
"""
aiusage collector
=================
Gathers subscription rate-limit usage for each configured AI provider and
writes a single normalised snapshot to ~/.aiusage/state.json, then mirrors it
into iCloud Drive so the iPhone widget can read it.

Every percentage in state.json is "percent USED" (0-100), never remaining.

Data sources:
  claude  - Anthropic's usage endpoint, read with Claude Code's own stored
            token; when that has expired, Claude Code refreshes it by running
            its local `/usage` command. Falls back to the statusLine hook cache.
  codex   - the bundled Codex app-server (`account/rateLimits/read`), falling
            back to ~/.codex/sessions rollout logs
  manual  - any JSON dropped in ~/.aiusage/manual/<id>.json
"""

from __future__ import annotations

import json
import os
import re
import shutil
import sys
import time
from pathlib import Path

HOME = Path.home()
ROOT = HOME / ".aiusage"
RAW = ROOT / "raw"
MANUAL = ROOT / "manual"
STATE = ROOT / "state.json"
PROVIDERS = ROOT / "providers.json"
ICLOUD = HOME / "Library/Mobile Documents/com~apple~CloudDocs/AIUsage"
# Scriptable can only read its own iCloud container, so the phone widget is fed
# from here rather than from the general iCloud Drive copy above.
SCRIPTABLE = HOME / "Library/Mobile Documents/iCloud~dk~simonbs~Scriptable/Documents"
# The macOS widget extension is sandboxed and cannot reach ~/.aiusage, so it is
# fed through its own container. The directory only exists once the widget has
# run at least once; we write into it but never create it ourselves, since the
# system owns the container's metadata.
WIDGET_CONTAINER = HOME / "Library/Containers/local.aiusage.widget/Data/Documents"
# The widget's host app is sandboxed too, and gets its own separate container.
HOST_CONTAINER = HOME / "Library/Containers/local.aiusage/Data/Documents"

# A window is considered stale (greyed out in the UI) after this long.
STALE_AFTER = 60 * 60  # 1 hour
# Must match StartInterval in the LaunchAgent that install.sh writes.
COLLECT_INTERVAL = 300


# --------------------------------------------------------------------------
# provider configuration
# --------------------------------------------------------------------------

# Accents are identity, not status: nothing else in the UI recolours a bar, so
# two providers must never be close in hue. Ordered by how far apart they read
# from each other; a provider with no accent gets the next unused one.
ACCENT_PALETTE = [
    "#FF8A4C",  # orange
    "#35A7FF",  # blue
    "#C77DFF",  # violet
    "#4BE37B",  # green
    "#FFD166",  # gold
    "#4FE8D8",  # teal
    "#FF7AC6",  # pink
]

DEFAULT_PROVIDERS = [
    {
        "id": "claude",
        "name": "Claude",
        "source": "claude",
        "accent": "#FF8A4C",
        "enabled": True,
    },
    {
        "id": "codex",
        "name": "Codex",
        "source": "codex",
        "accent": "#35A7FF",
        "enabled": True,
    },
    {
        "id": "grok",
        "name": "Grok",
        "source": "manual",
        "accent": "#C77DFF",
        "enabled": False,
    },
]


def load_providers() -> list[dict]:
    """Read providers.json, creating it with sensible defaults on first run."""
    if not PROVIDERS.exists():
        PROVIDERS.parent.mkdir(parents=True, exist_ok=True)
        PROVIDERS.write_text(json.dumps(DEFAULT_PROVIDERS, indent=2) + "\n")
        return list(DEFAULT_PROVIDERS)
    try:
        data = json.loads(PROVIDERS.read_text())
    except (json.JSONDecodeError, OSError):
        return list(DEFAULT_PROVIDERS)
    if not isinstance(data, list):
        return list(DEFAULT_PROVIDERS)

    # Fill in accents for hand-added providers so a new AI is never left
    # colourless, and never lands on a hue already in use.
    taken = {p.get("accent") for p in data if isinstance(p, dict) and p.get("accent")}
    for entry in data:
        if isinstance(entry, dict) and not entry.get("accent"):
            spare = next((c for c in ACCENT_PALETTE if c not in taken), ACCENT_PALETTE[0])
            entry["accent"] = spare
            taken.add(spare)
    return data


# --------------------------------------------------------------------------
# helpers
# --------------------------------------------------------------------------


def window(wid: str, label: str, used: float | None, resets_at: int | None) -> dict | None:
    """Normalise one limit window. Returns None if there is no usable number."""
    if used is None:
        return None
    try:
        pct = float(used)
    except (TypeError, ValueError):
        return None
    return {
        "id": wid,
        "label": label,
        "used_percent": max(0.0, min(100.0, pct)),
        "resets_at": int(resets_at) if resets_at else None,
    }


def read_json(path: Path) -> dict | None:
    try:
        return json.loads(path.read_text())
    except (OSError, json.JSONDecodeError):
        return None


# --------------------------------------------------------------------------
# source: claude  (fed by the statusLine hook)
# --------------------------------------------------------------------------


CLAUDE_USAGE_URL = "https://api.anthropic.com/api/oauth/usage"
# Windows the endpoint can report. Model-specific ones are usually null.
CLAUDE_WINDOWS = [
    ("five_hour", "5h", "5-hour session"),
    ("seven_day", "7d", "Weekly"),
    ("seven_day_opus", "7d-opus", "Weekly (Opus)"),
    ("seven_day_sonnet", "7d-sonnet", "Weekly (Sonnet)"),
]


_CLAUDE_OAUTH_CACHE: tuple[float, dict | None] = (0.0, None)


def claude_oauth() -> dict | None:
    """
    Claude Code's OAuth record from the login keychain, read-only.

    Cached for a few seconds: one run used to shell out to `security` three or
    four times. Short enough that a refresh by `/usage` is seen right after.
    """
    global _CLAUDE_OAUTH_CACHE
    stamp, cached = _CLAUDE_OAUTH_CACHE
    if time.time() - stamp < 5:
        return cached

    import subprocess

    try:
        raw = subprocess.run(
            ["security", "find-generic-password", "-s", "Claude Code-credentials", "-w"],
            capture_output=True, text=True, timeout=10,
        ).stdout.strip()
        oauth = json.loads(raw).get("claudeAiOauth") or None
    except (OSError, ValueError, json.JSONDecodeError, subprocess.SubprocessError):
        oauth = None
    _CLAUDE_OAUTH_CACHE = (time.time(), oauth if isinstance(oauth, dict) else None)
    return _CLAUDE_OAUTH_CACHE[1]


def forget_claude_oauth() -> None:
    """Call after running Claude Code, which may have rotated the token."""
    global _CLAUDE_OAUTH_CACHE
    _CLAUDE_OAUTH_CACHE = (0.0, None)


def claude_token() -> tuple[str, str | None] | None:
    """
    The existing Claude Code OAuth access token, only while it is still valid.

    Strictly read-only. We never refresh the token and never write the keychain
    back: refreshing rotates the refresh token, and a botched write would log
    Claude Code out. When it expires, collect_claude() has Claude Code refresh
    it by running its own `/usage` command.
    """
    oauth = claude_oauth()
    if not oauth:
        return None

    token = oauth.get("accessToken")
    expires_at = oauth.get("expiresAt")
    if not token or not expires_at:
        return None
    # Treat as unusable slightly early rather than fire a request we know fails.
    if expires_at / 1000 <= time.time() + 30:
        return None
    return token, oauth.get("subscriptionType")


def ssl_context():
    """
    TLS context with verification always on.

    python.org Python builds on macOS ship without a usable CA bundle (their
    "Install Certificates.command" step), so a default context fails with
    CERTIFICATE_VERIFY_FAILED even though the system trusts the host. They do
    bundle certifi, so point at that rather than ever disabling verification.
    """
    import ssl

    try:
        import certifi

        return ssl.create_default_context(cafile=certifi.where())
    except ImportError:
        return ssl.create_default_context()


def _iso_to_epoch(value) -> int | None:
    if not isinstance(value, str):
        return None
    try:
        import datetime

        return int(datetime.datetime.fromisoformat(value).timestamp())
    except ValueError:
        return None


# The usage endpoint throttles (HTTP 429) if polled hard, and a throttled read
# used to drop us all the way back to the much older statusLine cache. Keep the
# last good response and refuse to re-fetch more often than this.
CLAUDE_API_CACHE = RAW / "claude_api.json"
CLAUDE_API_MIN_INTERVAL = 120  # seconds


def collect_claude_api() -> dict | None:
    """
    Live read of Claude's subscription limits, mirroring the Codex path.

    Served from a short-lived cache so that manual refreshes, the 5-minute
    LaunchAgent and the menu bar app cannot collectively hammer the endpoint
    into rate-limiting us.
    """
    cached = read_json(CLAUDE_API_CACHE)
    if cached and not rolled_over(cached.get("result")):
        age = time.time() - (cached.get("fetched_at") or 0)
        if age < CLAUDE_API_MIN_INTERVAL:
            return cached.get("result")

    fresh = _fetch_claude_api()
    if fresh:
        try:
            write_atomic(CLAUDE_API_CACHE,
                         json.dumps({"fetched_at": int(time.time()),
                                     "result": fresh}, indent=2) + "\n")
        except OSError:
            pass
        return fresh

    # Network failed or we were throttled. The previous good answer is far
    # better than falling back to a hook cache that may be hours older; let the
    # normal staleness rules in build_state() judge it on its own timestamp.
    if cached and cached.get("result"):
        return cached["result"]
    return None


def _fetch_claude_api() -> dict | None:
    creds = claude_token()
    if not creds:
        return None
    token, plan = creds

    import urllib.error
    import urllib.request

    request = urllib.request.Request(
        CLAUDE_USAGE_URL,
        headers={
            "Authorization": f"Bearer {token}",
            "anthropic-beta": "oauth-2025-04-20",
            "Accept": "application/json",
        },
    )
    try:
        with urllib.request.urlopen(request, timeout=15,
                                    context=ssl_context()) as response:
            data = json.loads(response.read().decode())
    except urllib.error.HTTPError as exc:
        log(f"claude: usage endpoint returned HTTP {exc.code}")
        return None
    except (urllib.error.URLError, TimeoutError, ValueError, OSError) as exc:
        log(f"claude: usage endpoint unreachable: {type(exc).__name__}")
        return None

    if not isinstance(data, dict):
        return None

    windows = []
    for key, wid, label in CLAUDE_WINDOWS:
        slot = data.get(key)
        if not isinstance(slot, dict):
            continue
        # This endpoint says `utilization`, not `used_percentage` as the
        # statusLine hook does, and gives ISO-8601 rather than epoch seconds.
        w = window(wid, label, slot.get("utilization"),
                   _iso_to_epoch(slot.get("resets_at")))
        if w:
            windows.append(w)
    if not windows:
        return None

    detail = None
    extra = data.get("extra_usage") or {}
    if extra.get("spend_limit_reached"):
        detail = "extra usage limit reached"
    elif extra.get("is_enabled"):
        detail = "extra usage on"

    return {
        "windows": windows,
        "updated_at": int(time.time()),
        "plan": plan,
        "detail": detail,
    }


CLAUDE_CLI_ATTEMPT = RAW / "claude_cli_attempt"
CLAUDE_CLI_MIN_INTERVAL = 10 * 60  # seconds


LOG_SEEN = RAW / "log_seen.json"
LOG_REPEAT_AFTER = 6 * 60 * 60  # seconds


def log(message: str, *, once: bool = True) -> None:
    """
    Report a failure on stderr, which the LaunchAgent appends to collector.log.

    Every Claude failure used to be swallowed, which is how the live read sat
    broken for three weeks with nothing to show why. Never pass credentials.

    Repeats are suppressed for LOG_REPEAT_AFTER: a fault that persists runs
    every 5 minutes, and 347 identical lines bury the one error that differs.
    Pass once=False for something genuinely worth seeing every time.
    """
    stamp = time.strftime("%Y-%m-%d %H:%M:%S")
    if not once:
        print(f"{stamp} {message}", file=sys.stderr)
        return

    seen = read_json(LOG_SEEN) or {}
    now = time.time()
    last = seen.get(message, 0)
    if now - last < LOG_REPEAT_AFTER:
        return
    seen[message] = int(now)
    # Forget entries we have stopped emitting so the file cannot grow forever.
    seen = {k: v for k, v in seen.items() if now - v < LOG_REPEAT_AFTER * 4}
    try:
        write_atomic(LOG_SEEN, json.dumps(seen, indent=2) + "\n")
    except OSError:
        pass
    print(f"{stamp} {message}", file=sys.stderr)


def claude_cli_logged_in() -> bool | None:
    """
    True / False from `claude auth status`, or None if that cannot be determined.

    Worth checking before blaming the output format: a signed-out CLI prints a
    cost summary instead of plan usage, which is indistinguishable from the
    format having changed.
    """
    binary = claude_binary()
    if not binary:
        return None

    import subprocess

    try:
        result = subprocess.run([str(binary), "auth", "status"],
                                capture_output=True, text=True, timeout=30)
        return bool(json.loads(result.stdout).get("loggedIn"))
    except (OSError, ValueError, json.JSONDecodeError, subprocess.SubprocessError):
        return None


def claude_binary() -> Path | None:
    for path in (HOME / ".local/bin/claude",
                 Path("/opt/homebrew/bin/claude"),
                 Path("/usr/local/bin/claude")):
        if path.exists() and os.access(path, os.X_OK):
            return path
    found = shutil.which("claude")
    return Path(found) if found else None


def run_claude_usage_command() -> str | None:
    """
    Run Claude Code's own `/usage` command non-interactively.

    `/usage` is a local command (`supportsNonInteractive`), so it makes no model
    call and spends no quota. Claude Code authenticates it the normal way, which
    refreshes its OAuth token in the keychain as a side effect. That is what
    keeps the endpoint read alive for someone who works in the desktop app,
    whose own credentials live in a separate store and never refresh the CLI's.
    We still never touch the token ourselves.

    Throttled: if Claude Code is signed out this would otherwise fail every run.
    """
    try:
        last = float(CLAUDE_CLI_ATTEMPT.read_text().strip())
    except (OSError, ValueError):
        last = 0.0
    if time.time() - last < CLAUDE_CLI_MIN_INTERVAL:
        return None

    binary = claude_binary()
    if not binary:
        log("claude: CLI not found, cannot refresh its token")
        return None

    try:
        CLAUDE_CLI_ATTEMPT.parent.mkdir(parents=True, exist_ok=True)
        CLAUDE_CLI_ATTEMPT.write_text(str(int(time.time())))
    except OSError:
        pass

    import subprocess

    try:
        result = subprocess.run(
            [str(binary), "-p", "/usage"],
            capture_output=True, text=True, timeout=90,
            # Run from our own directory so no real project picks up state.
            cwd=str(ROOT),
            env={**os.environ, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"},
        )
    except (OSError, subprocess.SubprocessError) as exc:
        log(f"claude: /usage could not run: {type(exc).__name__}")
        return None
    finally:
        forget_claude_oauth()
    if result.returncode != 0:
        log(f"claude: /usage exited {result.returncode}: {result.stderr.strip()[:200]}")
        return None
    return result.stdout


_USAGE_LABELS = {
    "Current session": ("5h", "5-hour session"),
    "Current week (all models)": ("7d", "Weekly"),
    "Current week (Opus)": ("7d-opus", "Weekly (Opus)"),
    "Current week (Sonnet)": ("7d-sonnet", "Weekly (Sonnet)"),
}
_USAGE_LINE = re.compile(
    r"^\s*(Current [^:]+):\s*(\d+(?:\.\d+)?)% used(?:\s*[·•-]\s*resets\s+(.+?))?\s*$"
)


def _parse_usage_reset(text: str | None) -> int | None:
    """Parse e.g. 'Sep 15 at 9am (Europe/London)'. Year is implied."""
    if not text:
        return None
    import datetime

    match = re.match(r"(.+?)\s*\(([^)]+)\)$", text.strip())
    when, zone = (match.group(1), match.group(2)) if match else (text.strip(), None)
    tz = None
    if zone:
        try:
            from zoneinfo import ZoneInfo

            tz = ZoneInfo(zone)
        except Exception:
            tz = None
    now = datetime.datetime.now(tz)
    for fmt in ("%b %d at %I:%M%p", "%b %d at %I%p"):
        try:
            parsed = datetime.datetime.strptime(when, fmt)
        except ValueError:
            continue
        candidate = parsed.replace(year=now.year, tzinfo=tz)
        # A December reading of a January reset belongs to next year.
        if now - candidate > datetime.timedelta(days=180):
            candidate = candidate.replace(year=now.year + 1)
        return int(candidate.timestamp())
    return None


def parse_claude_usage(text: str) -> dict | None:
    """Fallback reading from `/usage` text, used if the JSON read still fails."""
    windows = []
    for line in text.splitlines():
        match = _USAGE_LINE.match(line)
        if not match:
            continue
        key = match.group(1).strip()
        wid, label = _USAGE_LABELS.get(
            key, (re.sub(r"\W+", "-", key.lower()).strip("-"), key))
        w = window(wid, label, match.group(2), _parse_usage_reset(match.group(3)))
        if w:
            windows.append(w)
    if not windows:
        return None
    return {"windows": windows, "updated_at": int(time.time()),
            "plan": None, "detail": None}


def rolled_over(result: dict | None) -> bool:
    """
    True if any window in this reading has passed its reset time.

    Once a window rolls, the cached percentage describes a period that no
    longer exists - typically showing you as nearly out when the budget has in
    fact just been restored. Such a reading must never be served from cache.
    """
    if not result:
        return False
    now = time.time()
    return any((w.get("resets_at") or 0) and w["resets_at"] <= now
               for w in result.get("windows") or [])


def _is_fresh(result: dict | None) -> bool:
    return bool(result) and time.time() - (result.get("updated_at") or 0) <= STALE_AFTER


def collect_claude() -> dict | None:
    """
    Sources, best first:
      1. the JSON usage endpoint, using Claude Code's stored token
      2. if that token has expired, let Claude Code refresh it by running its
         own `/usage` command, then retry (1); the command's text output is
         kept as a fallback reading in case (1) still fails
      3. whichever is newer of the last good endpoint response and the
         statusLine hook cache - reported stale by build_state()
    """
    live = collect_claude_api()
    if _is_fresh(live):
        return live

    usage_text = None
    if claude_token() is None:
        usage_text = run_claude_usage_command()
        if usage_text is not None:
            live = collect_claude_api() or live
            if _is_fresh(live):
                return live

    if usage_text:
        parsed = parse_claude_usage(usage_text)
        if parsed:
            return parsed
        # A signed-out CLI prints a cost summary rather than plan usage, so
        # check that before claiming Anthropic changed the output format.
        if claude_cli_logged_in() is False:
            log("claude: Claude Code CLI is signed out - run: claude auth login")
        else:
            log("claude: /usage output not recognised, its format may have changed")

    candidates = [c for c in (live, collect_claude_hook()) if c]
    if not candidates:
        return None
    return max(candidates, key=lambda c: c.get("updated_at") or 0)


def collect_claude_hook() -> dict | None:
    data = read_json(RAW / "claude.json")
    if not data:
        return None

    limits = data.get("rate_limits") or {}
    five = limits.get("five_hour") or {}
    week = limits.get("seven_day") or {}

    windows = [
        window("5h", "5-hour session", five.get("used_percentage"), five.get("resets_at")),
        window("7d", "Weekly", week.get("used_percentage"), week.get("resets_at")),
    ]
    windows = [w for w in windows if w]
    if not windows:
        return None

    return {
        "windows": windows,
        "updated_at": int(data.get("captured_at") or 0),
        "plan": data.get("plan"),
        "detail": data.get("model"),
    }


# --------------------------------------------------------------------------
# source: codex  (parsed from CLI session rollout logs)
# --------------------------------------------------------------------------

CODEX_SESSIONS = HOME / ".codex/sessions"
# Codex reports windows by length in minutes rather than by name, and does not
# keep them in a fixed order: `primary` is the 5-hour window on some plans and
# the weekly one on others. Always key off the duration, never the position.
CODEX_WINDOW_NAMES = {300: ("5h", "5-hour session"), 10080: ("7d", "Weekly")}

CODEX_BINARIES = [
    HOME / ".codex/plugins/.plugin-appserver/codex",
    # ChatGPT.app bundles the CLI here since its Dec 2026 update, which also
    # emptied the old .plugin-appserver copy.
    Path("/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex"),
    Path("/usr/local/bin/codex"),
    Path("/opt/homebrew/bin/codex"),
]


def codex_binary() -> Path | None:
    for path in CODEX_BINARIES:
        if path.is_file() and os.access(path, os.X_OK):
            return path
    found = shutil.which("codex")
    return Path(found) if found else None


def _name_window(minutes) -> tuple[str, str]:
    if minutes in CODEX_WINDOW_NAMES:
        return CODEX_WINDOW_NAMES[minutes]
    if isinstance(minutes, (int, float)) and minutes:
        minutes = int(minutes)
        if minutes >= 1440:
            return (f"{minutes // 1440}d", f"{minutes // 1440}-day window")
        if minutes >= 60:
            return (f"{minutes // 60}h", f"{minutes // 60}-hour window")
        return (f"{minutes}m", f"{minutes}-minute window")
    return ("w", "Window")


def collect_codex_appserver() -> dict | None:
    """
    Ask the local Codex app-server for the account's current rate limits.

    This is the authoritative source: the numbers are account-wide, so they
    include usage from the desktop app, not just the CLI. It runs entirely
    against a local process - no credentials are read here and no model tokens
    are spent.
    """
    binary = codex_binary()
    if not binary:
        return None

    import queue
    import subprocess
    import threading

    try:
        proc = subprocess.Popen(
            [str(binary), "app-server"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            bufsize=1,
        )
    except OSError:
        return None

    lines: queue.Queue = queue.Queue()

    def pump():
        try:
            for line in proc.stdout:  # type: ignore[union-attr]
                lines.put(line)
        except (ValueError, OSError):
            pass
        lines.put(None)

    threading.Thread(target=pump, daemon=True).start()

    def send(payload: dict) -> None:
        proc.stdin.write(json.dumps(payload) + "\n")  # type: ignore[union-attr]
        proc.stdin.flush()  # type: ignore[union-attr]

    result = None
    try:
        send({"jsonrpc": "2.0", "id": 1, "method": "initialize",
              "params": {"clientInfo": {"name": "aiusage", "title": "AI Usage",
                                        "version": "1.0"}}})
        send({"jsonrpc": "2.0", "method": "initialized", "params": {}})
        send({"jsonrpc": "2.0", "id": 2, "method": "account/rateLimits/read",
              "params": {}})

        deadline = time.time() + 20
        while time.time() < deadline:
            try:
                line = lines.get(timeout=max(0.1, deadline - time.time()))
            except queue.Empty:
                break
            if line is None:
                break
            try:
                message = json.loads(line)
            except json.JSONDecodeError:
                continue
            # The server interleaves notifications; wait for our response id.
            if message.get("id") == 2:
                result = message.get("result")
                break
    except (OSError, BrokenPipeError, ValueError):
        result = None
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except Exception:
            proc.kill()

    limits = (result or {}).get("rateLimits")
    if not limits:
        return None

    windows = []
    for slot in (limits.get("primary"), limits.get("secondary")):
        if not slot:
            continue
        wid, label = _name_window(slot.get("windowDurationMins"))
        w = window(wid, label, slot.get("usedPercent"), slot.get("resetsAt"))
        if w:
            windows.append(w)
    if not windows:
        return None

    windows.sort(key=lambda w: 0 if w["id"] == "5h" else 1)

    detail = None
    if limits.get("rateLimitReachedType"):
        detail = "limit reached"
    credits = limits.get("credits") or {}
    if credits.get("unlimited"):
        detail = "unlimited credits"
    elif credits.get("hasCredits"):
        detail = f"credits: {credits.get('balance')}"

    return {
        "windows": windows,
        "updated_at": int(time.time()),
        "plan": limits.get("planType"),
        "detail": detail,
    }


def _codex_window(slot: dict | None, fallback_id: str, fallback_label: str) -> dict | None:
    if not slot:
        return None
    minutes = slot.get("window_minutes")
    wid, label = CODEX_WINDOW_NAMES.get(minutes, (fallback_id, fallback_label))
    if minutes and minutes not in CODEX_WINDOW_NAMES:
        # Unknown window length - describe it rather than mislabel it.
        label = f"{minutes // 60}h window" if minutes >= 60 else f"{minutes}m window"
    return window(wid, label, slot.get("used_percent"), slot.get("resets_at"))


def collect_codex() -> dict | None:
    # Prefer the live app-server read; fall back to the legacy CLI rollout logs
    # only when it is unavailable (older Codex, or app not installed).
    live = collect_codex_appserver()
    if live:
        return live
    return collect_codex_rollouts()


def collect_codex_rollouts() -> dict | None:
    if not CODEX_SESSIONS.is_dir():
        return None

    files = sorted(
        CODEX_SESSIONS.rglob("rollout-*.jsonl"),
        key=lambda p: p.stat().st_mtime if p.exists() else 0,
        reverse=True,
    )
    if not files:
        return None

    # Newest rate_limits event wins. Only the most recent handful of session
    # files can plausibly hold it, so we stop as soon as we find one.
    for path in files[:12]:
        best = None
        try:
            lines = path.read_text(errors="ignore").splitlines()
        except OSError:
            continue
        for line in reversed(lines):
            if '"rate_limits"' not in line:
                continue
            try:
                event = json.loads(line)
            except json.JSONDecodeError:
                continue
            limits = (event.get("payload") or {}).get("rate_limits")
            if limits:
                best = (event, limits)
                break
        if not best:
            continue

        event, limits = best
        windows = [
            _codex_window(limits.get("primary"), "5h", "5-hour session"),
            _codex_window(limits.get("secondary"), "7d", "Weekly"),
        ]
        windows = [w for w in windows if w]
        if not windows:
            continue

        return {
            "windows": windows,
            "updated_at": _parse_ts(event.get("timestamp")) or int(path.stat().st_mtime),
            "plan": limits.get("plan_type"),
            "detail": None,
        }
    return None


def _parse_ts(value: str | None) -> int | None:
    """Codex timestamps are ISO-8601 with a trailing Z."""
    if not value:
        return None
    try:
        import datetime

        return int(
            datetime.datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()
        )
    except (ValueError, TypeError):
        return None


# --------------------------------------------------------------------------
# source: manual  (drop-in JSON for providers with no local telemetry)
# --------------------------------------------------------------------------


def collect_manual(provider_id: str) -> dict | None:
    """
    Reads ~/.aiusage/manual/<id>.json, e.g.

        {
          "updated_at": 1786860000,
          "plan": "<plan name>",
          "windows": [
            {"id": "5h", "label": "2-hour window", "used_percent": 40,
             "resets_at": 1786870000}
          ]
        }
    """
    data = read_json(MANUAL / f"{provider_id}.json")
    if not data:
        return None

    windows = []
    for raw in data.get("windows") or []:
        w = window(
            str(raw.get("id") or "w"),
            str(raw.get("label") or "Window"),
            raw.get("used_percent"),
            raw.get("resets_at"),
        )
        if w:
            windows.append(w)
    if not windows:
        return None

    return {
        "windows": windows,
        "updated_at": int(data.get("updated_at") or MANUAL.joinpath(f"{provider_id}.json").stat().st_mtime),
        "plan": data.get("plan"),
        "detail": data.get("detail"),
    }


# --------------------------------------------------------------------------
# source: grok  (xAI billing endpoint, the same one the TUI's /usage reads)
# --------------------------------------------------------------------------

GROK_BILLING_URL = "https://cli-chat-proxy.grok.com/v1/billing?format=credits"
GROK_AUTH = Path(os.environ.get("GROK_AUTH_PATH") or (HOME / ".grok/auth.json"))
GROK_BIN = HOME / ".grok/bin/grok"
GROK_CACHE = RAW / "grok_api.json"
GROK_MIN_INTERVAL = 120  # seconds, same throttle rationale as Claude

GROK_PERIODS = {
    "USAGE_PERIOD_TYPE_WEEKLY": ("7d", "Weekly"),
    "USAGE_PERIOD_TYPE_MONTHLY": ("30d", "Monthly"),
    "USAGE_PERIOD_TYPE_DAILY": ("1d", "Daily"),
}


def grok_auth() -> dict | None:
    """
    The first usable identity in ~/.grok/auth.json, read-only:
    {"key", "expires_at" (epoch or None), "refreshable"}.

    The file holds one entry per identity provider, keyed like
    "https://auth.x.ai::<uuid>"; the bearer is that entry's `key`. We never
    refresh or rewrite it - `grok` itself does that when it runs.
    """
    data = read_json(GROK_AUTH)
    if not isinstance(data, dict):
        return None
    for entry in data.values():
        if not isinstance(entry, dict) or not entry.get("key"):
            continue
        expires = entry.get("expires_at")
        epoch = _iso_to_epoch(expires.replace("Z", "+00:00")) if isinstance(expires, str) else None
        return {"key": entry["key"], "expires_at": epoch,
                "refreshable": bool(entry.get("refresh_token"))}
    return None


def grok_token() -> str | None:
    """The bearer, only while it is still valid."""
    auth = grok_auth()
    if not auth:
        return None
    if auth["expires_at"] and auth["expires_at"] <= time.time() + 30:
        return None  # expired; run_keepalive() has grok refresh it
    return auth["key"]


def grok_client_version() -> str:
    data = read_json(HOME / ".grok/version.json") or {}
    return str(data.get("version") or "1.0.70")


def collect_grok() -> dict | None:
    cached = read_json(GROK_CACHE)
    if (cached and not rolled_over(cached.get("result"))
            and time.time() - (cached.get("fetched_at") or 0) < GROK_MIN_INTERVAL):
        return cached.get("result")

    fresh = _fetch_grok()
    if fresh:
        try:
            write_atomic(GROK_CACHE, json.dumps(
                {"fetched_at": int(time.time()), "result": fresh}, indent=2) + "\n")
        except OSError:
            pass
        return fresh
    if cached and cached.get("result"):
        return cached["result"]
    # Last resort: a hand-set reading, if one exists.
    return collect_manual("grok")


def _fetch_grok() -> dict | None:
    token = grok_token()
    if not token:
        if not GROK_AUTH.exists():
            log("grok: signed out (no ~/.grok/auth.json) - run: grok login")
        else:
            log("grok: stored token unusable - run: grok login")
        return None

    import urllib.error
    import urllib.request

    request = urllib.request.Request(GROK_BILLING_URL, headers={
        "Authorization": f"Bearer {token}",
        "x-grok-client-mode": "shell",
        "x-grok-client-version": grok_client_version(),
        "Accept": "application/json",
    })
    try:
        with urllib.request.urlopen(request, timeout=15,
                                    context=ssl_context()) as response:
            data = json.loads(response.read().decode())
    except urllib.error.HTTPError as exc:
        log(f"grok: billing endpoint returned HTTP {exc.code}"
            + (" - run: grok login" if exc.code in (401, 403) else ""))
        return None
    except (urllib.error.URLError, TimeoutError, ValueError, OSError) as exc:
        log(f"grok: billing endpoint unreachable: {type(exc).__name__}")
        return None

    if not isinstance(data, dict):
        return None
    config = data.get("config") or {}
    percent = config.get("creditUsagePercent")
    if percent is None:
        # The API is protobuf-JSON, which omits zero values: right after the
        # weekly reset (nothing used yet) the field is simply absent. Only a
        # response with no period at all means the format really changed.
        if not config.get("currentPeriod"):
            log("grok: billing response has no creditUsagePercent")
            return None
        percent = 0

    period = config.get("currentPeriod") or {}
    wid, label = GROK_PERIODS.get(period.get("type"), ("period", "Current period"))
    resets_at = _iso_to_epoch(period.get("end") or config.get("billingPeriodEnd"))

    w = window(wid, label, percent, resets_at)
    if not w:
        return None

    detail = None
    on_demand_used = (config.get("onDemandUsed") or {}).get("val")
    if on_demand_used:
        detail = f"on-demand used: {on_demand_used}"

    # subscriptionTier is not in this response - the TUI gets it from its own
    # auth check - so fall back to the product name, which is.
    plan = data.get("subscriptionTier")
    if not plan:
        products = config.get("productUsage") or []
        if products and isinstance(products[0], dict):
            plan = products[0].get("product")

    return {
        "windows": [w],
        "updated_at": int(time.time()),
        "plan": plan,
        "detail": detail,
    }


COLLECTORS = {
    "claude": lambda p: collect_claude(),
    "codex": lambda p: collect_codex(),
    "grok": lambda p: collect_grok(),
    "manual": lambda p: collect_manual(p["id"]),
}


# --------------------------------------------------------------------------
# assembly
# --------------------------------------------------------------------------


# --------------------------------------------------------------------------
# keepalive
# --------------------------------------------------------------------------
#
# Why this exists. Codex never goes stale because ChatGPT.app runs constantly
# and keeps refreshing its token. Claude and Grok only refresh when their own
# CLI runs, and their refresh tokens expire (Claude's in about four days). Go
# a few days without running them and the credential dies for good - Grok
# actually deletes auth.json when it cannot refresh - and the widget silently
# serves days-old numbers until someone signs in again.
#
# So: run each vendor's cheapest command on a timer, while the credential is
# still valid, purely so the vendor refreshes its own token. We never write
# their credential stores ourselves.

KEEPALIVE_INTERVAL = 12 * 60 * 60
KEEPALIVE_DIR = RAW / "keepalive"
# Refresh this long before an access token expires. The old fixed 12-hour
# nudge was longer than Grok's ~9-hour token life, so Grok lapsed between
# nudges and then sat "signed out" for days with a perfectly good refresh
# token on disk.
REFRESH_LEAD = 2 * 60 * 60
# Never retry a refresh more often than this, so a dead credential cannot make
# every 5-minute run spawn the vendor CLI.
REFRESH_RETRY = 15 * 60
# Warn while re-authenticating is still cheap, rather than after the fact.
AUTH_WARN_WITHIN = 24 * 60 * 60


def _since_keepalive(name: str) -> float:
    try:
        return time.time() - float((KEEPALIVE_DIR / name).read_text().strip())
    except (OSError, ValueError):
        return float("inf")


def _keepalive_due(name: str, expires_at: float | None = None) -> bool:
    """Due on the fixed interval, or as soon as the token is near expiry."""
    since = _since_keepalive(name)
    if since >= KEEPALIVE_INTERVAL:
        return True
    near_expiry = expires_at is not None and expires_at - time.time() < REFRESH_LEAD
    return near_expiry and since >= REFRESH_RETRY


def _mark_keepalive(name: str) -> None:
    try:
        KEEPALIVE_DIR.mkdir(parents=True, exist_ok=True)
        (KEEPALIVE_DIR / name).write_text(str(int(time.time())))
    except OSError:
        pass


def _run_quiet(args: list[str], timeout: int = 90) -> bool:
    import subprocess

    try:
        result = subprocess.run(args, capture_output=True, text=True, timeout=timeout,
                                cwd=str(ROOT),
                                env={**os.environ,
                                     "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"})
        return result.returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def run_keepalive() -> None:
    """Nudge each vendor CLI so it rotates its own token before it expires."""
    # Claude: `/usage` is a local command - no model call, no quota.
    binary = claude_binary()
    expires = claude_access_expiry()
    if binary and expires and _keepalive_due("claude", expires):
        _mark_keepalive("claude")
        _run_quiet([str(binary), "-p", "/usage"])
        forget_claude_oauth()

    # Grok: an expired access token with a refresh token still on disk is
    # recoverable - `grok models` refreshes it silently (verified 2026-12-03).
    # Back the file up first anyway: if the refresh token itself has died,
    # grok deletes auth.json, and the copy is the only trace of what was there.
    # Grok only renews a pass that has actually expired (a nudge two hours
    # early did nothing on 2026-12-05), so aim just past expiry.
    auth = grok_auth()
    grok_due_at = auth["expires_at"] + 60 + REFRESH_LEAD if auth and auth["expires_at"] else None
    if GROK_BIN.exists() and auth and auth["refreshable"] \
            and _keepalive_due("grok", grok_due_at):
        _mark_keepalive("grok")
        _backup_private(GROK_AUTH, "grok-auth.json.bak")
        ok = _run_quiet([str(GROK_BIN), "models"])
        if not grok_token():
            log(f"grok: token refresh failed (exit ok={ok}) - sign-in needed")


def _backup_private(source: Path, name: str) -> None:
    """Owner-only copy under ~/.aiusage/raw/backup. Never logged or mirrored."""
    try:
        folder = RAW / "backup"
        folder.mkdir(parents=True, exist_ok=True)
        os.chmod(folder, 0o700)
        target = folder / name
        shutil.copy2(source, target)
        os.chmod(target, 0o600)
    except OSError:
        pass


def claude_access_expiry() -> float | None:
    """Epoch seconds when Claude Code's access token expires, if readable."""
    oauth = claude_oauth()
    value = oauth.get("expiresAt") if oauth else None
    return value / 1000 if isinstance(value, (int, float)) else None


def claude_refresh_deadline() -> int | None:
    """Epoch seconds when Claude's refresh token dies, if that is knowable."""
    value = (claude_oauth() or {}).get("refreshTokenExpiresAt")
    return int(value / 1000) if isinstance(value, (int, float)) else None


# Command the user runs to sign back in. Shipped with the snapshot so the UI
# never hardcodes a vendor's CLI, and so adding a provider needs no UI change.
AUTH_COMMANDS = {
    "claude": "claude auth login",
    # --oauth: plain `grok login` defaults to a device code printed in the
    # terminal, which never opens the browser - so nothing appeared to approve.
    "grok": "grok login --oauth",
}


def auth_state(provider_id: str) -> tuple[bool, str | None]:
    """(needs_sign_in, message) so the UI can say why, not just dim a number."""
    if provider_id == "claude":
        if claude_token():
            deadline = claude_refresh_deadline()
            if deadline and deadline - time.time() < AUTH_WARN_WITHIN:
                return False, "sign-in expires soon - run: claude auth login"
            return False, None
        if claude_cli_logged_in() is False:
            return True, "signed out - run: claude auth login"
        return False, None

    if provider_id == "grok":
        # An expired access token with a refresh token is NOT signed out:
        # run_keepalive() renews it. Calling it signed out made the app run
        # `grok login`, whose first step deletes the still-renewable session.
        auth = grok_auth()
        if auth and (grok_token() or auth["refreshable"]):
            return False, None
        return True, "signed out - run: grok login --oauth"

    return False, None


# --------------------------------------------------------------------------
# history and burn rate
# --------------------------------------------------------------------------

HISTORY = ROOT / "history.jsonl"
HISTORY_KEEP_DAYS = 30
# Ignore samples older than this when estimating a rate; usage patterns from
# days ago say little about whether you are burning the budget right now.
BURN_WINDOW = 6 * 60 * 60
MIN_BURN_SAMPLES = 3


def record_history(providers: list[dict]) -> None:
    now = int(time.time())
    rows = []
    for entry in providers:
        if entry.get("status") not in ("ok", "stale"):
            continue
        for w in entry.get("windows") or []:
            rows.append({"ts": now, "provider": entry["id"],
                         "window": w["id"], "used": w["used_percent"]})
    if not rows:
        return
    try:
        HISTORY.parent.mkdir(parents=True, exist_ok=True)
        with HISTORY.open("a") as handle:
            for row in rows:
                handle.write(json.dumps(row) + "\n")
    except OSError as exc:
        log(f"history: could not append: {type(exc).__name__}")
        return
    _trim_history()


def _trim_history() -> None:
    """Rewrite the log without samples older than HISTORY_KEEP_DAYS."""
    try:
        if HISTORY.stat().st_size < 2_000_000:
            return
        cutoff = time.time() - HISTORY_KEEP_DAYS * 86400
        kept = [line for line in HISTORY.read_text(errors="ignore").splitlines()
                if line.strip() and _row_ts(line) >= cutoff]
        write_atomic(HISTORY, "\n".join(kept) + "\n")
    except (OSError, ValueError):
        pass


def _row_ts(line: str) -> float:
    try:
        return float(json.loads(line).get("ts") or 0)
    except (json.JSONDecodeError, TypeError, ValueError):
        return 0.0


def load_history(span: int = BURN_WINDOW) -> list[dict]:
    try:
        cutoff = time.time() - span
        rows = []
        for line in HISTORY.read_text(errors="ignore").splitlines():
            if not line.strip():
                continue
            try:
                row = json.loads(line)
            except json.JSONDecodeError:
                continue
            if (row.get("ts") or 0) >= cutoff:
                rows.append(row)
        return rows
    except OSError:
        return []


def burn_rate(rows: list[dict], provider_id: str, window_id: str) -> float | None:
    """Percentage points of budget consumed per hour, or None if unknowable."""
    samples = sorted(
        ((r["ts"], r["used"]) for r in rows
         if r.get("provider") == provider_id and r.get("window") == window_id
         and isinstance(r.get("used"), (int, float))),
        key=lambda s: s[0])
    if len(samples) < MIN_BURN_SAMPLES:
        return None

    # A window reset mid-sample makes usage fall; measure only from the last
    # reset onwards, or the rate comes out negative and meaningless.
    start = 0
    for i in range(1, len(samples)):
        if samples[i][1] < samples[i - 1][1] - 1:
            start = i
    samples = samples[start:]
    if len(samples) < MIN_BURN_SAMPLES:
        return None

    hours = (samples[-1][0] - samples[0][0]) / 3600
    if hours < 0.25:
        return None
    delta = samples[-1][1] - samples[0][1]
    if delta <= 0:
        return 0.0
    return delta / hours


TREND_SPAN = 24 * 60 * 60
TREND_POINTS = 48


def trend(rows: list[dict], provider_id: str, window_id: str) -> list[list[float]]:
    """
    Up to TREND_POINTS [epoch, used] pairs over the last day, for the panel's
    sparkline. Bucketed so the payload stays small however often we sample.
    """
    now = time.time()
    bucket = TREND_SPAN / TREND_POINTS
    latest: dict[int, tuple[float, float]] = {}
    for r in rows:
        if r.get("provider") != provider_id or r.get("window") != window_id:
            continue
        ts, used = r.get("ts"), r.get("used")
        if not isinstance(ts, (int, float)) or not isinstance(used, (int, float)):
            continue
        slot = int((now - ts) // bucket)
        if 0 <= slot < TREND_POINTS and (slot not in latest or ts > latest[slot][0]):
            latest[slot] = (ts, used)
    return [[int(ts), round(used, 1)] for ts, used in sorted(latest.values())]


def build_state() -> dict:
    now = int(time.time())
    day = load_history(TREND_SPAN)
    history = [r for r in day if (r.get("ts") or 0) >= now - BURN_WINDOW]
    out = []

    for cfg in load_providers():
        if not cfg.get("enabled", True):
            continue
        collector = COLLECTORS.get(cfg.get("source", "manual"))
        result = collector(cfg) if collector else None

        entry = {
            "id": cfg.get("id", "unknown"),
            "needs_auth": False,
            "message": None,
            "auth_command": None,
            "name": cfg.get("name", cfg.get("id", "Unknown")),
            "accent": cfg.get("accent", "#7C8CF8"),
            "windows": [],
            "updated_at": None,
            "plan": None,
            "detail": None,
            "status": "nodata",
        }

        if result:
            entry.update(result)
            age = now - (entry["updated_at"] or 0)
            entry["status"] = "stale" if age > STALE_AFTER else "ok"

        needs_auth, message = auth_state(entry["id"])
        entry["needs_auth"] = needs_auth
        entry["message"] = message
        entry["auth_command"] = AUTH_COMMANDS.get(entry["id"]) if needs_auth else None
        # A number nobody can refresh is not data; say so instead of dimming it.
        if needs_auth:
            entry["status"] = "needs_auth"

        # Headline number is the most-constrained window: the one closest to
        # running out is the one that will actually stop you.
        if entry["windows"]:
            entry["headline_percent"] = max(w["used_percent"] for w in entry["windows"])
        else:
            entry["headline_percent"] = None

        # Burn rate for the window that is actually constraining you.
        entry["burn_per_hour"] = None
        entry["exhausted_at"] = None
        entry["trend"] = []
        if entry["windows"]:
            # Chart the same window the UI leads with: the 5-hour session
            # when there is one, else the tightest.
            shown = next((w for w in entry["windows"] if w["id"] == "5h"),
                         max(entry["windows"], key=lambda w: w["used_percent"]))
            entry["trend_window"] = shown["id"]
            entry["trend"] = trend(day, entry["id"], shown["id"])
        if entry["windows"] and entry["status"] == "ok":
            tightest = max(entry["windows"], key=lambda w: w["used_percent"])
            rate = burn_rate(history, entry["id"], tightest["id"])
            entry["burn_per_hour"] = rate
            remaining = 100 - tightest["used_percent"]
            if rate and rate > 0 and remaining > 0:
                predicted = now + int(remaining / rate * 3600)
                # Only worth saying if it would run out before it resets.
                reset = tightest.get("resets_at")
                if not reset or predicted < reset:
                    entry["exhausted_at"] = predicted

        out.append(entry)

    record_history(out)
    return {
        "generated_at": now,
        "stale_after": STALE_AFTER,
        # The UI uses this to tell "nothing changed" apart from "the collector
        # stopped running", which otherwise look identical: both freeze.
        "interval_seconds": COLLECT_INTERVAL,
        "providers": out,
    }


def write_atomic(path: Path, payload: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(payload)
    tmp.replace(path)


def main() -> int:
    # The LaunchAgent, the menu bar app's refresh and a manual run can overlap.
    # Two runs would both spawn vendor CLIs and race on the same files, so the
    # second simply stands down: the first is already writing fresh state.
    import fcntl

    ROOT.mkdir(parents=True, exist_ok=True)
    lock = open(ROOT / "collector.lock", "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        # Wait for the running one rather than return early, so a caller that
        # reloads state.json when we exit sees that run's result.
        fcntl.flock(lock, fcntl.LOCK_EX)
        return 0
    return collect_once()


def collect_once() -> int:
    run_keepalive()
    state = build_state()
    payload = json.dumps(state, indent=2) + "\n"

    write_atomic(STATE, payload)

    # Mirror to iCloud for the iPhone widget. Never fatal - the Mac UI must
    # keep working even if iCloud is unavailable or Scriptable isn't installed.
    try:
        write_atomic(ICLOUD / "state.json", payload)
    except OSError as exc:
        print(f"warning: iCloud mirror failed: {exc}", file=sys.stderr)

    if SCRIPTABLE.is_dir():
        try:
            write_atomic(SCRIPTABLE / "aiusage-state.json", payload)
        except OSError as exc:
            print(f"warning: Scriptable mirror failed: {exc}", file=sys.stderr)

    for container, name in ((WIDGET_CONTAINER, "widget"), (HOST_CONTAINER, "host")):
        if container.parent.is_dir():
            try:
                write_atomic(container / "state.json", payload)
            except OSError as exc:
                print(f"warning: {name} mirror failed: {exc}", file=sys.stderr)

    if "--print" in sys.argv:
        print(payload, end="")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
