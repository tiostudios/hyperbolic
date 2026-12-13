//
//  ContentView.swift
//  intervalwidget
//
//  Created by Anh-Truc Lam on 05.04.26.
//

import SwiftUI

// MARK: - Root

struct ContentView: View {
    @Bindable var timerManager: IntervalTimerManager
    @State private var selectedTab: Tab = .now

    enum Tab: String, CaseIterable {
        case now   = "Now"
        case queue = "Queue"

        var icon: String {
            switch self {
            case .now:   return "timer"
            case .queue: return "list.bullet"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            TabBar(selected: $selectedTab, locked: timerManager.isRunning || timerManager.phase == .review)
                .notchReveal(0)
            Divider().overlay(Color.white.opacity(0.08))

            Group {
                switch selectedTab {
                case .now:   NowView(timerManager: timerManager, selectedTab: $selectedTab)
                case .queue: QueueView(timerManager: timerManager, selectedTab: $selectedTab)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .notchReveal(1)
        }
        .frame(width: NotchLayout.contentSize.width, height: NotchLayout.contentSize.height)
        .preferredColorScheme(.dark)
        .tint(NotchTheme.accent)
        .onChange(of: timerManager.phase) { _, phase in
            if phase == .running || phase == .review {
                selectedTab = .now
            }
        }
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
                    VStack(spacing: 3) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 13, weight: .medium))
                        Text(tab.rawValue)
                            .font(.system(size: 10, weight: .medium))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .foregroundStyle(selected == tab ? NotchTheme.accent : NotchTheme.dim)
                    .background(selected == tab ? NotchTheme.accent.opacity(0.08) : Color.clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(locked && selected != tab ? 0.35 : 1)
            }
        }
        .background(NotchTheme.card)
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }
}

// MARK: - Now View

struct NowView: View {
    @Bindable var timerManager: IntervalTimerManager
    @Binding var selectedTab: ContentView.Tab

    var body: some View {
        switch timerManager.phase {
        case .idle:    NowIdleView(timerManager: timerManager, selectedTab: $selectedTab)
        case .running: NowRunningView(timerManager: timerManager)
        case .review:  NowReviewView(timerManager: timerManager)
        }
    }
}

// MARK: - Now: Idle

struct NowIdleView: View {
    @Bindable var timerManager: IntervalTimerManager
    @Binding var selectedTab: ContentView.Tab

    private let intervalCounts = Array(1...20)
    private let durationOptions = [5, 10, 15, 20, 30, 45, 60]

