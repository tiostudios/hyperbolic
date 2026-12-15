# Hyperbolic

A timebox app for macOS that teaches you to estimate tasks. It lives in a black notch on the side of your screen. You plan tasks on a day timeline, start one with ▶︎, watch the countdown, then review it as done or not done. The app compares planned time with actual time.

![Hyperbolic notch with a running timebox](docs/hero.png)

[PRODUCT.md](PRODUCT.md) is the full spec: every control, rule, the data model, sync and the MCP tools.

## What it does

- Side notch on the right screen edge, or the left. While a task runs, it collapses to a pill with a progress bar and the time left. Hover to open it.
- Day timeline: click to add a task, drag to move it, drag the bottom edge to resize it.
- Review at the end of each timebox, with overtime, extend and a note.
- Backlog for tasks that are not on the plan.
- Menu bar item with the time left, show or hide, sync and quit.
- Tasks are stored in a local SQLite file. With a sync token, they also sync through a Cloudflare Worker to your other Macs.
- Any MCP client can read the tasks and add, move, plan, update or delete unstarted ones.

## Build

Requires macOS 26 and Xcode 26.

```sh
xcodebuild -project intervalwidget.xcodeproj -scheme intervalwidget -configuration Release \
	-derivedDataPath /private/tmp/hyperbolic-build build
```

Install, test and deploy steps are in [PRODUCT.md](PRODUCT.md#9-where-to-change-things) and [cloud/README.md](cloud/README.md).

## Layout

- `intervalwidget/` is the macOS app (SwiftUI).
- `cloud/` is the Cloudflare Worker: sync API, live push and the MCP server.
- `mcp/` is a local read-only MCP server over the SQLite file.
- `scripts/` holds the Swift tests.

## Credits

The notch panel, motion and shape are adapted from [Codenotch](https://github.com/vinzdg/codenotch) by Vinz, MIT licensed. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
