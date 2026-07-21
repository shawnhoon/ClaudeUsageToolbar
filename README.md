# Claude Usage Toolbar

A native macOS menu bar app for monitoring your Claude Code usage — official plan-limit
percentages, live token consumption, and API-equivalent cost estimates, all in one dropdown.

<p align="center">
  <img src="docs/screenshot.png" width="320" alt="Claude Usage Toolbar dropdown showing plan limits, live activity, cost breakdown, and 7-day history">
</p>

## Features

- **Official plan limits** — the same session (5h), weekly, and per-model percentages that
  `/usage` shows in the Claude Code CLI, with reset countdowns. Bars turn orange at 70% and
  red at 90% so you can see throttling coming.
- **Live token ticker** — tails Claude Code's transcript files incrementally (every 3s) and
  shows tokens/min, per-model activity indicators, and last-activity time.
- **Cost estimates** — today's API-equivalent cost with input/output/cache token breakdowns,
  per-model attribution, the current 5-hour block, and a 7-day chart with 30-day totals.
- **Configurable menu bar label** — show today's cost, your session percentage, or live
  block tokens.
- Launch at login, manual refresh, ~zero CPU when idle.

## Requirements

- macOS 14 (Sonoma) or later
- [Claude Code](https://claude.com/claude-code) installed and signed in
- Xcode Command Line Tools (to build): `xcode-select --install`

## Install

```sh
git clone https://github.com/shawnhoon/ClaudeUsageToolbar.git
cd ClaudeUsageToolbar
make run
```

`make run` builds the release binary, packages `Claude Usage.app`, ad-hoc signs it, and
launches it. Enable **Launch at login** from the dropdown footer if you want it persistent.

Other targets: `make dump` (print parsed local usage to the terminal), `make limits`
(print official plan percentages), `make clean`.

## How it works

Two independent data sources:

1. **Local transcripts** (`~/.claude/projects/**/*.jsonl`) — Claude Code logs every API
   message with token usage. The app parses these (deduplicating streamed messages by
   message/request ID) and prices tokens at published API rates, including split cache-write
   pricing (5m at 1.25x, 1h at 2x input) and cache reads at 0.1x. This powers the cost,
   history, and live sections. Costs are *API-equivalent estimates* — on a subscription plan
   you don't pay per token, but it's a useful measure of consumption.

2. **Anthropic's OAuth usage endpoint** — the same API the CLI's `/usage` screen calls,
   authenticated with the OAuth token Claude Code stores in your macOS Keychain. This powers
   the plan-limit bars. Polling is throttled (2.5-minute floor, `Retry-After` backoff on 429)
   because the endpoint is shared with Claude Code's own polling; last-good values are cached
   so the bars survive restarts and rate-limit windows.

## Privacy

Everything stays on your machine. The only network request is to
`api.anthropic.com/api/oauth/usage`, authenticated with your existing Claude Code token,
read from the Keychain at request time. No analytics, no telemetry, no other endpoints.

On first launch, macOS may ask permission for the app to access the "Claude Code-credentials"
Keychain item — that's the plan-limits feature; the rest of the app works without it.

## Disclaimer

Not affiliated with or endorsed by Anthropic. The usage endpoint and transcript format are
undocumented and may change with Claude Code releases. Cost figures are estimates.

## License

MIT