    var body: some View {
        VStack(spacing: 14) {
            if timerManager.loadedFromQueue {
                HStack {
                    Button {
                        timerManager.backToQueue()
                        selectedTab = .queue
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 10, weight: .semibold))
                            Text("Queue")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(NotchTheme.accent)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("Task")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(NotchTheme.dim)
                TextField("What are you working on? (optional)", text: $timerManager.taskName)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .padding(8)
                    .background(NotchTheme.card, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(NotchTheme.cardStroke, lineWidth: 0.5))
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("Duration")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(NotchTheme.dim)
                HStack(spacing: 8) {
                    Picker("", selection: $timerManager.intervalCount) {
                        ForEach(intervalCounts, id: \.self) { n in
                            Text("\(n)×").tag(n)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity)

                    Picker("", selection: $timerManager.intervalDurationMinutes) {
                        ForEach(durationOptions, id: \.self) { min in
                            Text("\(min) min").tag(min)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity)

                    Text("= \(formatTotal(timerManager.totalMinutes))")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(NotchTheme.accent)
                        .frame(minWidth: 44, alignment: .trailing)
                }
            }

            Button {
                timerManager.start()
            } label: {
                HStack {
                    Image(systemName: "play.fill")
                    Text("Start").fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(NotchTheme.accent, in: RoundedRectangle(cornerRadius: 9))
                .foregroundStyle(.black)
            }
            .buttonStyle(.plain)
            Spacer()
        }
        .padding(16)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func formatTotal(_ minutes: Int) -> String {
        if minutes < 60 { return "\(minutes)m" }
        let h = minutes / 60; let m = minutes % 60
        return m > 0 ? "\(h)h\(m)m" : "\(h)h"
    }
}

// MARK: - Now: Running

struct NowRunningView: View {
    @Bindable var timerManager: IntervalTimerManager

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text(timerManager.taskName.isEmpty ? "In progress…" : timerManager.taskName)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                    .foregroundStyle(timerManager.taskName.isEmpty ? NotchTheme.dim : Color.white)
                Spacer()
                Text("\(timerManager.intervalsCompleted + 1)/\(timerManager.totalIntervals)")
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(NotchTheme.accent.opacity(0.15), in: Capsule())
                    .foregroundStyle(NotchTheme.accent)
            }

            ProgressBarView(
                progress: timerManager.intervalProgress,
                label: timerManager.formattedCountdown,
                color: NotchTheme.accent,
                height: 36
            )

            VStack(spacing: 4) {
                HStack {
                    Text("Total remaining")
                        .font(.system(size: 10)).foregroundStyle(NotchTheme.dim)
                    Spacer()
                    Text(timerManager.formattedTotalRemaining)
                        .font(.system(size: 10, design: .monospaced)).foregroundStyle(NotchTheme.dim)
                }
                ThinProgressBar(progress: timerManager.overallProgress, color: NotchTheme.accent)
            }

            HStack(spacing: 8) {
                Button { timerManager.cancel() } label: {
                    Text("Cancel")
                        .font(.system(size: 11))
                        .foregroundStyle(NotchTheme.dim)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(NotchTheme.card, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(NotchTheme.cardStroke, lineWidth: 0.5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    timerManager.finishEarly()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                        Text("Done").fontWeight(.semibold)
                    }
                    .font(.system(size: 11))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(NotchTheme.accent, in: RoundedRectangle(cornerRadius: 8))
                    .foregroundStyle(.black)
                }
                .buttonStyle(.plain)
                .contentShape(Rectangle())
            }
            Spacer()
        }
        .padding(16)
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

// MARK: - Now: Review

struct NowReviewView: View {
    @Bindable var timerManager: IntervalTimerManager

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(NotchTheme.accent)
                    .font(.system(size: 18))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Time's up!")
                        .font(.system(size: 14, weight: .semibold))
                    if !timerManager.taskName.isEmpty {
                        Text(timerManager.taskName)
                            .font(.system(size: 11))
                            .foregroundStyle(NotchTheme.dim)
                            .lineLimit(1)
                    }
                }
                Spacer()
            }

            Divider()

            // Extend option
            HStack(spacing: 8) {
                Image(systemName: "plus.circle")
                    .font(.system(size: 13))
                    .foregroundStyle(NotchTheme.accent)
                Text("Extend")
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                Picker("", selection: $timerManager.extendCount) {
                    ForEach(1...10, id: \.self) { n in
                        Text("\(n)×").tag(n)
                    }
                }
                .labelsHidden()
                .frame(width: 52)
                Button {
                    timerManager.extend()
                } label: {
                    Text("Go")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(NotchTheme.accent, in: RoundedRectangle(cornerRadius: 6))
                        .foregroundStyle(.black)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Divider()

            HStack {
                Text("Finished?")
                    .font(.system(size: 12)).foregroundStyle(NotchTheme.dim)
                Spacer()
                Picker("", selection: $timerManager.reviewDidFinish) {
                    Text("Yes").tag(true)
                    Text("No").tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 110)
            }

            TextField("Quick note… (optional)", text: $timerManager.reviewComment)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .padding(8)
                .background(NotchTheme.card, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(NotchTheme.cardStroke, lineWidth: 0.5))

            if let error = timerManager.saveError {
                Text(error).font(.system(size: 10)).foregroundStyle(Color.red)
            }

            HStack(spacing: 8) {
                Button { timerManager.skipReview() } label: {
                    Text("Skip")
                        .font(.system(size: 12))
                        .foregroundStyle(NotchTheme.dim)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(NotchTheme.card, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(NotchTheme.cardStroke, lineWidth: 0.5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    timerManager.submitReview()
                } label: {
                    Group {
                        if timerManager.isSaving {
                            ProgressView().controlSize(.small)
                        } else {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.up.circle.fill")
                                Text("Save").fontWeight(.semibold)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(NotchTheme.accent, in: RoundedRectangle(cornerRadius: 8))
                    .foregroundStyle(.black)
                }
                .buttonStyle(.plain)
                .disabled(timerManager.isSaving)
            }
            Spacer()
        }
        .padding(16)
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

// MARK: - Queue View (pending + completed today)

struct QueueView: View {
    @Bindable var timerManager: IntervalTimerManager
    @Binding var selectedTab: ContentView.Tab
    @State private var expandedTaskId: UUID? = nil

    var body: some View {
        VStack(spacing: 0) {
            // Stats ribbon
            HStack(spacing: 8) {
                StatPill(
                    label: "Worked",
                    value: formatSeconds(timerManager.totalSecondsWorked),
                    color: NotchTheme.accent
                )
                StatPill(
                    label: "Done",
                    value: "\(timerManager.finishedCount)/\(timerManager.reviewedToday.count)",
                    color: NotchTheme.accent
                )
                StatPill(
                    label: "Budget",
                    value: formatMinutes(timerManager.totalBudgetMinutes),
                    color: .white
                )
            }
            .padding(10)
            .background(NotchTheme.card)

            Divider()

            // Add task input
            HStack(spacing: 8) {
                TextField("Add a task…", text: $timerManager.newQueueName)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .onSubmit { timerManager.addToQueue() }

                Picker("", selection: $timerManager.newQueueEstimate) {
                    ForEach(1...20, id: \.self) { n in
                        Text("\(n)×").tag(n)
                    }
                }
                .labelsHidden()
                .frame(width: 52)
                .help("Estimated intervals (\(timerManager.intervalDurationMinutes) min each)")

                Button { timerManager.addToQueue() } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(
                            timerManager.newQueueName.trimmingCharacters(in: .whitespaces).isEmpty
                                ? NotchTheme.dim.opacity(0.3)
                                : NotchTheme.accent
                        )
                }
                .buttonStyle(.plain)
                .disabled(timerManager.newQueueName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            if !timerManager.newQueueName.isEmpty {
                HStack {
                    Spacer()
                    Text("\(timerManager.newQueueEstimate) × \(timerManager.intervalDurationMinutes) min = \(timerManager.newQueueEstimate * timerManager.intervalDurationMinutes) min")
                        .font(.system(size: 10)).foregroundStyle(NotchTheme.dim)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
            }

            Divider()

            // Combined list: pending queue + completed today
            ScrollView {
                VStack(spacing: 4) {
                    // Cancelled tasks — shown as revisit items
                    ForEach(timerManager.pausedToday) { entry in
                        PausedRow(entry: entry, onResume: {
                            timerManager.restartPartial(entry)
                            selectedTab = .now
                        }, onDelete: {
                            timerManager.deleteCompleted(entry: entry)
                        })
                    }

                    // Pending tasks
                    ForEach(timerManager.queue) { task in
                        QueueRow(
                            task: task,
                            intervalDurationMinutes: timerManager.intervalDurationMinutes,
                            isExpanded: expandedTaskId == task.id,
                            onTap: {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    expandedTaskId = expandedTaskId == task.id ? nil : task.id
                                }
                            },
                            onLoad: {
                                timerManager.loadFromQueue(task)
                                selectedTab = .now
                            },
                            onDelete: {
                                timerManager.removeFromQueue(id: task.id)
                            }
                        )
                    }

                    // Completed today
                    if !timerManager.reviewedToday.isEmpty {
                        HStack {
                            Text("COMPLETED TODAY")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(NotchTheme.dim.opacity(0.6))
                            VStack { Divider() }
                        }
                        .padding(.top, timerManager.queue.isEmpty && timerManager.pausedToday.isEmpty ? 0 : 8)
                        .padding(.bottom, 2)


                        ForEach(timerManager.reviewedToday) { entry in
                            CompletedRow(entry: entry, onRestart: {
                                timerManager.restartPartial(entry)
                                selectedTab = .now
                            }, onDelete: {
                                timerManager.deleteCompleted(entry: entry)
                            })
                        }
                    }

                    // Empty state
                    if timerManager.queue.isEmpty && timerManager.pausedToday.isEmpty && timerManager.reviewedToday.isEmpty {
                        VStack(spacing: 6) {
                            Image(systemName: "tray")
                                .font(.system(size: 22))
                                .foregroundStyle(NotchTheme.dim.opacity(0.4))
                            Text("Brain dump your tasks here")
                                .font(.system(size: 12))
                                .foregroundStyle(NotchTheme.dim)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                    }
                }
                .padding(10)
            }
            .frame(maxHeight: .infinity)
        }
        .onAppear { timerManager.refreshCompleted() }
    }

    private func formatSeconds(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)s" }
        let m = seconds / 60; let s = seconds % 60
        if m < 60 { return s > 0 ? "\(m)m \(s)s" : "\(m)m" }
        let h = m / 60; let rm = m % 60
        return rm > 0 ? "\(h)h \(rm)m" : "\(h)h"
    }

    private func formatMinutes(_ minutes: Int) -> String {
        if minutes < 60 { return "\(minutes)m" }
        let h = minutes / 60; let m = minutes % 60
        return m > 0 ? "\(h)h \(m)m" : "\(h)h"
    }
}

// MARK: - Queue Row (pending)

struct QueueRow: View {
    let task: QueueTask
    let intervalDurationMinutes: Int
    let isExpanded: Bool
    let onTap: () -> Void
    let onLoad: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Circle()
                    .fill(Color.orange.opacity(0.5))
                    .frame(width: 7, height: 7)

                VStack(alignment: .leading, spacing: 2) {
                    Text(task.name)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(isExpanded ? nil : 1)
                    Text("\(task.estimateIntervals)× · \(task.estimateIntervals * intervalDurationMinutes) min")
                        .font(.system(size: 10))
                        .foregroundStyle(NotchTheme.dim)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9))
                    .foregroundStyle(NotchTheme.dim.opacity(0.5))
            }
            .contentShape(Rectangle())
            .onTapGesture { onTap() }

            if isExpanded {
                Divider()
                    .padding(.vertical, 6)

                HStack(spacing: 8) {
                    Button { onLoad() } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.right.circle.fill")
                                .font(.system(size: 10))
                            Text("Load")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(NotchTheme.accent.opacity(0.12), in: Capsule())
                        .foregroundStyle(NotchTheme.accent)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Button { onDelete() } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "trash")
                                .font(.system(size: 9))
                            Text("Delete")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .foregroundStyle(Color.red.opacity(0.7))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(NotchTheme.card, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(NotchTheme.cardStroke, lineWidth: 0.5))
    }
}

// MARK: - Paused Row (shown in queue section — task was started then stopped)

struct PausedRow: View {
    let entry: NotionService.HistoryEntry
    let onResume: () -> Void
    let onDelete: () -> Void
    @State private var isExpanded: Bool = false

    private func formatWorked(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)s" }
        let m = seconds / 60; let s = seconds % 60
        return s > 0 ? "\(m)m \(s)s" : "\(m)m"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "pause.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.yellow)

                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.task)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(isExpanded ? nil : 1)
                    HStack(spacing: 4) {
                        Text("Paused")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Color.yellow)
                        if entry.actualSeconds > 0 {
                            Text("· \(formatWorked(entry.actualSeconds)) done")
                                .font(.system(size: 10))
                                .foregroundStyle(NotchTheme.dim)
                        }
                        if entry.remainingMinutes > 0 {
                            Text("· \(entry.remainingMinutes)m left")
                                .font(.system(size: 10))
                                .foregroundStyle(NotchTheme.dim)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9))
                    .foregroundStyle(NotchTheme.dim.opacity(0.5))
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.2)) { isExpanded.toggle() }
            }

            if isExpanded {
                Divider().padding(.vertical, 6)
                HStack(spacing: 8) {
                    Button { onResume() } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "play.circle.fill")
                                .font(.system(size: 10))
                            Text("Resume")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(NotchTheme.accent.opacity(0.12), in: Capsule())
                        .foregroundStyle(NotchTheme.accent)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Button { onDelete() } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "trash")
                                .font(.system(size: 9))
                            Text("Delete")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .foregroundStyle(Color.red.opacity(0.7))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(NotchTheme.card, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(NotchTheme.cardStroke, lineWidth: 0.5))
    }
}

// MARK: - Completed Row

struct CompletedRow: View {
    let entry: NotionService.HistoryEntry
    let onRestart: () -> Void
    let onDelete: () -> Void
    @State private var isExpanded: Bool = false

