#!/usr/bin/env python3
"""App-time tracker and curfew controller for the taotan.apptime shell plugin.

Commands:
  track                 Poll the focused window and accumulate seconds per app.
  report day|week|all   Print a JSON usage report (today, ISO week, or all time).
  curfew-status         Print a JSON snapshot of the curfew state.
  curfew-check          Print "lock" when the session should be locked.
  set-password          Interactively set the parent override password hash.
  verify-password       Check a password read from stdin, with no side effects.
  set-password-stdin    First-time password setup from the UI (NEW/REPEAT lines).
  change-password-stdin Change password from the UI (CURRENT/NEW/REPEAT lines).
  parent-unlock [PASS]  Allow use until morning. With no PASS, read it from stdin.
  set-curfew START END  Verify the parent password on stdin, then set both hours.
  config [--start N] [--end N]  Show hours, or change them after password prompt.

All state lives in ~/.local/state/taotan.apptime/ and never leaves the machine.
"""

from __future__ import annotations

import datetime as dt
import hashlib
import hmac
import json
import os
import re
import secrets
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HOME = Path(os.environ.get("HOME") or os.path.expanduser("~"))
STATE_DIR = HOME / ".local" / "state" / "taotan.apptime"
USAGE_FILE = STATE_DIR / "usage.json"
CONFIG_FILE = STATE_DIR / "config.json"
CURFEW_FILE = STATE_DIR / "curfew.json"

DEFAULT_CONFIG = {
    "startHour": 22,
    "endHour": 7,
    "salt": "",
    "parentHash": "",
}
DEFAULT_CURFEW = {
    "overrideUntil": 0,
    "lastLockAt": 0,
    "graceUntil": 0,
}

IGNORED_CLASSES = {
    "",
    "quickshell",
    "quickshell-overlay",
    "hyprlock",
    "hypridle",
    "org.omarchy.screensaver",
    "org.omarchy.lock",
    "omarchy-shell",
    "rofi",
    "waybar",
}

FRIENDLY_NAMES = {
    "chromium": "Chromium",
    "chrome": "Chrome",
    "firefox": "Firefox",
    "foot": "Terminal",
    "alacritty": "Terminal",
    "kitty": "Terminal",
    "ghostty": "Terminal",
    "code": "VS Code",
    "org.kde.kate": "Kate",
    "nautilus": "Files",
    "org.gnome.nautilus": "Files",
    "thunar": "Files",
    "org.omarchy.agent": "Agent",
    "opencode": "OpenCode",
    "obsidian": "Obsidian",
    "spotify": "Spotify",
    "discord": "Discord",
    "telegram-desktop": "Telegram",
    "org.telegram.desktop": "Telegram",
}

_control_chars = re.compile(r"[\x00-\x1f\x7f<>&\"']")
_stop = False


# --------------------------------------------------------------------------
# Small, atomic JSON helpers. Every read tolerates a missing or broken file.
# --------------------------------------------------------------------------
def load_json(path: Path, default: dict) -> dict:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        if isinstance(data, dict):
            return data
    except (OSError, ValueError):
        pass
    return dict(default)


