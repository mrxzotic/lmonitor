# Agent Setup & Customization Guide (lmonitor)

If a user asked you to install, configure, or customize `lmonitor` on their Mac, follow this guide.

## 1. Prerequisites Check

- macOS 14+ (`sw_vers`)
- Swift 5.9+ via Apple Command Line Tools (`swift --version`). If missing, tell the user to run `xcode-select --install`.
- Check which AI tools the user has installed:
  - `which claude codex agy` (also check `~/.local/bin`, `/opt/homebrew/bin`, `mise`, `asdf`, `nvm`, `fnm`, `volta`, `bun`).

## 2. Install & Verify

From this repository root:

```bash
./scripts/install.sh --local --test
```

What this does:
1. Runs `swift run LMonitorSelfTest` (all checks must pass).
2. Builds release binary (`swift build -c release --product lmonitor`).
3. Packages `~/Applications/lmonitor.app` (`LSUIElement=true`), ad-hoc signs it, and verifies with `codesign --verify --strict`.
4. Registers and starts LaunchAgent `~/Library/LaunchAgents/local.lmonitor.plist`.
5. Installs `~/.config/lmonitor/claude-statusline.sh`.
6. Auto-configures `"statusLine"` in `~/.claude/settings.json` ONLY if Claude Code is present and `"statusLine"` is not already set.

Verify it is running:

```bash
launchctl print "gui/$(id -u)/local.lmonitor" | head -n 20
~/Applications/lmonitor.app/Contents/MacOS/lmonitor --version
```

## 3. Handling Edge Cases for the User

- **User already has a custom Claude `statusLine`:**
  `install.sh` intentionally does not overwrite it. Wrap/chain `~/.config/lmonitor/claude-statusline.sh` inside the user's existing `statusLine` script (pipe stdin to both with `tee` or read stdin once and pass to both) so their terminal status line keeps working while updating `~/.cache/lmonitor/claude-usage.json`.
- **User has a non-standard binary path** (for `claude`, `codex`, or `agy`):
  Add that directory to `BinaryLocator.searchDirectories` in `Sources/LMonitorCore/Providers.swift` and re-run `./scripts/install.sh --local`.
- **User wants DeepSeek API balance:**
  Ask the user to add `DEEPSEEK_API_KEY=...` to `~/.config/lmonitor/tokens.env` with `chmod 600` (do not echo secrets into logs or shell history). Press `⌘R` in the popover.
- **User does not want outbound country checks (`chatgpt.com` / `claude.ai` `/cdn-cgi/trace`):**
  Right-click the menu bar icon -> uncheck **Check egress country**.

## 4. Customizing & Extending lmonitor

Every module is small, self-contained Swift under `Sources/LMonitorCore/`:

| File | Purpose |
|---|---|
| `Providers.swift` | Add/modify providers (`AntigravityProvider`, `CodexProvider`, `ClaudeProvider`, `DeepSeekProvider`) and `BinaryLocator` |
| `MonitorStore.swift` | Polling intervals (5m telemetry, 10m egress, 60s status bar sync) and state aggregation |
| `PopoverView.swift` | Popover layout and rows |
| `BrandIcons.swift` | Pure SwiftUI vector icons (15x15 Canvas) |
| `DesignSystem.swift` | Grid rails (`popoverWidth = 312`), `ProgressRing`, `StatusDot`, `TimeFormatting` |
| `AppDelegate.swift` | Menu bar icon (`14x16` + knockout alert pip), hover mode, right-click menu |
| `L10n.swift` | RU/EN localization strings |

After any edit:
1. Run `swift run LMonitorSelfTest`
2. Visually inspect rendered popovers via:
   `~/Applications/lmonitor.app/Contents/MacOS/lmonitor --render-demo /tmp/lmonitor-preview`
3. Rebuild and reinstall with `./scripts/install.sh --local`.
