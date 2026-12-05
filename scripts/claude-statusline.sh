#!/usr/bin/env bash
# Official Claude Code statusLine helper for lmonitor.
# Add to ~/.claude/settings.json:
#   "statusLine": { "type": "command", "command": "~/.config/lmonitor/claude-statusline.sh" }

set -euo pipefail

CACHE_DIR="${HOME}/.cache/lmonitor"
CACHE_FILE="${CACHE_DIR}/claude-usage.json"
mkdir -p "${CACHE_DIR}"
chmod 700 "${CACHE_DIR}" 2>/dev/null || true

exec python3 -c '
import fcntl, json, os, sys, tempfile, time

cache_file = sys.argv[1]
cache_dir = os.path.dirname(cache_file)
raw = sys.stdin.read()
if not raw.strip():
    sys.exit(0)

try:
    data = json.loads(raw)
except Exception:
    sys.exit(0)

rl = data.get("rate_limits") or {}
five = rl.get("five_hour") or {}
seven = rl.get("seven_day") or {}
if not (five or seven):
    sys.exit(0)

now = time.time()
payload = {
    "recordedAt": now,
    "model": (data.get("model") or {}).get("display_name") or "Claude",
    "fiveHour": {
        "usedPercentage": five.get("used_percentage"),
        "resetsAt": five.get("resets_at"),
    } if five else None,
    "sevenDay": {
        "usedPercentage": seven.get("used_percentage"),
        "resetsAt": seven.get("resets_at"),
    } if seven else None,
}

lock_path = os.path.join(cache_dir, ".claude-usage.lock")
with open(lock_path, "a+") as lf:
    fcntl.flock(lf.fileno(), fcntl.LOCK_EX)
    try:
        if os.path.exists(cache_file):
            with open(cache_file, "r", encoding="utf-8") as existing_f:
                existing = json.load(existing_f)
            if float(existing.get("recordedAt", 0)) > now:
                sys.exit(0)
    except Exception:
        pass

    fd, tmp_path = tempfile.mkstemp(prefix=".claude-usage.", suffix=".tmp", dir=cache_dir)
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(payload, f)
        os.replace(tmp_path, cache_file)
    except Exception:
        try:
            os.unlink(tmp_path)
        except OSError:
            pass
' "${CACHE_FILE}"
