# Antigravity Pulse (`io.github.layolayo.omantigravity`)

![Antigravity Pulse preview](preview.png)

An Omarchy-native shell bar widget and panel that connects directly to Omarchy's built-in `omarchy-agent-usage-update` collector (`~/.local/state/omarchy/agents/usage/agy.json`) and layers on real-time Cloud Status (503 server capacity & turn latency tracking), opt-in network probes, and desktop alert notifications.

## Background & Credits
Inspired by [asdfsnlr/omantigravity](https://github.com/asdfsnlr/omantigravity), this plugin is a **clean-room rebuild from scratch** (zero original code carried over) designed natively around Omarchy's current shell plugin architecture:
- **Zero duplicate `agy` CLI polling** — watches Omarchy's native `agy.json` live via QML `FileView` instead of spawning `agy -p /usage` on a timer.
- **Native Omarchy standards** — built on `BarWidget` / `KeyboardPanel`, `Commons.Color`, `Style.duration`, `Text.PlainText`, and `Commons.Translations` (`i18n/`).
- **Hardened local telemetry** — strict fd-chain binary verification, FIFO/symlink resistance, 1 MiB bounded log tail reads, SSRF host allowlisting, and zero trace leakage.

## Features
- **Live Quota & Today's Activity:** Reads 5-hour and weekly limits, reset countdowns (click to toggle exact local reset time), and today's prompt/session/token counts straight from Omarchy's `agy.json`.
- **Cloud Status:** Parses local Antigravity CLI logs (`~/.gemini/antigravity-cli/log/cli-*.log`) to surface Google 503 capacity errors and live turn latency.
- **Opt-In Network Probes (`PROBES: OFF` by default):** 1-click toggle for ICMP ping and HTTPS TTFB probes to `daily-cloudcode-pa.googleapis.com` via root-owned verified binary file descriptors.
- **At-a-Glance Bar Indicator & Notifications:** Pin `Lowest`, `5-Hour`, or `Weekly` quota to the bar with urgent/warning states and coalesced `notify-send` desktop alerts.

## Dependencies
- **Omarchy Quattro** (`omarchy-shell` / Quickshell) with the built-in `omarchy-agent-usage-update` collector producing `~/.local/state/omarchy/agents/usage/agy.json`.
- **Python 3** (`/usr/bin/python3`, standard library only — no third-party `pip` packages) for `scripts/check_latency.py`.
- **Optional — Desktop notifications:** `libnotify` (`/usr/bin/notify-send`).
- **Optional — Active network probes (disabled by default):** `iputils` (`/usr/bin/ping`) and `curl` (`/usr/bin/curl`).

## Installation
```bash
omarchy plugin add https://github.com/layolayo/omarchy-antigravity.git --enable
```
Or manually:
```bash
git clone https://github.com/layolayo/omarchy-antigravity.git ~/.config/omarchy/plugins/io.github.layolayo.omantigravity
omarchy plugin validate ~/.config/omarchy/plugins/io.github.layolayo.omantigravity
omarchy bar put io.github.layolayo.omantigravity --section right
```

## Removal
```bash
omarchy plugin remove io.github.layolayo.omantigravity
```
Or manually remove the widget from your bar and delete the plugin directory:
```bash
omarchy bar remove io.github.layolayo.omantigravity
rm -rf ~/.config/omarchy/plugins/io.github.layolayo.omantigravity
```

## Verification
```bash
omarchy plugin validate ~/.config/omarchy/plugins/io.github.layolayo.omantigravity
python3 scripts/test_security.py
```

## Licence
MIT — see [LICENSE](LICENSE).
