//
//  ContentView.swift
//  intervalwidget
//
//  Created by Anh-Truc Lam on 05.04.26.
//

import SwiftUI
import ServiceManagement

// MARK: - Root

struct ContentView: View {
    @Bindable var timerManager: IntervalTimerManager
    let sync: SyncClient
    let controller: NotchController
    @State private var selectedTab: Tab = .now
    @Environment(\.notchExpanded) private var open

    enum Tab: String, CaseIterable {
        case now = "Now", queue = "Queue", today = "Today", settings = "Settings"

        var icon: String {
            switch self {
            case .now: "timer"
            case .queue: "tray.full"
            case .today: "chart.bar.xaxis"
            case .settings: "gearshape"
            }
        }
    }

    var body: some View {
        // Review stays on Now until saved.
        let tab = timerManager.phase == .review ? Tab.now : selectedTab
        VStack(spacing: 0) {
            Group {
                switch tab {
                case .now:
                    switch timerManager.phase {
                    case .idle:    StartView(timerManager: timerManager)
                    case .running: RunningView(timerManager: timerManager)
                    case .review:  ReviewView(timerManager: timerManager)
                    }
                case .queue: QueueView(timerManager: timerManager)
                case .today: TodayView(timerManager: timerManager)
                case .settings: SettingsView(sync: sync, controller: controller)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .notchReveal(1)

            Divider().overlay(Color.white.opacity(0.08))
            TabBar(selected: $selectedTab, locked: timerManager.phase == .review)
                .notchReveal(0)
        }
        .frame(width: NotchLayout.contentSize.width, height: NotchLayout.contentSize.height)
        .preferredColorScheme(.dark)
        .tint(NotchTheme.accent)
        // Opening always lands on Now.
        .onChange(of: timerManager.phase) { _, _ in selectedTab = .now }
        .onChange(of: open) { _, _ in selectedTab = .now }
    }
}

// MARK: - Tab Bar

struct TabBar: View {
    @Binding var selected: ContentView.Tab
    let locked: Bool

    var body: some View {
        HStack(spacing: 0) {
            ForEach(ContentView.Tab.allCases, id: \.self) { tab in
                Button {
                    if !locked { selected = tab }
                } label: {
                    Image(systemName: tab.icon).font(.system(size: 15, weight: .medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .foregroundStyle(selected == tab ? NotchTheme.accent : NotchTheme.dim)
                    .background(selected == tab ? NotchTheme.accent.opacity(0.08) : Color.clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(tab.rawValue)
                .opacity(locked && selected != tab ? 0.35 : 1)
            }
        }
        .background(NotchTheme.card)
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }
}

// MARK: - Shared bits

private extension View {
    func field() -> some View {
        self.textFieldStyle(.plain)
            .font(.system(size: 14))
            .padding(.horizontal, 12).frame(height: 38)
            .background(Color(white: 0.10), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(white: 0.2), lineWidth: 1))
    }
}

private func caption(_ s: String) -> some View {
    Text(s.uppercased()).font(.system(size: 11, weight: .semibold)).tracking(0.8).foregroundStyle(NotchTheme.dim)
}

private struct Pill: View {
    let title: String
    var selected = false
    var dashed = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: selected ? .bold : .semibold))
                .frame(maxWidth: .infinity).frame(height: 32)
                .foregroundStyle(selected ? Color(red: 0.02, green: 0.08, blue: 0.05) : Color(white: 0.93))
                .background(selected ? NotchTheme.accent : Color(white: 0.10), in: Capsule())
                .overlay(Capsule().stroke(style: StrokeStyle(lineWidth: 1, dash: dashed ? [3, 3] : [])).foregroundStyle(selected ? .clear : Color(white: 0.25)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct Action: View {
    let title: String
    var subtitle: String? = nil
    var icon: String? = nil
    var primary = false
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 1) {
                HStack(spacing: 5) {
                    if let icon { Image(systemName: icon).font(.system(size: 12, weight: .bold)) }
                    Text(title).font(.system(size: 14, weight: primary ? .bold : .semibold)).lineLimit(1)
                }
                if let subtitle { Text(subtitle).font(.system(size: 10.5)).lineLimit(1).opacity(0.8) }
            }
            .frame(maxWidth: .infinity).frame(minHeight: 40)
            .padding(.horizontal, 6)
            .foregroundStyle(primary ? Color(red: 0.02, green: 0.08, blue: 0.05) : .white)
            .background(primary ? NotchTheme.accent : Color(white: 0.10), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(primary ? .clear : Color(white: 0.2), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1)
    }
}

/// Time left in the current block as separate rounded segments (1 min each; 2 min over 60 min, 5 min over 120, capped at
/// `maxSegments`). Lit = left, empties from the end (right, or top when `vertical`). Check-ins show as a wider gap.
struct SegmentBar: View {
    let timer: IntervalTimerManager
    var vertical = false
    var thickness: CGFloat = 22
    var maxSegments = 60
    var gap: CGFloat = 3
    var checkInGap: CGFloat = 7

    var body: some View {
        let sec = timer.blockSecondsTotal, left = timer.barLeft
        let unit = sec > 7200 ? 300.0 : sec > 3600 ? 120.0 : 60.0
        let n = min(max(Int((sec / unit).rounded(.up)), 1), maxSegments)
        let wide = Set(timer.barMarks.map { Int(($0 * Double(n)).rounded()) })
        let gapBefore = { (i: Int) in i == 0 ? 0 : wide.contains(i) ? checkInGap : gap }
        let gaps = (0..<n).reduce(0) { $0 + gapBefore($1) }
        GeometryReader { g in
            let seg = max(((vertical ? g.size.height : g.size.width) - gaps) / CGFloat(n), 1)
            let order = vertical ? Array((0..<n).reversed()) : Array(0..<n) // vertical: segment 0 sits at the bottom
            let cells = ForEach(order, id: \.self) { i in
                let fill = min(max(left * Double(n) - Double(i), 0), 1)
                let shape = RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                shape.fill(Color(white: 0.15))
                    .overlay(alignment: vertical ? .bottom : .leading) {
                        shape.fill(NotchTheme.accent)
                            .frame(width: vertical ? nil : seg * fill, height: vertical ? seg * fill : nil)
                            .animation(.linear(duration: 1), value: fill)
                    }
                    .clipShape(shape)
                    .frame(width: vertical ? thickness : seg, height: vertical ? seg : thickness)
                    .padding(vertical ? .bottom : .leading, gapBefore(i))
            }
            if vertical { VStack(spacing: 0) { cells } } else { HStack(spacing: 0) { cells } }
        }
        .frame(width: vertical ? thickness : nil, height: vertical ? nil : thickness)
    }
}

/// Big Doto remaining time with the block length small and grey beside it; SF Mono if Doto did not load.
struct BlockReadout: View {
    let timer: IntervalTimerManager
    static let hasDoto = NSFont(name: "Doto", size: 12) != nil

    var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: 6) {
            Text(timer.formattedRemaining)
                .font(Self.hasDoto ? .custom("Doto", size: 56).weight(.bold) : .system(size: 52, weight: .bold, design: .monospaced))
            Text("/ \(timer.formattedBlock)").font(.system(size: 16)).foregroundStyle(.secondary)
        }
        .lineLimit(1).minimumScaleFactor(0.5)
    }
}

private func fmt(_ minutes: Int) -> String {
    if minutes < 60 { return "\(minutes)m" }
    let h = minutes / 60, m = minutes % 60
    return m > 0 ? "\(h)h \(m)m" : "\(h)h"
}

/// Quick-add confirmation line.
private struct AddedNote: View {
    let timerManager: IntervalTimerManager
    var body: some View {
        if let n = timerManager.addedNote {
            Text(n).font(.system(size: 11)).foregroundStyle(NotchTheme.accent).transition(.opacity)
        }
    }
}

// MARK: - Now: Start

struct StartView: View {
    @Bindable var timerManager: IntervalTimerManager
    @State private var custom = false
    @State private var customText = ""

    var body: some View {
        let t = timerManager
        VStack(alignment: .leading, spacing: 12) {
            caption("New timebox")
            TextField("What's next?", text: $timerManager.taskName)
                .field()
                .onSubmit { t.start() }

            HStack(spacing: 6) {
                ForEach(IntervalTimerManager.durations, id: \.self) { m in
                    Pill(title: "\(m)m", selected: !custom && t.durationMinutes == m) { custom = false; t.durationMinutes = m }
                }
                Pill(title: "Custom", selected: custom, dashed: true) { custom = true; customText = "\(t.durationMinutes)" }
                    .frame(maxWidth: 70)
            }
            if custom {
                HStack {
                    TextField("minutes", text: $customText).field().frame(width: 90)
                        .onChange(of: customText) { _, v in if let n = Int(v), n > 0 { t.durationMinutes = min(n, 600) } }
                    Text("min").foregroundStyle(NotchTheme.dim).font(.system(size: 13))
                }
            }

            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Check-in every").font(.system(size: 13))
                    Text("Back to 10m for each new task").font(.system(size: 10)).foregroundStyle(NotchTheme.dim)
                }
                Spacer()
                Picker("", selection: $timerManager.checkInMinutes) {
                    ForEach(IntervalTimerManager.checkInOptions, id: \.self) { Text("\($0)m").tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 130)
            }

            HStack(spacing: 8) {
                Action(title: "Start \(fmt(t.durationMinutes))", subtitle: "Enter", primary: true) { t.start() }
                    .frame(maxWidth: .infinity)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .onAppear { custom = !IntervalTimerManager.durations.contains(t.durationMinutes); customText = "\(t.durationMinutes)" }
    }
}

// MARK: - Now: Running

struct RunningView: View {
    @Bindable var timerManager: IntervalTimerManager

    var body: some View {
        let t = timerManager
        VStack(spacing: 12) {
            Text(t.taskName).font(.system(size: 19, weight: .semibold)).lineLimit(2).multilineTextAlignment(.center)
            BlockReadout(timer: t)
            SegmentBar(timer: t)
            Spacer(minLength: 0)

            HStack(spacing: 8) {
                Action(title: "Done", icon: "checkmark", primary: true) { t.finishEarly() }.frame(maxWidth: .infinity)
                Action(title: "+30") { t.extend() }.frame(width: 64)
                Action(title: "Stop") { t.cancel() }.frame(width: 64)
            }
        }
        .padding(16)
    }
}

// MARK: - Now: Review

struct ReviewView: View {
    @Bindable var timerManager: IntervalTimerManager
    @FocusState private var noteFocused: Bool
    @FocusState private var rootFocused: Bool

    var body: some View {
        let t = timerManager
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                caption(t.timedOut ? "Time's up" : "Review")
                Text(t.taskName).font(.system(size: 19, weight: .semibold)).lineLimit(2)
                Text("\(t.estimatedTotalSeconds / 60) min planned · \(t.actualSecondsWorked / 60) min worked")
                    .font(.system(size: 12)).foregroundStyle(NotchTheme.dim)
            }

            HStack(spacing: 6) {
                Pill(title: "Done (D)", selected: t.reviewDidFinish) { t.reviewDidFinish = true }
                Pill(title: "Not yet (N)", selected: !t.reviewDidFinish) { t.reviewDidFinish = false }
                Pill(title: "+30 min") { t.extend() }
            }
            if !t.reviewDidFinish {
                Toggle("Park in queue", isOn: $timerManager.reviewPark)
                    .toggleStyle(.checkbox).font(.system(size: 12))
            }

            TextField("A few words on what got done", text: $timerManager.reviewComment)
                .field().focused($noteFocused)
                .onSubmit { save(false) }

            if let e = t.saveError { Text(e).font(.system(size: 10)).foregroundStyle(.red) }

            HStack(spacing: 8) {
                Action(title: "Save & close", disabled: t.isSaving) { save(false) }
                if let next = t.queue.first {
                    Action(title: "Save & start next", subtitle: "\(next.name) · \(next.minutes)m", primary: true, disabled: t.isSaving) { save(true) }
                        .frame(maxWidth: .infinity)
                }
            }
            Text("Stays open until you save. Enter saves.").font(.system(size: 11)).foregroundStyle(NotchTheme.dim)
            Spacer(minLength: 0)
        }
        .padding(16)
        .focusable().focusEffectDisabled().focused($rootFocused)
        .onAppear { rootFocused = true }
        .onKeyPress(phases: .down) { press in
            guard !noteFocused else { return .ignored } // letters belong to the note field
            switch press.characters.lowercased() {
            case "d": t.reviewDidFinish = true
            case "n": t.reviewDidFinish = false
            case "\r": save(false)
            default: return .ignored
            }
            return .handled
        }
    }

    private func save(_ next: Bool) { if !timerManager.isSaving { timerManager.submitReview(startNext: next) } }
}

// MARK: - Queue

struct QueueView: View {
    @Bindable var timerManager: IntervalTimerManager

    var body: some View {
        let t = timerManager
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Queue").font(.system(size: 19, weight: .semibold))
                Spacer()
                Text("\(fmt(t.plannedMinutes)) planned").font(.system(size: 11)).foregroundStyle(NotchTheme.dim)
            }
            HStack(spacing: 6) {
                TextField("Brain dump a task, press Enter", text: $timerManager.newQueueName).field()
                    .onSubmit { t.addFromQueueField() }
                Button {
                    let d = IntervalTimerManager.durations
                    t.newQueueMinutes = d[((d.firstIndex(of: t.newQueueMinutes) ?? -1) + 1) % d.count]
                } label: {
                    Text("\(t.newQueueMinutes)m").font(.system(size: 13, weight: .semibold))
                        .frame(width: 52, height: 38)
                        .background(Color(white: 0.10), in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(white: 0.2), lineWidth: 1))
                }.buttonStyle(.plain).help("Tap to change the duration")
            }
            AddedNote(timerManager: t)

            ScrollView {
                VStack(spacing: 0) {
                    ForEach(t.pausedToday) { e in
                        Row(icon: "arrow.counterclockwise", tint: true, title: e.task,
                            sub: "Paused · \(e.actualMinutes)m worked · \(e.remainingMinutes)m left", label: "Resume",
                            go: { t.resume(e) }, delete: { t.deleteCompleted(entry: e) })
                    }
                    ForEach(t.queue) { q in
                        Row(icon: "play.fill", tint: false, title: q.name, sub: nil, label: "\(q.minutes)m",
                            go: { t.startQueued(q) }, delete: { t.removeFromQueue(id: q.id) })
                    }
                    if t.queue.isEmpty && t.pausedToday.isEmpty {
                        Text("Nothing waiting.").font(.system(size: 12)).foregroundStyle(NotchTheme.dim).padding(.top, 24)
                    }
                }
            }
        }
        .padding(16)
        .onAppear { t.refreshCompleted() }
        .animation(.easeInOut(duration: 0.15), value: t.addedNote)
    }

    private struct Row: View {
        let icon: String, tint: Bool, title: String, sub: String?, label: String
        let go: () -> Void, delete: () -> Void

        var body: some View {
            HStack(spacing: 10) {
                Button(action: go) {
                    Image(systemName: icon).font(.system(size: 12, weight: .bold))
                        .frame(width: 34, height: 34)
                        .foregroundStyle(tint ? NotchTheme.accent : Color(red: 0.02, green: 0.08, blue: 0.05))
                        .background(tint ? NotchTheme.accent.opacity(0.15) : NotchTheme.accent, in: Circle())
                        .contentShape(Circle())
                }.buttonStyle(.plain).help(tint ? "Resume" : "Start")
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 13)).lineLimit(1)
                    if let sub { Text(sub).font(.system(size: 10.5)).foregroundStyle(NotchTheme.dim).lineLimit(1) }
                }
                Spacer(minLength: 4)
                Text(label).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint ? NotchTheme.accent : .white.opacity(0.85))
                Button(action: delete) {
                    Image(systemName: "trash").font(.system(size: 11)).foregroundStyle(Color.red.opacity(0.7)).contentShape(Rectangle())
                }.buttonStyle(.plain).help("Delete")
            }
            .padding(.vertical, 7)
            .overlay(alignment: .bottom) { Divider().overlay(Color.white.opacity(0.07)) }
        }
    }
}

