# Hyperbolic product spec

This file describes how Hyperbolic behaves. Every statement comes from the code. Paths are relative to the repo root. Swift files live in `intervalwidget/`.

## 1. Purpose

Hyperbolic is a macOS timebox app that teaches you to estimate tasks. You give each task a planned length, run it against a countdown, and review it when the time is up. The core metric is planned time against actual time: `actual_seconds / 60 / planned_minutes`. The review screen shows this ratio for one task, the Today tab shows the mean for the day, and the MCP tool `estimate_accuracy` reports it for any date range.

## 2. Surfaces

The app has no Dock icon (`LSUIElement = YES`). It shows a notch panel on a screen edge and a menu bar item.

### Notch panel

| Item | Behavior | Code |
|---|---|---|
| Window | Borderless, non-activating `NSPanel` at level `.floating`, on all Spaces. It takes keyboard focus only while open. | `Notch/NotchPanel.swift`, `NotchPanel` |
| Position | Right screen edge by default, left as an option. The top of the panel sits 80 pt below the top of the visible frame. | `Notch/NotchController.swift`, `reposition()` |
| Shape | Black side notch with flared corners. | `Notch/SideNotchShape.swift`, `SideNotchShape` |
| Sizes | Pill 56 × 270 pt. Open content 340 × 560 pt. | `Notch/NotchMotion.swift`, `NotchLayout` |

The panel has two modes, `NotchMode.pill` and `NotchMode.open`. `NotchController.mode` picks one.

| State | When | What it shows |
|---|---|---|
| Collapsed (pill) | A task runs and the pointer is away. | Vertical progress bar and the time left. Under 10 minutes the text is `m:ss`, otherwise whole minutes such as `14m`. In overtime it shows `+m:ss over` in orange. `PillReadout` in `Notch/NotchRootView.swift`. |
| Hover (open) | A task runs and the pointer rests on the pill for about 0.1 s. | The full panel. It collapses about 0.3 s after the pointer leaves, unless a text field in the panel has focus. A click outside the panel collapses it at once. |
| Open | No task runs (idle or review). | The full panel, always. |

`NotchController.tick()` polls the pointer every 0.05 s. Activating the app, for example from the menu bar, calls `reveal()`, which shows the panel and holds it open for about 4 s.

### Tabs

`ContentView` in `ContentView.swift` hosts four tabs. `TabBar` draws them as icons at the bottom of the panel.

| Tab | View | Content |
|---|---|---|
| Now | `NextUpView`, `RunningView` or `ReviewView`, by `IntervalTimerManager.phase` | Idle: the next task and **Start**. Running: title, countdown, bar and run controls. Review: the review form. |
| Queue | `DayTimelineView` in `DayTimelineView.swift` | "Today's plan", the day-part status line and the day timeline. |
| Today | `TodayView` | Four tiles (Done, Focused, Over estimate, Not done) and the backlog. |
| Settings | `SettingsView` | Sync, launch at login, edge, screen, sounds, voice, volume, **Quit**. |

Tab rules, all in `ContentView.body`:

- The panel lands on Now when a task runs and on Queue otherwise. The landing tab is applied each time the panel opens or the phase changes. If you start a task from the Queue tab, you stay on Queue.
- The Now tab is disabled when the app is idle and the queue is empty.
- Review forces the Now tab and locks the tab bar.

### Menu bar item

`MenuBarExtra` in `intervalwidgetApp.swift`. The label is a timer icon with the time left while a task runs, and a plain timer icon otherwise. The menu holds **Show Notch** or **Hide Notch**, **Notch on Left Edge**, **Launch at Login**, the sync status line, **Sync now**, **Set sync token…** and **Quit**.

### Settings

`SettingsView` in `ContentView.swift`. Preferences are stored in `UserDefaults`.

