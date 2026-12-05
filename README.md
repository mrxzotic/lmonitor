# lmonitor

Native macOS menu bar monitor for **AI coding limits** and **VPN egress country**.

Built in pure SwiftUI + AppKit (zero Electron, zero external dependencies, pure vector icons).

<p align="center">
  <img src="docs/preview-dark.png" width="340" alt="lmonitor dark mode" />
  <img src="docs/preview-light.png" width="340" alt="lmonitor light mode" />
</p>

## What it monitors

| Provider | What is shown | How it works |
|---|---|---|
| **VPN & Egress** | Country flag + VPN dot, split-route detection | Local macOS `SCNetworkConnection` + optional `/cdn-cgi/trace` to `chatgpt.com` and `claude.ai` (can be toggled off in menu) |
| **Claude Code** | `Claude 5h` & `Claude 7d` remaining % + reset timer (`ready ✓` when idle) | Official Claude Code `statusLine` local cache (`~/.cache/lmonitor/claude-usage.json`) — zero Keychain access, zero token spend |
| **OpenAI Codex** | `Codex 5h` / `Codex 7d` remaining % + reset timer | Local `codex app-server` JSON-RPC (`account/rateLimits/read`) |
| **Antigravity** | `Gemini 5h`, `Gemini 7d`, `Claude & GPT` remaining % + reset timer | Local `agy usage --json` |
| **DeepSeek API** | Account balance (`$USD` / `¥CNY`) + health dot (click opens usage console) | Official `GET https://api.deepseek.com/user/balance` (enabled via `DEEPSEEK_API_KEY`) |

Providers you do not have installed or configured are **hidden automatically**. UI language switches automatically between Russian and English based on macOS locale.

## Requirements

- **Runtime:** macOS 14 (Sonoma) or newer
- **Build from source:** Swift 5.9+ via Apple Command Line Tools (`xcode-select --install`)

## Install

### Option 1: Ask your AI coding agent (recommended)

Paste this into Claude Code, Codex, or Antigravity — the repo includes [AGENTS.md](AGENTS.md) so your agent can install, wire up your environment (including chaining an existing Claude `statusLine`), and customize it for you:

```text
Clone https://github.com/mrxzotic/lmonitor, read AGENTS.md, install and configure it for my setup, and verify it is running in the menu bar.
```

### Option 2: Terminal (clone & build locally)

Builds locally from source (no Gatekeeper quarantine warning on Apple Silicon or Intel), installs `~/Applications/lmonitor.app`, and sets up auto-start on login:

```bash
git clone --depth 1 https://github.com/mrxzotic/lmonitor.git /tmp/lmonitor-src
/tmp/lmonitor-src/scripts/install.sh --local
rm -rf /tmp/lmonitor-src
```

Or directly via HTTPS-only curl:

```bash
curl --proto '=https' --tlsv1.2 -fsSL https://raw.githubusercontent.com/mrxzotic/lmonitor/main/scripts/install.sh | bash
```

### Option 3: Homebrew

```bash
brew tap mrxzotic/lmonitor https://github.com/mrxzotic/lmonitor
brew install --HEAD mrxzotic/lmonitor/lmonitor
brew services start lmonitor
```

## Optional provider setup

### Claude Code (`statusLine` hook)

`install.sh` copies the helper to `~/.config/lmonitor/claude-statusline.sh` and wires it into `~/.claude/settings.json` automatically if you do not already have a custom `statusLine`. If you already have one (or installed via Homebrew), add or chain this in `~/.claude/settings.json`:

```json
{
  "statusLine": {
    "type": "command",
    "command": "~/.config/lmonitor/claude-statusline.sh"
  }
}
```

Every interactive Claude Code turn updates `~/.cache/lmonitor/claude-usage.json` locally with zero extra API calls and zero Keychain access.

### DeepSeek API balance

Create `~/.config/lmonitor/tokens.env` with `0600` permissions (keeps your key out of shell history):

```bash
(umask 077 && mkdir -p ~/.config/lmonitor && read -r -s -p "DeepSeek API key: " k && echo "" && printf 'DEEPSEEK_API_KEY=%s\n' "$k" >> ~/.config/lmonitor/tokens.env && unset k)
```

Or right-click the menu bar icon -> **Open config (tokens.env)** and edit in TextEdit, then press `⌘R`. `lmonitor` verifies that `tokens.env` is a regular user-owned file with mode `0600` before reading it.

## Controls & Polling

- **Left-click** menu bar icon: open popover (optional hover mode in right-click menu).
- **`⌘R`** (or right-click -> **Refresh**): force immediate refresh.
- **Right-click -> Check egress country**: toggle outbound Cloudflare trace checks on/off.
- **Background refresh:** every 5 minutes for AI quotas/balances, every 60 seconds for local Claude cache & menu bar alert sync, every 10 minutes + on network/VPN change for egress country, and 3 seconds after macOS wake.

## Privacy & Security

- **No backend, no analytics, no telemetry.**
- **Zero macOS Keychain access** and **zero AI tokens consumed** (never triggers inference to check quotas).
- **Sanitized child environments:** local CLIs (`agy`, `codex`) run with a minimal allowlisted environment and never receive `DEEPSEEK_API_KEY`.
- **Exact outbound network traffic:**
  1. `https://chatgpt.com/cdn-cgi/trace` & `https://claude.ai/cdn-cgi/trace` (for country flag / split-route check; can be disabled in the right-click menu). Note: these reflect `lmonitor`'s own egress country per endpoint.
  2. `https://api.deepseek.com/user/balance` (only when `DEEPSEEK_API_KEY` is configured).
  3. Local CLI calls (`agy`, `codex`) use their own authentication.

## Uninstall

```bash
curl --proto '=https' --tlsv1.2 -fsSL https://raw.githubusercontent.com/mrxzotic/lmonitor/main/scripts/uninstall.sh | bash
```

Pass `--purge` to also remove `~/.config/lmonitor` and `~/.cache/lmonitor`.

## License

MIT
