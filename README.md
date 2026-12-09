<p align="center">
  <img src="assets/icon.png" width="128" alt="AI Usage icon">
</p>

<h1 align="center">AI Usage</h1>

<p align="center">
  Your <b>Claude</b> (Pro / Max) and <b>ChatGPT Codex</b> plan limits, side by side in the macOS menu bar.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-13%2B-black?logo=apple" alt="macOS 13+">
  <img src="https://img.shields.io/badge/Swift-6-orange?logo=swift" alt="Swift 6">
  <img src="https://img.shields.io/badge/dependencies-zero-brightgreen" alt="Zero dependencies">
  <img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT License">
  <a href="https://github.com/rtoedz/menubar-ai-usage/releases/latest"><img src="https://img.shields.io/github/v/release/rtoedz/menubar-ai-usage" alt="Latest release"></a>
</p>

<p align="center">
  <a href="#installation"><b>Download & install</b></a> ·
  <a href="#features">Features</a> ·
  <a href="#how-it-works">How it works</a> ·
  <a href="#building-from-source">Build from source</a>
</p>

---

## Overview

If you code with both **Claude Code** and **Codex**, you have two sets of plan
limits to watch: Claude's 5-hour and weekly limits, and the limits of your
ChatGPT plan. **AI Usage** keeps both in the menu bar, so you can see at a
glance how much you have left and which one to reach for next. There is no
browser tab and no separate login: it reads the sign-in the two CLIs already
have on your Mac.

<p align="center">
  <img src="assets/menubar.png" width="520" alt="Menu bar title on dark and light menu bars, in each display mode">
</p>

The menu bar shows one reading per service: green up to 60%, orange from 61%,
red from 86%. For Claude that is the 5-hour limit by default; switch it to the
weekly limit in **Menu Bar Limit**. Click it to open the popover.

<p align="center">
  <img src="assets/overview.png" width="320" alt="Overview tab">
</p>

<sub>All app screenshots use sample data.</sub>

---

## Features

### Overview: both services at a glance

<table>
<tr>
<td align="center" width="33%">
<img src="assets/overview.png" width="240" alt="Overview"><br>
<b>Side by side</b><br>
<sub>Main limit as a ring, weekly as a bar, plan badge and reset countdowns</sub>
</td>
<td align="center" width="33%">
<img src="assets/overview-switch.png" width="240" alt="Switch advice"><br>
<b>Which one to use now</b><br>
<sub>When one service is near its limit, or will reach it at your current pace, the banner says so and tells you how much the other has left</sub>
</td>
<td align="center" width="33%">
<img src="assets/overview-expired.png" width="240" alt="One service signed out"><br>
<b>One signed out</b><br>
<sub>Says how to fix it and points you to the service that still works</sub>
</td>
</tr>
</table>

### Claude tab

<table>
<tr>
<td align="center" width="50%">
<img src="assets/claude.png" width="260" alt="Claude tab"><br>
<b>Limits</b><br>
<sub>5-hour limit with live countdown and forecast, weekly limit with pace marker, per-model weekly limits (Opus / Sonnet) and usage credits when your plan has them</sub>
</td>
<td align="center" width="50%">
<img src="assets/claude-trends.png" width="260" alt="Claude trends"><br>
<b>Show more: trends</b><br>
<sub>Chart of the current 5-hour window with a dashed forecast, a weekly chart, and how much of the weekly limit each day used</sub>
</td>
</tr>
</table>

### Codex tab

<table>
<tr>
<td align="center" width="50%">
<img src="assets/codex.png" width="260" alt="Codex tab"><br>
<b>Limits & plan details</b><br>
<sub>The windows your ChatGPT plan has (weekly, plus 5-hour where the plan has one), credits, models that are locked and when they come back, limit resets left, spend cap</sub>
</td>
<td align="center" width="50%">
<img src="assets/setup-codex.png" width="260" alt="Connect Codex"><br>
<b>Setup screen</b><br>
<sub>Shown when Codex isn't signed in, or is signed in with an API key (which has no plan limits)</sub>
</td>
</tr>
</table>

