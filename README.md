# usage-bar

A macOS menubar readout of AI subscription usage. It shows the server's own percentages, not estimates.

The menubar shows each provider's logo with its most-used limit as percent used (for example `32%`, or `100%!` when that limit is blocking requests). A prohibited sign (🚫) replaces the percentage when current usage is unknown: the latest fetch failed (such as an HTTP 429) or the provider has returned no usage yet. The logos are monochrome template images, so they turn white or black with the menubar.

Logos are from [Lobe Icons](https://github.com/lobehub/lobe-icons) (MIT), embedded as path data in `Sources/usage-bar/Icons.swift`.

| Provider | Source |
|---|---|
| Claude | `api.anthropic.com/api/oauth/usage` with the Claude Code token in the Keychain |
| Codex | `chatgpt.com/backend-api/wham/usage` with the subscription login in `$CODEX_HOME/auth.json` (defaults to `~/.codex/auth.json`) |

OpenCode Go (`opencode.ai/zen/go/v1/usage`), DeepSeek (`api.deepseek.com/user/balance`) and DeepInfra (`api.deepinfra.com/payment/checklist`) are paused: their readers and logos remain, but `Store.refresh()` in `Sources/usage-bar/App.swift` does not call them.

The Claude and Codex endpoints are undocumented and may change. Codex usage is polled live every minute, even when Codex is idle. If the usage endpoint rejects the saved token, run Codex to refresh it; failed polls keep the last good reading marked stale, rather than guessing 0%.

## Test

Run `scripts/test.sh` for offline provider and logo regression tests using only Apple's Command Line Tools. Add `--live` to also check the current subscription usage with your local Codex login; credentials are never printed.

## Install

    scripts/install.sh

This builds a release app, installs it to your personal Applications folder (`~/Applications`, not `/Applications`), and registers a per-user LaunchAgent to open it when you log in. Quitting leaves it closed until you open it again or log in again. The first run may ask for Keychain access; choose Always Allow.

To reopen it manually, search for **Usage Bar** in Spotlight or run `open "$HOME/Applications/Usage Bar.app"`.
