# Hyperbolic

A timeboxing app for macOS that lives in a black notch on the side of your screen. Hover the notch to start a task with a time budget, watch the ring count down, then mark it done or not done. Your tasks stay on your Mac in a local SQLite file, and any AI assistant that speaks MCP can read them.

![Hyperbolic notch with a running timebox](docs/hero.png)

## What it does

- Side notch, pinned to the right screen edge (left is a menu option). Collapsed, it shows the ring and time left of the running task. Hover to unfold.
- Start a task with an estimate, queue the next ones, review each when the time is up.
- Today's list of finished tasks.
- Menu bar item: show or hide the notch, switch edge, launch at login, quit.
- Everything is stored locally. No account, no cloud.

## Build and install

Requires macOS 26 and Xcode 26.

```sh
xcodebuild -project intervalwidget.xcodeproj -scheme intervalwidget -configuration Release -derivedDataPath build
cp -R build/Build/Products/Release/Hyperbolic.app /Applications/
open /Applications/Hyperbolic.app
```

Data file: `~/Library/Containers/tioocoo.intervalwidget/Data/Library/Application Support/IntervalWidget/intervals.sqlite`

## Ask your AI about your tasks

`mcp/` holds a read-only MCP server with five tools: `list_tasks`, `day_summary`, `estimate_accuracy`, `get_queue` and `run_sql` (SELECT only). It runs locally over stdio, or over HTTP behind a token for remote assistants. See [mcp/README.md](mcp/README.md) for setup, the always-on LaunchAgent and the Cloudflare Tunnel.

## Credits

The notch panel, motion and shape are adapted from [Codenotch](https://github.com/vinzdg/codenotch) by Vinz, MIT licensed. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