### Models tab: tokens and what they are worth

<table>
<tr>
<td align="center" width="50%">
<img src="assets/models.png" width="260" alt="Models tab"><br>
<b>Tokens by model and project</b><br>
<sub>For the last 5 hours, today or the week, Claude, Codex or both. Cards fold away; long lists show the top entries first</sub>
</td>
<td width="50%">
<b>API value.</b> Your tokens priced at the pay-per-token API list prices,
next to what your plans cost for the same period:
<i>"≈ $59.42 at API prices · Your plans ≈ $46/week · usage worth 1.3×"</i>.
Prices come from <a href="https://github.com/BerriAI/litellm">LiteLLM</a>'s
public price list (the one <code>ccusage</code> uses), downloaded once a day.
A built-in copy covers first launch and offline use. Models without a known
price are left out and counted separately; their price is never guessed.<br><br>
Also shown: cache hit rate, thinking / reasoning share, and subagent share.
All of it is read from the local Claude Code and Codex logs on this Mac.
</td>
</tr>
</table>

### Settings, alerts and the menu bar

<table>
<tr>
<td align="center" width="40%">
<img src="assets/settings.png" width="240" alt="Settings menu">
</td>
<td width="60%">
The gear icon in the popover holds every setting:

- **Launch at Login**
- **Menu Bar Shows:** Both, Claude only, Codex only, or whichever is Highest
- **Separator** between the two readings: line (default), dot, or none
- **Sound at 80% / 95%:** when a limit crosses 80% and then 95%, the app plays a
  short sound and the menu bar item blinks. Each level fires once per window.
- **Menu Bar Limit** per service: which limit the reading follows. **5-Hour**,
  **Weekly**, or **Most Used** (whichever is closest to its limit). Claude
  defaults to 5-Hour, Codex to Most Used. A 5-hour window that has reset reads
  `0%` until your next session starts.
- **Show Time Left** per service (`61% · 2h 7m`): on for Claude, off for Codex
  (whose window is usually a week) by default
- **Show Claude / Show Codex:** use only one of the two
</td>
</tr>
</table>

### Everything else

- **Use just one.** A service that isn't set up is left out of the menu bar.
  With Codex only, the popover shows just the Codex and Models tabs.
- **Signed-out states that tell the truth.** An expired sign-in shows `–` and
  says which command to run. Codex keeps showing its last known numbers, with
  their age, until you sign in again.
- **Works offline for Codex.** When chatgpt.com can't be reached, the app reads
  the limits the Codex CLI wrote to its latest session log.
- **Multiple accounts.** History and cached numbers are kept per account, so
  switching accounts never mixes their charts.
- **Rate-limit friendly.** Polls every 2 minutes, never more than once per 45
  seconds, and backs off when a server asks it to. Refreshes right after the Mac
  wakes from sleep.
- **Small and native.** Swift, SwiftUI and AppKit, with no dependencies, no
  Dock icon and no Electron.

---

## Requirements

- macOS 13 Ventura or later.
- **For Claude:** [Claude Code](https://claude.com/claude-code) (CLI or VS Code
  extension), signed in with a Claude Pro or Max account.
