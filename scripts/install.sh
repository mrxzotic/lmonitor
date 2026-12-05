#!/usr/bin/env bash
set -euo pipefail

REPO_URL="${LMONITOR_REPO_URL:-https://github.com/mrxzotic/lmonitor.git}"
REPO_REF="${LMONITOR_REF:-v0.2.0}"
APP_NAME="lmonitor"
APP_BUNDLE_ID="local.lmonitor"
APP_DIR="${HOME}/Applications/${APP_NAME}.app"
PLIST_PATH="${HOME}/Library/LaunchAgents/${APP_BUNDLE_ID}.plist"
BIN_LINK="${HOME}/.local/bin/${APP_NAME}"
CONFIG_DIR="${HOME}/.config/lmonitor"
CACHE_DIR="${HOME}/.cache/lmonitor"
LOCK_DIR="${CACHE_DIR}/.install.lock"
GUI_DOMAIN="gui/$(id -u)"

USE_LOCAL=0
RUN_TESTS=0
for arg in "$@"; do
  case "${arg}" in
    --local) USE_LOCAL=1 ;;
    --test) RUN_TESTS=1 ;;
    --uninstall)
      launchctl bootout "${GUI_DOMAIN}/${APP_BUNDLE_ID}" 2>/dev/null || true
      pkill -f "^${APP_DIR}/Contents/MacOS/${APP_NAME}$" 2>/dev/null || true
      rm -f "${PLIST_PATH}"
      if [[ -L "${BIN_LINK}" && "$(readlink "${BIN_LINK}")" == "${APP_DIR}/Contents/MacOS/${APP_NAME}" ]]; then
        rm -f "${BIN_LINK}"
      fi
      rm -rf "${APP_DIR}"
      echo "Uninstalled ${APP_NAME}. Config in ${CONFIG_DIR} was preserved."
      exit 0
      ;;
    *)
      echo "Unknown option: ${arg}" >&2
      echo "Usage: install.sh [--local] [--test] [--uninstall]" >&2
      exit 2
      ;;
  esac
done

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Error: lmonitor requires macOS 14 or newer." >&2
  exit 1
fi

if ! command -v swift >/dev/null 2>&1; then
  echo "Error: Swift toolchain not found. Install Apple Command Line Tools first:" >&2
  echo "  xcode-select --install" >&2
  exit 1
fi

# Initialize ALL cleanup paths before registering trap so inherited env vars are never touched.
TMP_CLONE=""
STAGE_DIR=""
LOCK_HELD=0
cleanup() {
  if [[ -n "${TMP_CLONE}" && -d "${TMP_CLONE}" ]]; then
    rm -rf "${TMP_CLONE}"
  fi
  if [[ -n "${STAGE_DIR}" && -d "${STAGE_DIR}" ]]; then
    rm -rf "${STAGE_DIR}"
  fi
  if [[ "${LOCK_HELD}" -eq 1 ]]; then
    rmdir "${LOCK_DIR}" 2>/dev/null || true
  fi
}
trap cleanup EXIT

mkdir -p "${CACHE_DIR}" "${HOME}/Applications" "${HOME}/Library/LaunchAgents" "${HOME}/.local/bin" "${CONFIG_DIR}"
chmod 700 "${CACHE_DIR}" "${CONFIG_DIR}" 2>/dev/null || true

if ! mkdir "${LOCK_DIR}" 2>/dev/null; then
  echo "Error: another lmonitor install is already running (${LOCK_DIR})." >&2
  exit 1
fi
LOCK_HELD=1

# Determine source directory: explicit --local only, never silently trust arbitrary cwd under curl|bash.
if [[ "${USE_LOCAL}" -eq 1 ]]; then
  SCRIPT_PATH="${BASH_SOURCE[0]:-}"
  if [[ -n "${SCRIPT_PATH}" && -f "${SCRIPT_PATH}" ]]; then
    CANDIDATE="$(cd "$(dirname "${SCRIPT_PATH}")/.." && pwd)"
  else
    CANDIDATE="$(pwd)"
  fi
  if [[ ! -f "${CANDIDATE}/Package.swift" || ! -d "${CANDIDATE}/Sources/LMonitorCore" ]]; then
    echo "Error: --local specified, but ${CANDIDATE} is not an lmonitor repository." >&2
    exit 1
  fi
  SRC_DIR="${CANDIDATE}"
