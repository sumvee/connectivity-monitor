# Connectivity Monitor

A zero-dependency macOS menu bar tool that monitors internet connectivity and logs outages. Single Swift file, no frameworks beyond AppKit/Foundation.

## What it does

Every 10 seconds it runs three checks in parallel, each probing a different layer of connectivity:

| Check | Target | Tells you |
|-------|--------|-----------|
| Ping | `1.1.1.1` (ICMP) | Raw IP connectivity — is the line up at all? |
| DNS | resolve `example.com` | Resolver health — is DNS broken while IP works? |
| HTTP | `https://www.gstatic.com/generate_204` | Real-world reachability — can you actually browse? |

The menu bar icon is **shape-coded** (not color-coded):

- **✓** — UP: HTTP works, internet is fine
- **⚠︎** — DEGRADED: ping or DNS works but web requests fail (e.g. DNS outage, captive portal, upstream issue)
- **✕** — DOWN: all three checks fail

Clicking the icon shows per-check latency, how long the current state has held, and an outage counter with total downtime for this run.

## Usage

```bash
# Menu bar app — stop with the Quit menu item or Ctrl+C in the terminal
./connectivity-monitor

# One-shot check printed to stdout; exit code 1 if DOWN (handy for scripts)
./connectivity-monitor --check-once
```

## Outage log

Every state transition is appended to `~/Library/Logs/connectivity-monitor.log` with a timestamp, per-check detail, and how long the previous state lasted. An hourly heartbeat line is also written so you can tell "no outages" apart from "monitor not running":

```
2026-07-20 07:41:03  --- monitor started (interval 10s) ---
2026-07-20 07:41:03  UP  [ping ok(8.700 ms) dns ok(1 ms) http ok(39 ms)]
2026-07-20 08:41:05  heartbeat: still UP  (360 checks, 0 outages in last 1h 0m)
2026-07-20 09:54:17  DOWN  [ping FAIL(no reply) dns FAIL(resolve failed) http FAIL(unreachable)]  — was UP for 2h 13m
2026-07-20 09:55:02  UP  [ping ok(9.1 ms) dns ok(3 ms) http ok(41 ms)]  — was DOWN for 45s
```

This makes it useful as evidence when arguing with an ISP about flaky service. "Open Log" in the menu opens the file directly.

## Building

Requires the Xcode Command Line Tools (`swiftc`). After editing the source:

```bash
swiftc -O ConnectivityMonitor.swift -o connectivity-monitor
```

You can also run it uncompiled with `swift ConnectivityMonitor.swift` (slower startup).

## Configuration

There is no config file — tweak the constants in the source and recompile:

- Check interval: `checkInterval` in `AppDelegate` (default 10s)
- Heartbeat interval: `heartbeatInterval` in `AppDelegate` (default 1h)
- Ping host / DNS name / HTTP URL: constants at the top of `Checker`
- Log location: `OutageLog.path`

## Running 24/7 (optional)

The tool is designed for manual runs, but to log around the clock you can install it as a LaunchAgent so it starts at login. Create `~/Library/LaunchAgents/com.sumitvig.connectivity-monitor.plist`:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.sumitvig.connectivity-monitor</string>
    <key>ProgramArguments</key>
    <array>
        <string>/path/to/connectivity-monitor/connectivity-monitor</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
</dict>
</plist>
```

Then load it with:

```bash
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.sumitvig.connectivity-monitor.plist
```

And to remove it:

```bash
launchctl bootout gui/$(id -u)/com.sumitvig.connectivity-monitor
```