def save_json(path: Path, data: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=path.name + ".", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(data, handle, ensure_ascii=False, separators=(",", ":"))
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def read_config() -> dict:
    config = dict(DEFAULT_CONFIG)
    config.update(load_json(CONFIG_FILE, {}))
    for key in ("startHour", "endHour"):
        try:
            value = int(config.get(key, DEFAULT_CONFIG[key]))
        except (TypeError, ValueError):
            value = DEFAULT_CONFIG[key]
        config[key] = max(0, min(23, value))
    return config


def read_curfew() -> dict:
    state = dict(DEFAULT_CURFEW)
    state.update(load_json(CURFEW_FILE, {}))
    for key in DEFAULT_CURFEW:
        try:
            state[key] = int(state.get(key, 0) or 0)
        except (TypeError, ValueError):
            state[key] = 0
    return state


def write_curfew(state: dict) -> None:
    save_json(CURFEW_FILE, state)


def clean_name(raw: str) -> str:
    """Window classes are untrusted input: keep them short and markup-free."""
    name = _control_chars.sub("", str(raw or ""))[:60].strip()
    return name or "unknown"


def friendly_name(app_id: str) -> str:
    key = app_id.lower()
    if key in FRIENDLY_NAMES:
        return FRIENDLY_NAMES[key]
    tail = key.split(".")[-1] if "." in key else key
    tail = re.sub(r"[-_]+", " ", tail).strip()
    return clean_name(tail.title() or app_id)


def day_key(now: dt.datetime | None = None) -> str:
    return (now or dt.datetime.now()).strftime("%Y-%m-%d")


def in_curfew(now: dt.datetime, config: dict) -> bool:
    hour = now.hour
    start = int(config["startHour"])
    end = int(config["endHour"])
    if start == end:
        return False
    if start < end:
        return start <= hour < end
    return hour >= start or hour < end


def next_morning(now: dt.datetime, config: dict) -> dt.datetime:
    end = int(config["endHour"])
    candidate = now.replace(hour=end, minute=0, second=0, microsecond=0)
    if candidate <= now:
        candidate += dt.timedelta(days=1)
    return candidate


def session_locked() -> bool:
    try:
        result = subprocess.run(
            ["omarchy-shell", "lock", "isLocked"],
            capture_output=True,
            text=True,
            timeout=1.5,
        )
        return result.stdout.strip().lower() == "true"
    except (OSError, subprocess.SubprocessError):
        return False


# --------------------------------------------------------------------------
# Usage tracking
# --------------------------------------------------------------------------
def active_app() -> str:
    try:
        result = subprocess.run(
            ["hyprctl", "activewindow", "-j"],
            capture_output=True,
            text=True,
            timeout=1.0,
        )
        if result.returncode != 0:
            return ""
        info = json.loads(result.stdout)
        if not isinstance(info, dict) or not info.get("mapped", True):
            return ""
        raw = info.get("class") or info.get("initialClass") or ""
        app_id = clean_name(raw)
        # clean_name() maps an empty/stale class to "unknown"; that is not an
        # app and must not be given any seconds (desktop, overview, etc.).
        if not raw.strip() or app_id == "unknown" or app_id.lower() in IGNORED_CLASSES:
            return ""
        return app_id
    except (OSError, ValueError, subprocess.SubprocessError):
        return ""


def prune(data: dict, today: dt.date) -> None:
    days = data.get("days")
    if not isinstance(days, dict):
        data["days"] = {}
        return
    cutoff = (today - dt.timedelta(days=60)).isoformat()
    for key in list(days):
        if key < cutoff:
            del days[key]


def track() -> int:
    data = load_json(USAGE_FILE, {"days": {}})
    if not isinstance(data.get("days"), dict):
        data["days"] = {}
    save_json(USAGE_FILE, data)

    last_tick = time.monotonic()
    last_save = last_tick
    ticks = 0
    locked = False

    def handle_stop(_signum, _frame):
        global _stop
        _stop = True

    signal.signal(signal.SIGTERM, handle_stop)
    signal.signal(signal.SIGINT, handle_stop)

    try:
        while not _stop:
            time.sleep(1.0)
            now_mono = time.monotonic()
            delta = min(max(now_mono - last_tick, 0.0), 5.0)
            last_tick = now_mono
            ticks += 1

            # A locked session has no usable app time, even if Hyprland still
            # reports the previously focused window as active.
            if ticks % 5 == 0:
                locked = session_locked()
            if locked or delta <= 0:
                continue

            app = active_app()
            if not app:
                continue

            now = dt.datetime.now()
            days = data["days"]
            bucket = days.setdefault(day_key(now), {})
            if not isinstance(bucket, dict):
                bucket = {}
                days[day_key(now)] = bucket
            bucket[app] = float(bucket.get(app, 0.0) or 0.0) + delta

            if ticks % 10 == 0:
                prune(data, now.date())
                save_json(USAGE_FILE, data)
                last_save = time.monotonic()
    finally:
        prune(data, dt.datetime.now().date())
        save_json(USAGE_FILE, data)
    return 0


def collect_days(scope: str) -> dict[str, dict[str, float]]:
    data = load_json(USAGE_FILE, {"days": {}})
    days = data.get("days")
    if not isinstance(days, dict):
        return {}

    today = dt.datetime.now().date()
    if scope == "day":
        keys = [today.isoformat()]
    elif scope == "week":
        monday = today - dt.timedelta(days=today.weekday())
        keys = [(monday + dt.timedelta(days=i)).isoformat() for i in range(7)]
    else:
        keys = list(days)

    out: dict[str, dict[str, float]] = {}
    for key in keys:
        bucket = days.get(key)
        if not isinstance(bucket, dict):
            continue
        for app, seconds in bucket.items():
            try:
                value = max(0.0, float(seconds))
            except (TypeError, ValueError):
                continue
            if value <= 0:
                continue
            name = clean_name(app)
            out[name] = out.get(name, 0.0) + value
    return out


def report(scope: str) -> int:
    if scope not in ("day", "week", "all"):
        print("usage: app_time.py report day|week|all", file=sys.stderr)
        return 2

    totals = collect_days(scope)
    apps = [
        {"id": app, "name": friendly_name(app), "seconds": round(seconds)}
        for app, seconds in totals.items()
    ]
    apps.sort(key=lambda item: (-item["seconds"], item["name"]))
    apps = apps[:20]
    total = sum(item["seconds"] for item in apps)

    print(json.dumps({
        "scope": scope,
        "totalSeconds": total,
        "appCount": len(apps),
        "apps": apps,
        "topApp": apps[0]["name"] if apps else "",
    }, ensure_ascii=False, separators=(",", ":")))
    return 0


# --------------------------------------------------------------------------
# Curfew
# --------------------------------------------------------------------------
def curfew_status() -> dict:
    now = dt.datetime.now()
    config = read_config()
    state = read_curfew()
    override = state["overrideUntil"] > time.time()
    locked = session_locked()
    return {
        "active": in_curfew(now, config),
        "locked": locked,
        "override": override,
        "overrideUntil": state["overrideUntil"] if override else 0,
        "startHour": config["startHour"],
        "endHour": config["endHour"],
        "passwordConfigured": bool(config.get("parentHash")),
        "now": int(time.time()),
    }


def status_command() -> int:
    print(json.dumps(curfew_status(), ensure_ascii=False, separators=(",", ":")))
    return 0


def check_command() -> int:
    """Return a single word the QML service acts on."""
    now = dt.datetime.now()
    config = read_config()
    state = read_curfew()
    stamp = time.time()

    if not in_curfew(now, config):
        if state["lastLockAt"] or state["graceUntil"] or state["overrideUntil"]:
            state.update({"lastLockAt": 0, "graceUntil": 0, "overrideUntil": 0})
            write_curfew(state)
        print("ok")
        return 0

    if state["overrideUntil"] > stamp:
        if state["lastLockAt"] or state["graceUntil"]:
            state["lastLockAt"] = 0
            state["graceUntil"] = 0
            write_curfew(state)
        print("ok")
        return 0

    if session_locked():
        if not state["lastLockAt"]:
            state["lastLockAt"] = int(stamp)
            state["graceUntil"] = 0
            write_curfew(state)
        print("ok")
        return 0

    # First check inside the curfew locks right away. Once the screen has been
    # unlocked, give the parent a minute to open the panel and enter the code.
    if not state["lastLockAt"]:
        state["lastLockAt"] = int(stamp)
        state["graceUntil"] = 0
        write_curfew(state)
        print("lock")
        return 0

    if not state["graceUntil"]:
        state["graceUntil"] = int(stamp) + 60
        write_curfew(state)
        print("ok")
        return 0

    if stamp < state["graceUntil"]:
        print("ok")
        return 0

    print("lock")
    return 0


def password_hash(password: str, salt: bytes) -> str:
    return hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), salt, 200_000).hex()


