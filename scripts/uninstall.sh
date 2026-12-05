#!/usr/bin/env bash
set -euo pipefail

APP_NAME="lmonitor"
APP_BUNDLE_ID="local.lmonitor"
APP_DIR="${HOME}/Applications/${APP_NAME}.app"
PLIST_PATH="${HOME}/Library/LaunchAgents/${APP_BUNDLE_ID}.plist"
BIN_LINK="${HOME}/.local/bin/${APP_NAME}"
GUI_DOMAIN="gui/$(id -u)"

if launchctl print "${GUI_DOMAIN}/${APP_BUNDLE_ID}" >/dev/null 2>&1; then
  launchctl bootout "${GUI_DOMAIN}/${APP_BUNDLE_ID}"
fi

pkill -f "^${APP_DIR}/Contents/MacOS/${APP_NAME}$" 2>/dev/null || true
sleep 0.2

rm -f "${PLIST_PATH}"
if [[ -L "${BIN_LINK}" && "$(readlink "${BIN_LINK}")" == "${APP_DIR}/Contents/MacOS/${APP_NAME}" ]]; then
  rm -f "${BIN_LINK}"
fi
rm -rf "${APP_DIR}"

if [[ "${1:-}" == "--purge" ]]; then
  rm -rf "${HOME}/.config/lmonitor" "${HOME}/.cache/lmonitor"
  echo "Removed ${APP_NAME}, config, and cache."
else
  echo "Removed ${APP_NAME}. Kept ~/.config/lmonitor (pass --purge to remove config too)."
fi

if launchctl print "${GUI_DOMAIN}/homebrew.mxcl.${APP_NAME}" >/dev/null 2>&1; then
  echo "Note: a separate Homebrew service (homebrew.mxcl.${APP_NAME}) is still registered. Stop it with: brew services stop ${APP_NAME}"
fi