- **For Codex:** the [Codex CLI](https://github.com/openai/codex), signed in
  with **Sign in with ChatGPT** (Google sign-in works too). API-key sign-in has
  no plan limits, so there is nothing to show for it.

One of the two is enough; hide the other in Settings.

---

## Installation

### 1. Download and install

1. Download the latest `AIUsageBar-x.y.z.dmg` from
   [**Releases**](https://github.com/rtoedz/menubar-ai-usage/releases/latest).
2. Open the DMG and drag **AI Usage** onto **Applications**.

<p align="center">
  <img src="assets/dmg.png" width="480" alt="DMG installer window">
</p>

### 2. First launch: "Apple could not verify…" (one time only)

The app is not signed with an Apple Developer ID, which needs a paid Apple
Developer account, so macOS blocks the first launch of the downloaded app.
This is expected, and you only have to allow it once.

**Step 1: Open the app.** Open **AI Usage** from Applications. macOS shows
*"AI Usage" Not Opened*. Click **Done**, not *Move to Trash*.

<p align="center">
  <img src="assets/gatekeeper-1-not-opened.png" width="280" alt="AI Usage Not Opened warning">
</p>

**Step 2: Allow it in System Settings.** Open **System Settings → Privacy &
Security** and scroll down to **Security**. Next to *"AI Usage" was blocked to
protect your Mac*, click **Open Anyway**. If the button isn't there, open the
app once more, then check again.

<p align="center">
  <img src="assets/gatekeeper-2-open-anyway.png" width="560" alt="Open Anyway in Privacy & Security">
</p>

**Step 3: Confirm.** macOS asks *Open "AI Usage"?*. Click **Open Anyway** and
enter your Mac password or use Touch ID. The app appears in the menu bar, and
from then on it opens normally.

<details>
<summary>Prefer the Terminal?</summary>

This removes the "downloaded from the internet" flag, which has the same effect:

```bash
xattr -dr com.apple.quarantine "/Applications/AI Usage.app"
open "/Applications/AI Usage.app"
```
</details>

### 3. Allow Keychain access (Claude)

Claude Code keeps its sign-in in the Keychain, so on the first refresh macOS
may ask whether **AI Usage** may use the *Claude Code-credentials* item. Click
**Always Allow**. The app only reads the item; it never changes it.

### 4. Optional: Launch at Login

Turn on **Launch at Login** in the gear menu. This needs the app to be in
`/Applications` or `~/Applications`.

### Updating

Download the new DMG and drag the app onto Applications again, replacing the
old copy. Your settings and history are kept.

---

## How it works

| | Claude | Codex |
|---|---|---|
| Sign-in it reads | `~/.claude/.credentials.json` or the *Claude Code-credentials* Keychain item (honors `CLAUDE_CONFIG_DIR`) | `~/.codex/auth.json` (honors `CODEX_HOME`) |
| Limits | `GET api.anthropic.com/api/oauth/usage` | `GET chatgpt.com/backend-api/wham/usage`, falling back to the latest `rate_limits` in `~/.codex/sessions` |
| Token stats | `~/.claude/projects/**/*.jsonl` | `~/.codex/sessions/**/rollout-*.jsonl` |
| API prices | LiteLLM `model_prices_and_context_window.json`, daily | same |

### Privacy and safety

- Your sign-in tokens are **only read**. They are sent only to the service they
  belong to (Anthropic or OpenAI), never anywhere else, and never written to
  logs.
- The app **never refreshes** a token. Codex refresh tokens are single-use, so
  refreshing one here would sign the Codex CLI out. When a sign-in expires, run
  `claude` or `codex` once and the tool refreshes it.
- The only other network request downloads the public LiteLLM price file from
  GitHub. Nothing about you or your usage is sent with it.
- Token statistics are computed from the logs on your Mac and stay there.

Both usage endpoints are **undocumented** and may change without notice. Every
field is treated as optional, so an unexpected response degrades to "no data"
instead of crashing.

### What is stored locally

Everything is in `~/Library/Application Support/AIUsageBar/`:

| File | Contents |
|---|---|
| `<service>-history-<account>.json` | Usage readings for trends and forecasts (8 days) |
| `<service>-last-usage-<account>.json` | Last response, shown at launch and when offline |
| `<service>-model-index.json` | Token totals per 5 minutes, model and project (10 days) |
| `pricing.json` | Cached API prices |

To reset the app, quit it and delete that folder.

---

## Custom menu bar icons

The menu bar uses simple monochrome glyphs: an asterisk for Claude and a
terminal prompt for Codex. They are original marks, not the companies' logos.
To use your own, put `claude.pdf` / `codex.pdf` (or `.png`) in
`~/Library/Application Support/AIUsageBar/Icons/` and restart the app. Only the
shape is used; the app tints it for light and dark menu bars.

---

## Troubleshooting

| Symptom | Fix |
|---|---|
| Claude shows *Sign-in expired* | Run `claude` once; the CLI refreshes its token and the app picks it up within 2 minutes |
| Codex shows *Session expired* | Run `codex` once |
| Codex shows the setup screen while you are signed in | You are signed in with an API key. Run `codex login` and choose **Sign in with ChatGPT** |
| Numbers say "retrying in …" | The service is rate limiting; the last numbers stay on screen and the app retries on its own |
| Launch at Login doesn't stick | Move the app into `/Applications` or `~/Applications` first |
| The app doesn't open at all | Follow the [first-launch steps](#2-first-launch-apple-could-not-verify-one-time-only) |

---

## Building from source

Needs the Swift 6.2 toolchain (Xcode 26 or later).

```bash
git clone https://github.com/rtoedz/menubar-ai-usage.git
cd menubar-ai-usage
swift build && .build/debug/AIUsageBar     # run a debug build
swift test                                 # unit tests
./make_app.sh                              # release "AI Usage.app" (ad-hoc signed)
./make_dmg.sh                              # .build-dmg/AIUsageBar-<version>.dmg
```

Install a build of your own with `ditto "AI Usage.app" "/Applications/AI Usage.app"`.

Regenerate the artwork:

```bash
swift scripts/generate_icon.swift && iconutil -c icns AppIcon.iconset -o Resources/AppIcon.icns
swift scripts/generate_dmg_background.swift
```

### Project structure

```
Sources/AIUsageBar/
  main.swift, AppDelegate.swift   status item, popover panel, debug hooks
  Core/        Provider (shared model), ProviderController (state, cache, history
               per account), UsageStore, UsageHistory (forecasts), Tokens, Pricing,
               Alerts, Formatting
  Providers/   Claude/ClaudeProvider + ClaudeIndexer
               Codex/CodexProvider + CodexIndexer
  UI/          PopoverView, OverviewTab, UsageTab, ModelsTab, SetupViews,
               Components, StatusTitle (menu bar title and icons)
Tests/AIUsageBarTests/              mapping, forecasts, pricing, alerts
scripts/                            icon and DMG background generators
```

### Debug flags

| Variable | Effect |
|---|---|
| `AUB_MOCK=1` | Sample data for both services; no network, no file writes |
| `AUB_MOCK_STATE=claude:expired,codex:missing` | Force a state per service: `missing`, `expired`, `apikey`, `error`, `ratelimited`, `high` (87%), `full` (100%) |
| `AUB_MOCK_ACCOUNTS=1` | Mock a second Claude account |
| `AUB_MOCK_LOCAL=1` | Mock Codex data as read from the session log |
| `AUB_PROVIDERS=claude,codex` | Enable only these services for this run |
| `AUB_RENDER=/path.png` | Render the popover to a PNG and quit; pick the tab with `AUB_TAB=overview\|claude\|codex\|models` |
| `AUB_DUMP=1` | Fetch once, print a summary (never tokens) and quit; `AUB_RENDER_TITLE=/path.png` also renders the menu bar title |
| `AUB_CODEX_OFFLINE=1` | Skip the Codex endpoint and use the session log |
| `AUB_ALERT_TEST=1` | Let sample data trigger the 80% / 95% alerts |
| `AUB_DATA_DIR=/path` | Use a separate data folder so test runs never touch real data |
| `AUB_DEBUG_POPOVER=1` | Show the popover in a normal window |
| `AUB_TEST_LOGIN=1` / `0` | Register / unregister the login item at launch |

Contributions are welcome: open an issue or a pull request.

---

## Not affiliated

AI Usage is an independent open-source project. It is not affiliated with,
endorsed by or sponsored by Anthropic or OpenAI. Claude, Claude Code, ChatGPT
and Codex are trademarks of their respective owners.

## License

MIT, see [LICENSE](LICENSE).