| Setting | Key | Default |
|---|---|---|
| Notch on left edge | `notchEdge` | `right` |
| Show on (This Mac's screen, Follow the mouse, Main display, or one named display) | `notch.screen` | `builtin` |
| Start, Check-in and Time's up sounds | `sound.start`, `sound.checkin`, `sound.timeup` | Hero, Ping, Sosumi |
| Volume | `sound.volume` | 1.0 |
| Voice announcements, voice | `voice.enabled`, `voice.id` | on, best voice for the system language |
| Sync server | `syncServerURL` (no UI) | `https://timebox.tiostudios.com` |

## 3. Controls

All actions go through `IntervalTimerManager` (`IntervalTimerManager.swift`), which writes through `TaskStore` (`TaskStore.swift`). Every `TaskStore` write also sets `updated_at` and `dirty = 1`.

### Timeline (Queue tab)

UI code is `DayPlan` and `BlockView` in `DayTimelineView.swift`.

| Control | What it does | DB effect | Code |
|---|---|---|---|
| Click an empty spot at or after the current time | Opens an inline editor at that time, snapped to 5 min. **Enter** adds a 20 min task pinned there. **Esc** or a click elsewhere cancels. | `INSERT` with `status='queued'`, `planned_start`, `estimated_minutes = planned_minutes = 20` | `addToQueue` → `TaskStore.createEntry` |
| ▶︎ on a queued block | Starts that task. The button shows on hover and on the next-up block, and only when the app is idle. | Other running rows become `paused`. This row gets `status='running'`, `started_at`, `check_in_minutes=10`. | `startQueued` → `begin` → `TaskStore.startRun` |
| Drag a queued block | Moves it in 5 min steps. It cannot go before the earliest free time or past the window end. Pinned tasks in the way are pushed later. The timeline scrolls when the pointer nears its top or bottom. **Esc** cancels the drag. | `planned_start` of the moved task and of each pushed task | `DayLayout.dropped` → `plan` → `TaskStore.setPlannedStart` |
| Drag the bottom edge of a queued block | Resizes it in 5 min steps, minimum 5 min. Growth pushes later pinned tasks. | `estimated_minutes` and `planned_minutes` | `resize` → `editQueued` → `TaskStore.updateQueued` |
| Drag the bottom edge of the running block | Resizes the run in 5 min steps, minimum elapsed time plus 1 min. | `estimated_minutes` only | `resizeRun` → `TaskStore.resizeRun` |
| Double-click a queued block | Opens the editor with title, note and length chips (20, 30, 60, 90, 120 min). **Enter** saves, **Esc** cancels. | `title`, `comments`, `estimated_minutes`, `planned_minutes` | `editQueued` → `TaskStore.updateQueued` |
| Double-click, or right-click and choose **Requeue**, on a not-done or stopped block | Replaces the block with a new queued task of the same title and the original's planned length. It flows into the first free gap. The original is deleted, so its worked time disappears from the timeline and the stats, and the deletion syncs to every laptop. Both happen in one transaction. Done blocks have no Requeue (double-click does nothing, no menu entry), queued blocks open edit, running blocks do nothing. | original `deleted_at`, `updated_at`, `dirty=1`; new row `status='queued'`, `planned_start=NULL`, `planned_minutes` = original's | `requeue` → `TaskStore.requeue` |
| Right-click a queued block, **Delete** | Removes the task. | `deleted_at` (soft delete) | `removeFromQueue` → `TaskStore.archiveEntry` |
| Hover a block | Scrolls a title that does not fit. | none | `MarqueeText` |

### Now tab, idle

| Control | What it does | DB effect | Code |
|---|---|---|---|
| **Start** | Starts the next-up task, which is the earliest block of the plan. | Same as ▶︎ | `NextUpView` → `startQueued(nextQueued)` |

### Now tab, running

UI code is `RunningView` in `ContentView.swift`.

| Control | What it does | DB effect | Code |
|---|---|---|---|
| **Done** | Stops the clock and opens the review. | none until the review is saved | `finishEarly` |
| **−** and **+** | Change the extend amount by 5 min, between 5 and 60. The amount resets to 5 after each extend. | none | `ExtendControl` → `nudgeExtend` |
| **+N min** | Extends the timebox by N minutes and pushes later pinned tasks. In overtime or review the timebox becomes elapsed time, rounded up to a minute, plus N. | `estimated_minutes`, `extensions + 1` | `extend` → `TaskStore.extendRun` |
| **Stop** | Pauses the task and keeps its time. The app goes idle. The task shows on the timeline as a not-done block. The app has no resume control. | `status='paused'`, `actual_seconds = elapsed` | `cancel` → `TaskStore.pauseEntry` |
| **Didn't start** | Puts the task back in the queue and erases its time. | `status='queued'`, `started_at=NULL`, `finished_at=NULL`, `actual_seconds=0`, `backlog=0`, `planned_start` = next 5 min slot | `unstart` → `TaskStore.unstartRun` |

### Now tab, review

UI code is `ReviewView` in `ContentView.swift`. The header reads "Time's up" after a timeout and "Review" after **Done**. It shows `Planned Nm · Worked Nm · X.X×`.

| Control | Key | What it does | DB effect | Code |
|---|---|---|---|---|
| Note field | type, **Enter** | **Enter** runs the primary button. | saved with the review as `comments` | `reviewComment` |
| **Done · start next** (primary, when a queued task exists) | **Return** | Saves the task as done and starts the next-up task. | Review save, then the ▶︎ effect on the next task | `submitReview(finished: true, next: .queued)` |
| **Done** | **d**, or **Return** when no queued task exists | Saves the task as done. The app goes idle. | `status='done'`, `actual_seconds`, `comments`, `finished_at` | `submitReview` → `save` → `TaskStore.updateEntry` |
| **Keep going** | **k** | Returns to the run with the timebox unchanged. Past the timebox, the run is in overtime. | `extensions + 1`, `actual_seconds = elapsed` | `keepGoing` → `TaskStore.extendRun` |
| **−**, **+N min**, **+** | **+** extends | Same as in the running view. | same | `extend` |
| **Mark as not done** | **n** | Saves the task as not done. | `status='not_done'`, other fields as **Done** | `submitReview(finished: false)` |
| **Didn't start** | **u** | Same as in the running view. | same | `unstart` |
| **Pick the next one** list (below the buttons, when any choice exists) | | Saves the task as done, then starts the picked task. The list holds the queued tasks in plan order, then today's stopped (`paused`) and not-done tasks, never done ones. A queued pick starts as the ▶︎ effect. A stopped pick is requeued first (see the timeline), and the new row starts. | as **Done**, then as ▶︎ on the picked or new row | `nextChoices`, `submitReview(next:)` → `startQueued`, `startRequeued` |
| **Yes, count it** | | Answers "Were you still working?". Counts all elapsed time. | `actual_seconds = elapsed` | `resolveOvertime(stillWorking: true)` |
| **No, stopped at time's up** | | Counts the timebox only. | `actual_seconds = estimated_minutes × 60` | `resolveOvertime(stillWorking: false)` |

The letter keys work only when the note field has no focus and the "Were you still working?" question is not showing. They are handled by `.onKeyPress` in `ReviewView`. The app has no global shortcuts. Inside the panel, ⌘V, ⌘C, ⌘X and ⌘A work in text fields (`NotchPanel.performKeyEquivalent`).

### Today tab

| Control | What it does | DB effect | Code |
|---|---|---|---|
| "Add to backlog" field, **Enter** | Adds a 20 min backlog task. | `INSERT` with `status='queued'`, `backlog=1`, no `planned_start` | `addToBacklog` → `TaskStore.createEntry(backlog: true)` |
| **→ plan** | Moves a backlog task onto the plan, unpinned. | `backlog=0`, `planned_start=NULL` | `planBacklog` → `TaskStore.planBacklog` |
| Trash icon | Deletes a backlog task. | `deleted_at` | `removeFromBacklog` → `TaskStore.archiveEntry` |

### Settings tab and menu bar

| Control | What it does | Code |
|---|---|---|
| **Sync now** | Runs one push and pull. | `SyncClient.syncNow` |
| **Set sync token** | Opens a prompt and stores the token in the Keychain. An empty value turns sync off. A hex string of 32 or more characters on the clipboard is filled in. | `SyncTokenPrompt.show` |
| **Launch at login** | Registers or unregisters the login item. | `SMAppService.mainApp` |
| **Notch on left edge**, **Show on** | Move the panel. | `NotchController.edge`, `NotchController.screenPref` |
| Sound pickers, ▶︎ preview buttons, voice toggle and picker, volume slider | Set and preview sounds and voice. | `SoundPrefs`, `Voice` |
| **Show Notch** or **Hide Notch** (menu bar only) | Shows or hides the panel. | `NotchController.isShown` |
| **Quit** | Quits. If a task runs, its elapsed time is saved first. | `IntervalTimerManager.init` (terminate observer) → `TaskStore.saveProgress` |

## 4. Rules and invariants

| Rule | Where it is enforced |
|---|---|
| Nothing starts by itself. A task starts only from ▶︎, **Start** or **Done · start next**. | `IntervalTimerManager.begin` is private and its only caller is `startQueued`, which requires `phase == .idle`. |
| The app shows one running task. If the database holds several running rows, the one with the latest `started_at` stays and the others become `paused`. | `IntervalTimerManager.syncRunning`, `TaskStore.pauseRunning(except:)`, `TaskStore.startRun` |
| Unstarted tasks float forward in 5 min steps. A pinned task that the anchor passes gets a later `planned_start`, rounded up to 5 min, and pushes the pinned tasks behind it. Unpinned tasks have no stored time and are laid out from the anchor on each render. | `IntervalTimerManager.pushPins` → `DayLayout.pushedQueue`, `DayLayout.planned`. `pushPins` runs every 300 s, after every refresh and sync, and after extend or growth. It does not run during review. |
| The anchor is the latest of: the current time, the running task's end (or the current time rounded up to 5 min when idle), and the end of every finished block of the day. | `IntervalTimerManager.anchor`, `DayLayout.anchor` |
| Finished, stopped and running tasks never move. | The app writes `planned_start` only for queue items (`plan`). The MCP write tools reject rows whose status is not `queued` (`changeQueued` in `cloud/src/tools.ts`). |
| Nothing is placed in the past or onto a finished or running task. | App: `DayLayout.dropStart` clamps to `earliest`, the click handler ignores times before the current time, `pushPins` repairs pins that arrive by sync. Server: `place` in `cloud/src/tools.ts`. |
| Extending pushes later tasks down. | `extend`, `resizeRun` and `editQueued` call `pushPins` when the block grows. |
| Done blocks are solid green. The running block is also solid green. Not-done and stopped blocks have an orange outline. Queued blocks have a dashed gray outline. | `BlockView.shape` in `DayTimelineView.swift`, colors in `NotchTheme` |
| Durations are shown in minutes, never hours: `90m`, `120m`. Countdowns are `m:ss`. | `BlockView`, `TodayView`, `ReviewView`, `IntervalTimerManager.clock` |
| The default task length is 20 min. | `IntervalTimerManager.defaultTaskMinutes`, `minutes.default(20)` in `cloud/src/tools.ts` |
| The extend step defaults to 5 min and ranges from 5 to 60. | `IntervalTimerManager.extendMinutes`, `nudgeExtend` |
| A check-in fires every 10 min, counted from the end of the timebox. The bar shows one mark per check-in. | `IntervalTimerManager.defaultCheckIn`, `tick`, `barMarks` |
| When the timebox ends, the review opens and the clock keeps counting. The header shows `+m:ss over`. After **Keep going** past the timebox, the countdown counts up as `+m:ss` and the bar is full and orange. | `timeIsUp`, `enterReview(timedOut: true)`, `keepGoing`, `inOvertime` |
| The question "Were you still working?" appears when you save a timed-out review more than 15 min after the timebox ended. | `IntervalTimerManager.askStillWorkingAfter`, `submitReview` |
| The notch shows on the built-in screen by default. If the chosen screen is absent, it shows on the main display. "Follow the mouse" moves it after the pointer stays on another screen for 0.7 s. | `ScreenChoice.pick`, `ScreenDwell`, `NotchController.currentScreen` |
| The notch hides while another app is in true full screen on its screen: a layer-0 window covers the screen and the menu bar is not visible. The check runs every second and on each Space or app change. | `Notch/FullScreenDetector.swift`, `NotchController.updateFullScreen` |
| The panel sits below system menus. | `NotchPanel.init` sets `level = .floating`. |
| The timeline scale is 240 pt per hour, so 5 min is 20 pt. | `DayLayout.pointsPerHour` |
| The timeline window starts at the top of the hour that contains the current time minus 2 h. It ends at 08:00 tomorrow, or at 08:00 today when the current time is before 08:00. | `DayLayout.window` |
| A block is at least 20 pt tall (5 min). Queued blocks cannot be resized below 5 min. | `DayLayout.minBlockSeconds`, `DayLayout.resizedMinutes` |
| Empty time between 00:00 and 08:00 collapses into a 16 pt "Sleep" band. A gap collapses only if it is at least 15 min long and 10 min clear of any block. | `DayLayout.layout`, `sleepHours`, `minBand`, `margin` |
| Started blocks that overlap in time share the width in lanes. | `DayLayout.lanes` |

### Day parts

`DayLayout.dayParts` defines the day parts. The timeline draws them as a colored strip on the left. `DayLayout.status` builds the status line, for example `Morning block · 42m left · next: Lunch 12:00`. Outside all parts the line starts with `Night`.

| Part | Hours | Kind | Color |
|---|---|---|---|
| Breakfast | 08–09 | meal | orange |
| Morning | 09–12 | work | green |
| Lunch | 12–14 | meal | orange |
| Afternoon | 14–18 | work | green |
| Dinner | 18–20 | meal | orange |
| Evening | 20–24 | evening | blue |

## 5. Data model

The app keeps one SQLite file with one table. The app is sandboxed, so the path is:

`~/Library/Containers/tioocoo.intervalwidget/Data/Library/Application Support/IntervalWidget/intervals.sqlite`

The schema version is 7 (`PRAGMA user_version`). `TaskStore.open` creates and upgrades the file. The database runs in WAL mode.

| Column | Type | Meaning |
|---|---|---|
| `id` | TEXT, primary key | UUID string |
| `title` | TEXT | Task name |
| `planned_minutes` | INTEGER, nullable | The original plan. It is set when the task is created or edited while queued. Extending never changes it. A NULL value reads as `estimated_minutes`. |
| `estimated_minutes` | INTEGER | The timebox of the run. It equals the plan until the run is extended or resized. |
| `actual_seconds` | INTEGER | Time worked, including counted overtime. |
| `extensions` | INTEGER | Count of **+N min** and **Keep going** uses on the run. |
| `status` | TEXT | `queued`, `running`, `paused`, `done` or `not_done` |
| `comments` | TEXT | The note of a queued task, or the review note |
| `created_at`, `started_at`, `finished_at` | TEXT | ISO8601 UTC timestamps |
| `deleted_at` | TEXT, nullable | Soft delete. Task lists in the app and all MCP tools skip rows where it is set. |
| `planned_start` | TEXT, nullable | The time a queued task is pinned to. NULL means the task flows into the first free gap. |
| `backlog` | INTEGER | 1 marks a queued task that is parked in the backlog and is not on the plan. |
| `check_in_minutes` | INTEGER, nullable | Check-in interval of the run. NULL reads as 10. |
| `updated_at` | TEXT | ISO8601 UTC with milliseconds. Set on every write. It decides sync conflicts. |
| `dirty` | INTEGER | 1 means the row has a local change that is not pushed yet. Local only. |

The cloud table (`cloud/migrations/`) has the same columns without `dirty`, plus `synced_at`, the server-side pull cursor.

### Status transitions

```
(add) ──────────────► queued            addToQueue, addToBacklog (backlog=1), MCP add_task
queued ─────────────► running           ▶︎ / Start / Done · start next   TaskStore.startRun
running ────────────► paused            Stop, or another task starts    pauseEntry, pauseRunning
running ────────────► queued            Didn't start                    unstartRun
running | paused ───► done | not_done   review save                     updateEntry
paused | not_done ─► deleted_at set + new queued row   Requeue (done tasks can't be requeued)   TaskStore.requeue, MCP requeue_task
queued ─────────────► deleted_at set    Delete, trash, MCP delete_task  archiveEntry
```

`paused` is a final state in the app: nothing resumes a paused task. Requeue deletes the paused or not-done original and makes a new row. A paused task with time on it counts as "Not done" in the Today tiles.

## 6. Sync and cloud

Sync is optional. Without a token the app works on the local file only.

| Item | Value |
|---|---|
| Worker URL | `https://timebox.tiostudios.com` (`SyncSettings.defaultURL`, `cloud/wrangler.toml`) |
| Worker code | `cloud/src/index.ts` (routes, auth, `/api/tasks`), `cloud/src/live.ts` (`LiveHub`), `cloud/src/tools.ts` (MCP) |
| Storage | Cloudflare D1 database `hyperbolic` |
| Token in the app | macOS Keychain, generic password, service `Hyperbolic`, account `sync-token` (`SyncSettings.token`) |
| Token for scripts and agents | The file `~/.config/hyperbolic/sync-token`, read by `.claude/skills/verify/SKILL.md`. The app does not read this file. |
| Token on the server | Worker secret `HYPERBOLIC_TOKEN` |

Routes: `GET /health` is open. Every other route needs `Authorization: Bearer <token>`. `/<token>/mcp` accepts the token in the path instead.

### Push and pull

`SyncEngine.run` in `SyncClient.swift` does one round:

1. Push. It sends all rows with `dirty = 1` to `PUT /api/tasks`, 500 per request. Then it clears `dirty` on each row whose `updated_at` is unchanged.
2. Pull. It calls `GET /api/tasks?since=<cursor>` and applies the rows with `TaskStore.upsertRemote`. The cursor is the server's `now` from the previous pull, stored in `UserDefaults` as `syncLastPulledNow`.

Conflict rule: last write wins per row, by `updated_at`. Both sides replace a stored row only if the incoming `updated_at` is strictly greater (`UPSERT` in `cloud/src/index.ts`, `upsertRemote` in `TaskStore.swift`). Pulls include soft-deleted rows, so deletes reach every Mac.

`SyncClient` starts a round at launch, every 60 s, 2 s after any local write, 0.3 s after a live message, when the notch opens if the last round started more than 5 s ago, on **Sync now**, and before each review save. After each successful round it calls `IntervalTimerManager.syncRunning` and `refreshCompleted`.

### LiveHub

`LiveHub` is one Durable Object that holds a WebSocket per Mac. After a `PUT /api/tasks` that applies at least one row, and after every MCP write tool, it sends `{"type":"changed","at":"..."}` to all sockets. The message carries no data. The app then pulls.

`LiveChannel` in `LiveChannel.swift` connects to `wss://timebox.tiostudios.com/live` with the bearer header. It sends `ping` every 25 s, and a `pong` marks the channel live. It reconnects on wake and when the network returns, with a backoff of 1, 2, 5, 10, then 30 s. The sync line reads `ok 14:05 · live` while the channel is up.

### Cross-Mac behavior

All of this is in `IntervalTimerManager.syncRunning` and `TaskStore.updateEntry`.

- A task that runs on one Mac shows as running on every Mac, with the same countdown. If its timebox has passed, the other Mac opens the review.
- When a run is finished, stopped or returned to the queue on one Mac, the other Mac ends its local run or closes its open review. It writes nothing.
- A review save for a row that is already finished does not change status or time. A note that the row does not contain yet is appended after a `---` line.
- A running task survives a relaunch. The app restores it from the row at launch.

## 7. MCP for agents

The Worker serves MCP at `POST https://timebox.tiostudios.com/mcp` with the bearer header, or at `POST https://timebox.tiostudios.com/<token>/mcp`. The transport is stateless Streamable HTTP with JSON responses. Tools are registered in `createServer` in `cloud/src/tools.ts`. Soft-deleted rows are hidden from every tool.

| Tool | Args | Effect |
|---|---|---|
| `list_tasks` | `from?`, `to?` (YYYY-MM-DD), `status?`, `search?`, `limit?` (1–500, default 50), `tz?` | Lists tasks, latest first. A task's date is its finish time, else start time, else creation time. |
| `day_summary` | `date`, `tz?` | Focus minutes, done and not-done counts, and the tasks of one local day. Backlog tasks are left out. |
| `estimate_accuracy` | `from?`, `to?`, `tz?` | Planned against actual for done tasks, default the last 7 days. Returns `ratio` per task, `mean_ratio` and the extension figures. |
| `get_queue` | none | Running, paused and queued tasks, in that order. Backlog tasks are left out. |
| `run_sql` | `sql` | One `SELECT` or `WITH` statement on `tasks`, at most 500 rows. |
| `add_task` | `title` (1–200 chars), `minutes` (5–480, default 20), `planned_start?`, `backlog?` (default false), `tz?` | Inserts a queued task with `planned_minutes = estimated_minutes = minutes`. Returns the row. |
| `requeue_task` | `id`, `minutes?` (5–480, default the original's planned length) | Puts a paused or not_done task back on the plan: inserts a new queued task with the same title and no `planned_start`, so it flows into the first free gap, and soft-deletes the original (`deleted_at` set, its worked time is dropped) in the same `db.batch`. The original must still be unchanged (`updated_at` check), else `task changed meanwhile` and nothing is written. Done, running, queued and deleted tasks return an error. Returns the new row. |
| `move_task` | `id`, `planned_start`, `tz?` | Pins a queued task to a start time. A backlog task moves onto the plan. |
| `plan_task` | `id` | Moves a backlog task onto the plan, unpinned. |
| `update_task` | `id`, `title?`, `minutes?` | Renames a queued task, changes its planned length, or both. |
| `delete_task` | `id` | Soft-deletes a queued task. |

Rules for the write tools:

- `requeue_task` is the one write tool that takes a non-queued task (paused or not_done only), and it deletes the original.
- Only queued tasks can change (except through `requeue_task`). Any other status returns `finished or running tasks can't be changed`.
- `planned_start` is ISO8601 with an offset, such as `2026-12-13T15:30:00+01:00` or `2026-12-13T14:30:00Z`, or `HH:mm` for today in `tz`. An ISO time without an offset is rejected.
- `tz` is an IANA zone and defaults to `Europe/Madrid`.
- A `planned_start` more than 1 minute in the past returns `can't place in the past`.
- A `planned_start` inside a started task's span moves to that task's end, rounded up to 5 min. The result carries a `note` that says where the task went.
- A backlog task takes no `planned_start`.
- Each write sets `updated_at` to server time, so it wins the conflict rule and reaches every Mac through `LiveHub`.

How an agent does common jobs:

- To add a task at a time, call `add_task` with `planned_start`. To add it to the first free gap, omit `planned_start`.
- To park an idea, call `add_task` with `backlog: true`. To schedule it, call `plan_task` (unpinned) or `move_task` (pinned).
- To move a task, read its `id` from `get_queue`, then call `move_task`.
- To start, finish or stop a task, use the app. No tool changes a started task.

`mcp/` holds a separate local server over the SQLite file. It opens the file read-only and has the five read tools only (`mcp/src/tools.ts`).

## 8. Voice and sounds

`IntervalTimerManager.beep` plays a sound and then speaks. `SoundPrefs.play` stops any sound that is still playing and returns the sound's duration. `Voice.say` cancels any pending speech and starts speaking 0.15 s after the sound ends, so the voice never talks over the ping.

| Event | Sound (default) | Voice | Fired by |
|---|---|---|---|
| A task starts | Hero | "20 minutes. Go." (the task's length) | `begin` |
| Check-in, every 10 min counted from the end | Ping | "10 minutes left" | `tick` |
| Check-in in overtime, every 10 min | Ping | "10 minutes over" | `overtimeTick` |
| The timebox ends | Sosumi | "Time's up." | `timeIsUp` |

Sounds are the system sounds in `/System/Library/Sounds`, or "None". Sound and voice share the volume slider, which is relative to the Mac's output volume. Settings shows "Mac sound is muted" when the output is muted. **Didn't start** and a remote finish stop the voice.

## 9. Where to change things

| To change | Edit |
|---|---|
| Default task length, extend step, check-in interval, the 15 min question, length chips | Constants at the top of `IntervalTimerManager` |
| Run, review, overtime and extend logic | `IntervalTimerManager.swift` |
| Now, Today and Settings screens, buttons, review shortcuts, tab order | `ContentView.swift` |
| Timeline look, block colors, drag, resize, inline editor | `DayTimelineView.swift` |
| Timeline scale, window, snapping, push-down, day parts, sleep band | `DayLayout.swift` |
| Schema, SQL, status transitions | `TaskStore.swift`, plus a file in `cloud/migrations/`, `CLIENT_COLS` and `parseTask` in `cloud/src/index.ts`, and `SyncRow` |
| Notch size, colors, animation | `Notch/NotchMotion.swift` (`NotchLayout`, `NotchTheme`, `NotchMotion`) |
| Hover timing, position, screen choice, full-screen hiding | `Notch/NotchController.swift`, `Notch/ScreenChoice.swift`, `Notch/FullScreenDetector.swift` |
| Window level and key handling | `Notch/NotchPanel.swift` |
| Menu bar items | `intervalwidgetApp.swift` |
| Sounds and voice | `SoundPrefs`, `Voice` and `beep` in `IntervalTimerManager.swift` |
| Sync timing, server URL, token storage | `SyncClient.swift`, `SyncTokenPrompt.swift` |
| Live push | `LiveChannel.swift`, `cloud/src/live.ts` |
| MCP tools and placement rules | `cloud/src/tools.ts` |

### Build

Requires macOS 26 and Xcode 26. Always pass a `-derivedDataPath` under `/private/tmp`.

```sh
xcodebuild -project intervalwidget.xcodeproj -scheme intervalwidget -configuration Release \
	-derivedDataPath /private/tmp/hyperbolic-build build
```

The product is `/private/tmp/hyperbolic-build/Build/Products/Release/Hyperbolic.app`.

### Install

Only the engineering lead installs, and never while a task runs. Workers do not launch or install the app, because it uses the real task database.

```sh
cp -R /private/tmp/hyperbolic-build/Build/Products/Release/Hyperbolic.app /Applications/
open /Applications/Hyperbolic.app
```

### Test

```sh
sh scripts/test-taskstore.sh
cd cloud && npm ci && npm test && npm run typecheck
cd mcp && npm ci && npm test
```

`scripts/test-taskstore.sh` compiles the store, sync, timer and layout sources with `scripts/test-taskstore.swift` and runs each mode against a temporary database. The modes are `roundtrip`, `migrate`, `migrate3` to `migrate7`, `overtime`, `backlog`, `sync`, `runs`, `crossmac`, `unstart` and `live`. The script then runs `scripts/test-daylayout.swift`, `scripts/test-screenchoice.swift` and `scripts/test-fullscreen.swift`.

The cloud tests run in workerd with a local D1 and no network (`cloud/test/`). Deploy steps are in `cloud/README.md`.