    private var timeString: String {
        if let started = entry.startedAt {
            let f = DateFormatter(); f.dateFormat = "HH:mm"
            return f.string(from: started)
        }
        return "Not started"
    }

    private func formatWorked(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)s" }
        let m = seconds / 60; let s = seconds % 60
        if m < 60 { return s > 0 ? "\(m)m \(s)s" : "\(m)m" }
        let h = m / 60; let rm = m % 60
        return rm > 0 ? "\(h)h \(rm)m" : "\(h)h"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Circle()
                    .fill(entry.finished ? NotchTheme.accent : Color.orange)
                    .frame(width: 7, height: 7)

                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.task)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(isExpanded ? nil : 1)
                    HStack(spacing: 4) {
                        Text(timeString)
                            .font(.system(size: 10)).foregroundStyle(NotchTheme.dim)
                        Text("·").foregroundStyle(NotchTheme.dim.opacity(0.5))
                        Text("\(formatWorked(entry.actualSeconds)) worked")
                            .font(.system(size: 10)).foregroundStyle(NotchTheme.dim)
                        if !entry.finished && entry.remainingMinutes > 0 {
                            Text("· \(entry.remainingMinutes)m left")
                                .font(.system(size: 10)).foregroundStyle(Color.orange)
                        }
                        if !entry.comments.isEmpty {
                            Image(systemName: "bubble.left")
                                .font(.system(size: 8))
                                .foregroundStyle(NotchTheme.dim.opacity(0.4))
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if entry.finished {
                    Text("Done")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(NotchTheme.accent.opacity(0.12), in: Capsule())
                        .foregroundStyle(NotchTheme.accent)
                }

                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9))
                    .foregroundStyle(NotchTheme.dim.opacity(0.5))
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.2)) { isExpanded.toggle() }
            }

            if isExpanded {
                Divider().padding(.vertical, 6)

                if !entry.comments.isEmpty {
                    Text(entry.comments)
                        .font(.system(size: 11))
                        .foregroundStyle(NotchTheme.dim)
                        .padding(.bottom, 6)
                }

                HStack(spacing: 8) {
                    if !entry.finished {
                        Button { onRestart() } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.counterclockwise")
                                    .font(.system(size: 9))
                                Text("Restart")
                                    .font(.system(size: 10, weight: .medium))
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.orange.opacity(0.12), in: Capsule())
                            .foregroundStyle(Color.orange)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer()

                    Button { onDelete() } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "trash")
                                .font(.system(size: 9))
                            Text("Delete")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .foregroundStyle(Color.red.opacity(0.7))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Shared Components

struct ProgressBarView: View {
    var progress: Double
    var label: String
    var color: Color = NotchTheme.accent
    var height: CGFloat = 28

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 7)
                    .fill(NotchTheme.card)
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(NotchTheme.cardStroke, lineWidth: 0.5))
                if progress > 0 {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(color.opacity(0.7))
                        .frame(width: geo.size.width * progress)
                        .animation(.linear(duration: 1), value: progress)
                }
                Text(label)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: height)
            }
}

struct ThinProgressBar: View {
    var progress: Double
    var color: Color = NotchTheme.accent

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3).fill(color.opacity(0.12))
                RoundedRectangle(cornerRadius: 3)
                    .fill(color.opacity(0.45))
                    .frame(width: geo.size.width * max(progress, 0))
                    .animation(.linear(duration: 1), value: progress)
            }
        }
        .frame(height: 5)
    }
}

struct StatPill: View {
    let label: String
    let value: String
    let color: Color

    var body: some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .foregroundStyle(color)
            Text(label)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(NotchTheme.dim)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(color.opacity(0.18), lineWidth: 0.5))
    }
}

#Preview {
    ContentView(timerManager: IntervalTimerManager())
}
