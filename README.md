# usage-bar

A macOS menubar readout of AI subscription usage. It shows the server's own percentages, not estimates.

The menubar shows each provider's most-used limit as percent used (`CC 32% · GPT 0% · OC 100%!`); `!` means that limit is blocking requests.

| Provider | Source |
|---|---|
| Claude | `api.anthropic.com/api/oauth/usage` with the Claude Code token in the Keychain |
| Codex | `chatgpt.com/backend-api/wham/usage` with the subscription login in `$CODEX_HOME/auth.json` (defaults to `~/.codex/auth.json`) |
| OpenCode Go | `opencode.ai/zen/go/v1/usage` with the key at Keychain service `dev.pi.opencode-api-key` |
| DeepSeek | `api.deepseek.com/user/balance` (Keychain `dev.pi.deepseek-api-key`) |
| DeepInfra | `api.deepinfra.com/payment/checklist` (Keychain `dev.pi.deepinfra-api-key`); billing state only |

The Claude, Codex and OpenCode endpoints are undocumented and may change. Codex usage is polled live every minute, even when Codex is idle. If its login expires, run Codex to refresh or sign in again; failed polls keep the last good reading marked stale, rather than guessing 0%.

## Test

Run `scripts/test.sh` for offline Codex regression tests using only Apple's Command Line Tools. Add `--live` to also check the current subscription usage with your local Codex login; credentials are never printed.

## Install

    scripts/install.sh

This builds a release app, installs it to `~/Applications/Usage Bar.app` and adds it as a login item. The first run asks for Keychain access; choose Always Allow.