def store_password(config: dict, password: str) -> None:
    config["salt"] = secrets.token_hex(16)
    config["parentHash"] = password_hash(password, bytes.fromhex(config["salt"]))
    save_json(CONFIG_FILE, config)
    os.chmod(CONFIG_FILE, 0o600)


def set_password() -> int:
    import getpass

    first = getpass.getpass("Parent password: ")
    second = getpass.getpass("Repeat password: ")
    if not first:
        print("Password must not be empty.", file=sys.stderr)
        return 1
    if first != second:
        print("Passwords do not match.", file=sys.stderr)
        return 1

    store_password(read_config(), first)
    print("Parent password saved.")
    return 0


def verify_password_stdin() -> int:
    """Gate used by the UI before it opens an editor. No state is written."""
    password = sys.stdin.readline().rstrip("\r\n")
    if verify_parent_password(password) is None:
        return 1
    print(json.dumps({"ok": True}, separators=(",", ":")))
    return 0


def set_password_stdin() -> int:
    """First-time setup from the panel: NEW\nREPEAT\n on stdin."""
    lines = sys.stdin.read().splitlines()
    if len(lines) < 2:
        print("usage: app_time.py set-password-stdin", file=sys.stderr)
        return 2
    first, second = lines[0], lines[1]
    config = read_config()
    if config.get("parentHash"):
        print("A parent password already exists; use change-password-stdin.", file=sys.stderr)
        return 1
    if not first or first != second:
        print("Password must not be empty and both entries must match.", file=sys.stderr)
        return 1
    store_password(config, first)
    print(json.dumps({"ok": True}, separators=(",", ":")))
    return 0