else
  TMP_CLONE="$(mktemp -d "${TMPDIR:-/tmp}/lmonitor-src.XXXXXX")"
  echo "Cloning ${REPO_URL} (${REPO_REF})..."
  git clone --depth 1 --branch "${REPO_REF}" "${REPO_URL}" "${TMP_CLONE}"
  SRC_DIR="${TMP_CLONE}"
fi

cd "${SRC_DIR}"

if [[ "${RUN_TESTS}" -eq 1 ]]; then
  echo "Running self-tests..."
  swift run LMonitorSelfTest
fi

echo "Building release binary..."
swift build -c release --product "${APP_NAME}"
BIN_DIR="$(swift build -c release --show-bin-path)"
BUILT_BIN="${BIN_DIR}/${APP_NAME}"

if [[ ! -x "${BUILT_BIN}" ]]; then
  echo "Error: release binary missing at ${BUILT_BIN}" >&2
  exit 1
fi

# Stage on the destination volume (~/Applications) so mv is atomic.
STAGE_DIR="$(mktemp -d "${HOME}/Applications/.lmonitor-stage.XXXXXX")"
STAGED_APP="${STAGE_DIR}/${APP_NAME}.app"
mkdir -p "${STAGED_APP}/Contents/MacOS"
cp "${BUILT_BIN}" "${STAGED_APP}/Contents/MacOS/${APP_NAME}"
chmod +x "${STAGED_APP}/Contents/MacOS/${APP_NAME}"

cat > "${STAGED_APP}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>${APP_NAME}</string>
  <key>CFBundleIdentifier</key>
  <string>${APP_BUNDLE_ID}</string>
  <key>CFBundleName</key>
  <string>${APP_NAME}</string>
  <key>CFBundleDisplayName</key>
  <string>${APP_NAME}</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.2.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
</dict>
</plist>
EOF

plutil -lint "${STAGED_APP}/Contents/Info.plist" >/dev/null
codesign --force --deep --sign - "${STAGED_APP}" >/dev/null
codesign --verify --strict "${STAGED_APP}"

# Prepare LaunchAgent plist safely (reject destination symlink).
if [[ -L "${PLIST_PATH}" ]]; then
  echo "Error: refusing to overwrite symlink at ${PLIST_PATH}" >&2
  exit 1
fi

STAGED_PLIST="${STAGE_DIR}/${APP_BUNDLE_ID}.plist"
cat > "${STAGED_PLIST}" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${APP_BUNDLE_ID}</string>
  <key>ProgramArguments</key>
  <array>
    <string>${APP_DIR}/Contents/MacOS/${APP_NAME}</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <dict>
    <key>SuccessfulExit</key>
    <false/>
  </dict>
  <key>LimitLoadToSessionType</key>
  <string>Aqua</string>
</dict>
</plist>
EOF
plutil -lint "${STAGED_PLIST}" >/dev/null

# Install optional Claude statusLine helper script cleanly.
if [[ -f "${SRC_DIR}/scripts/claude-statusline.sh" ]]; then
  install -m 755 "${SRC_DIR}/scripts/claude-statusline.sh" "${CONFIG_DIR}/claude-statusline.sh"
fi

# Auto-wire Claude Code statusLine ONLY if Claude Code is present and statusLine is not already configured.
CLAUDE_SETTINGS="${HOME}/.claude/settings.json"
if [[ -d "${HOME}/.claude" || -x "${HOME}/.local/bin/claude" ]] || command -v claude >/dev/null 2>&1; then
  CLAUDE_WIRE_STATUS="$(python3 -c '
import json, os, sys

settings_path = sys.argv[1]
hook_cmd = "~/.config/lmonitor/claude-statusline.sh"
claude_dir = os.path.dirname(settings_path)
os.makedirs(claude_dir, exist_ok=True)

if os.path.islink(settings_path):
    print("SKIP_SYMLINK")
    sys.exit(0)