// MARK: - Today (KPIs only)

struct TodayView: View {
    @Bindable var timerManager: IntervalTimerManager

    var body: some View {
        let t = timerManager
        let over = t.overEstimate
        VStack(alignment: .leading, spacing: 10) {
            caption("Today")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                Tile(value: "\(t.doneCount)", label: "Done", color: NotchTheme.accent)
                Tile(value: t.focusedSeconds < 60 ? "0m" : fmt(t.focusedSeconds / 60), label: "Focused", color: .white)
                Tile(value: over.map { String(format: "%.1f×", $0) } ?? "–", label: "Over estimate",
                     color: (over ?? 0) > 1 ? NotchTheme.warn : .white)
                Tile(value: "\(t.notDoneCount)", label: "Not done", color: .white)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .onAppear { t.refreshCompleted() }
    }

    private struct Tile: View {
        let value: String, label: String, color: Color
        var body: some View {
            VStack(alignment: .leading, spacing: 2) {
                Text(value).font(.system(size: 28, weight: .bold)).foregroundStyle(color).minimumScaleFactor(0.6).lineLimit(1)
                Text(label).font(.system(size: 12)).foregroundStyle(NotchTheme.dim)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 14))
        }
    }
}

// MARK: - Settings (the menu bar icon can hide behind the camera notch)

struct SettingsView: View {
    let sync: SyncClient
    @Bindable var controller: NotchController
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            caption("Settings")
            Text("Sync: \(sync.status)").font(.system(size: 12)).foregroundStyle(NotchTheme.dim).lineLimit(2)
            HStack(spacing: 8) {
                Action(title: "Sync now") { Task { await sync.syncNow() } }
                Action(title: "Set sync token") { if SyncTokenPrompt.show() { Task { await sync.syncNow() } } }
            }
            Toggle("Launch at login", isOn: Binding(
                get: { launchAtLogin },
                set: { on in
                    if on { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
                    launchAtLogin = SMAppService.mainApp.status == .enabled
                }
            ))
            Toggle("Notch on left edge", isOn: Binding(
                get: { controller.edge == .left },
                set: { controller.edge = $0 ? .left : .right }
            ))
            Spacer(minLength: 0)
            Action(title: "Quit") { NSApplication.shared.terminate(nil) }
        }
        .toggleStyle(.checkbox).font(.system(size: 13))
        .padding(16)
    }
}