def change_password_stdin() -> int:
    """Panel password change: CURRENT\nNEW\nREPEAT\n on stdin."""
    lines = sys.stdin.read().splitlines()
    if len(lines) < 3:
        print("usage: app_time.py change-password-stdin", file=sys.stderr)
        return 2
    current, first, second = lines[0], lines[1], lines[2]
    config = verify_parent_password(current)
    if config is None:
        return 1
    if not first or first != second:
        print("Password must not be empty and both entries must match.", file=sys.stderr)
        return 1
    store_password(config, first)
    print(json.dumps({"ok": True}, separators=(",", ":")))
    return 0


def verify_parent_password(password: str):
    """Return the config when the password matches, otherwise None."""
    config = read_config()
    if not config.get("parentHash") or not config.get("salt"):
        print("No parent password is configured yet. Run: app_time.py set-password", file=sys.stderr)
        return None
    try:
        candidate = password_hash(password, bytes.fromhex(config["salt"]))
    except ValueError:
        print("Stored password hash is invalid.", file=sys.stderr)
        return None
    if not hmac.compare_digest(candidate, str(config["parentHash"])):
        print("denied", file=sys.stderr)
        return None
    return config


def parent_unlock(password: str) -> int:
    config = verify_parent_password(password)
    if config is None:
        return 1

    now = dt.datetime.now()
    until = int(next_morning(now, config).timestamp())
    state = read_curfew()
    state["overrideUntil"] = until
    state["lastLockAt"] = 0
    state["graceUntil"] = 0
    write_curfew(state)
    print(json.dumps({"ok": True, "until": until}, separators=(",", ":")))
    return 0


def set_curfew_command(args: list[str]) -> int:
    """Change both hours only after the parent password is verified on stdin."""
    if len(args) != 2:
        print("usage: app_time.py set-curfew START END", file=sys.stderr)
        return 2
    try:
        start = int(args[0])
        end = int(args[1])
    except ValueError:
        print("Hours must be integers from 0 to 23.", file=sys.stderr)
        return 2
    if not (0 <= start <= 23 and 0 <= end <= 23):
        print("Hours must be from 0 to 23.", file=sys.stderr)
        return 2

    password = sys.stdin.readline().rstrip("\r\n")
    config = verify_parent_password(password)
    if config is None:
        return 1

    config["startHour"] = start
    config["endHour"] = end
    save_json(CONFIG_FILE, config)
    os.chmod(CONFIG_FILE, 0o600)
    print(json.dumps({
        "ok": True,
        "startHour": start,
        "endHour": end,
    }, separators=(",", ":")))
    return 0


def config_command(args: list[str]) -> int:
    config = read_config()
    start = None
    end = None
    i = 0
    while i < len(args):
        flag = args[i]
        if flag not in ("--start", "--end") or i + 1 >= len(args):
            print("usage: app_time.py config [--start N] [--end N]", file=sys.stderr)
            return 2
        try:
            value = max(0, min(23, int(args[i + 1])))
        except ValueError:
            print("Hour must be 0-23.", file=sys.stderr)
            return 2
        if flag == "--start":
            start = value
        else:
            end = value
        i += 2

    if start is not None or end is not None:
        # No passwordless back door: CLI edits use the same parent password.
        import getpass

        verified = verify_parent_password(getpass.getpass("Parent password: "))
        if verified is None:
            return 1
        config = verified
        if start is not None:
            config["startHour"] = start
        if end is not None:
            config["endHour"] = end
        save_json(CONFIG_FILE, config)
        os.chmod(CONFIG_FILE, 0o600)
    print(json.dumps({
        "startHour": config["startHour"],
        "endHour": config["endHour"],
        "passwordConfigured": bool(config.get("parentHash")),
    }, separators=(",", ":")))
    return 0


def main() -> int:
    if len(sys.argv) < 2:
        print(__doc__)
        return 2

    command = sys.argv[1]
    if command == "track":
        return track()
    if command == "report":
        return report(sys.argv[2] if len(sys.argv) > 2 else "day")
    if command == "status":
        return status_command()
    if command == "curfew-status":
        return status_command()
    if command == "curfew-check":
        return check_command()
    if command == "verify-password":
        return verify_password_stdin()
    if command == "set-password":
        return set_password()
    if command == "set-password-stdin":
        return set_password_stdin()
    if command == "change-password-stdin":
        return change_password_stdin()
    if command == "parent-unlock":
        # Prefer stdin: the shell panel writes the secret there so it never
        # shows up in argv or the process list.
        password = sys.argv[2] if len(sys.argv) > 2 else sys.stdin.readline().rstrip("\r\n")
        return parent_unlock(password)
    if command == "set-curfew":
        return set_curfew_command(sys.argv[2:])
    if command == "config":
        return config_command(sys.argv[2:])

    print("unknown command: " + command, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