if os.path.exists(settings_path):
    try:
        with open(settings_path, "r", encoding="utf-8") as f:
            data = json.load(f)
    except Exception:
        print("SKIP_INVALID_JSON")
        sys.exit(0)
    if not isinstance(data, dict):
        print("SKIP_INVALID_JSON")
        sys.exit(0)
    if "statusLine" in data:
        existing_cmd = (data.get("statusLine") or {}).get("command", "") if isinstance(data.get("statusLine"), dict) else ""
        if existing_cmd == hook_cmd:
            print("ALREADY_CONFIGURED")
        else:
            print("CUSTOM_EXISTS")
        sys.exit(0)
else:
    data = {}

data["statusLine"] = {"type": "command", "command": hook_cmd}
tmp = settings_path + ".lmonitor.tmp"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
    f.write("\n")
os.replace(tmp, settings_path)
print("WIRED")
' "${CLAUDE_SETTINGS}" 2>/dev/null || echo "SKIP_ERROR")"
else
  CLAUDE_WIRE_STATUS="NO_CLAUDE"
fi

# Stop only our LaunchAgent instance before swapping.
launchctl bootout "${GUI_DOMAIN}/${APP_BUNDLE_ID}" 2>/dev/null || true
pkill -f "^${APP_DIR}/Contents/MacOS/${APP_NAME}$" 2>/dev/null || true
sleep 0.3

# Atomic swap with full rollback through launchctl bootstrap.
BACKUP_APP=""
BACKUP_PLIST=""
if [[ -d "${APP_DIR}" ]]; then
  BACKUP_APP="${STAGE_DIR}/backup.app"
  mv "${APP_DIR}" "${BACKUP_APP}"
fi
if [[ -f "${PLIST_PATH}" ]]; then
  BACKUP_PLIST="${STAGE_DIR}/backup.plist"
  cp "${PLIST_PATH}" "${BACKUP_PLIST}"
fi

rollback() {
  rm -rf "${APP_DIR}"
  if [[ -n "${BACKUP_APP}" && -d "${BACKUP_APP}" ]]; then
    mv "${BACKUP_APP}" "${APP_DIR}"
  fi
  if [[ -n "${BACKUP_PLIST}" && -f "${BACKUP_PLIST}" ]]; then
    mv "${BACKUP_PLIST}" "${PLIST_PATH}"
    launchctl bootstrap "${GUI_DOMAIN}" "${PLIST_PATH}" 2>/dev/null || true
  fi
}

if ! mv "${STAGED_APP}" "${APP_DIR}" || ! mv "${STAGED_PLIST}" "${PLIST_PATH}"; then
  rollback
  echo "Error: failed to install ${APP_DIR}" >&2
  exit 1
fi

if ! launchctl bootstrap "${GUI_DOMAIN}" "${PLIST_PATH}"; then
  rollback
  echo "Error: failed to register LaunchAgent ${APP_BUNDLE_ID}" >&2
  exit 1
fi

# Install CLI symlink only if unused or already pointing to lmonitor.app.
if [[ ! -e "${BIN_LINK}" && ! -L "${BIN_LINK}" ]]; then
  ln -s "${APP_DIR}/Contents/MacOS/${APP_NAME}" "${BIN_LINK}"
elif [[ -L "${BIN_LINK}" && "$(readlink "${BIN_LINK}")" == *"/${APP_NAME}.app/"* ]]; then
  ln -sf "${APP_DIR}/Contents/MacOS/${APP_NAME}" "${BIN_LINK}"
fi

echo "Installed and running: ${APP_DIR}"
case "${CLAUDE_WIRE_STATUS:-}" in
  WIRED)
    echo "Claude Code statusLine hook configured in ${CLAUDE_SETTINGS}."
    ;;
  ALREADY_CONFIGURED)
    echo "Claude Code statusLine hook already configured."
    ;;
  CUSTOM_EXISTS)
    echo "Note: ${CLAUDE_SETTINGS} already has a custom statusLine; left untouched."
    echo "      Chain ${CONFIG_DIR}/claude-statusline.sh inside your existing statusLine script to enable Claude limits."
    ;;
esac
echo "Optional DeepSeek balance: add DEEPSEEK_API_KEY to ${CONFIG_DIR}/tokens.env (chmod 600)."
