//
//  IntervalTimerManager.swift
//  intervalwidget
//
//  Created by Anh-Truc Lam on 05.04.26.
//

import Foundation
import AppKit
import Observation

// MARK: - Queue Task

struct QueueTask: Identifiable, Codable {
    let id: UUID
    var name: String
    var minutes: Int
    var taskId: String?

    init(id: UUID = UUID(), name: String, minutes: Int = 30, taskId: String? = nil) {
        self.id = id
        self.name = name
        self.minutes = minutes
        self.taskId = taskId
    }
}

// MARK: - Timer Manager

@Observable
final class IntervalTimerManager {

    enum Phase {
        case idle
        case running
        case review
    }

    static let durations = [30, 60, 90, 120]
    static let checkInOptions = [5, 10, 15]
    static let extendMinutes = 30
    static let promptSeconds = 10
    static let defaultCheckIn = 10

    // MARK: - State

    var phase: Phase = .idle

    // Start screen
    var taskName: String = ""
    /// Timebox length; the last used value stays selected.
    var durationMinutes: Int = {
        let v = UserDefaults.standard.integer(forKey: "lastDuration")
        return v > 0 ? v : 60
    }()
    /// Per task; goes back to 10 whenever a task starts.
    var checkInMinutes: Int = IntervalTimerManager.defaultCheckIn

    // Queue
    var queue: [QueueTask] = []
    var newQueueName: String = ""
    var newQueueMinutes: Int = 30
    /// Tiny confirmation after a quick add; clears itself.
    var addedNote: String? = nil

    // Today (from local store)
    var completedToday: [HistoryEntry] = []

    // Running state
    var totalSecondsRemaining: Int = 0
    var estimatedTotalSeconds: Int = 0
    var secondsUntilCheckIn: Int = 0
    var checkInPrompt: Bool = false

    // task row for the active task
    var activeTaskId: String? = nil
    // Detects races between the async create and cancel/done
    private var currentSessionId: UUID? = nil

    private var startedAt: Date? = nil
    private var priorSeconds = 0          // worked before this session (resumed tasks)
    private var endsAt = Date()
    private var nextCheckInAt = Date()
    private var promptUntil = Date()
    private var checkInEvery = 600
    private var noteTimer: Timer?
    var actualSecondsWorked: Int = 0

    // Review
    var reviewDidFinish: Bool = true
    var reviewPark: Bool = false
    var reviewComment: String = ""
    var timedOut: Bool = true
    var isSaving: Bool = false
    var saveError: String? = nil

    private var ticker: Timer?

    /// False until the launch restore has looked at the store; Start waits for it.
    private var restored = false

    init() {
        Task { await restoreRunning() }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            // Row stays 'running' so the next launch resumes it.
            MainActor.assumeIsolated {
                guard let self, self.phase != .idle, let id = self.activeTaskId else { return }
                try? TaskStore.saveProgress(taskId: id, actualSeconds: self.elapsed())
            }
        }
    }

    /// Newest 'running' row = the task the app was killed under: resume it (or review it if its time ran out).
    /// Any other 'running' rows are orphans and get paused.
    private func restoreRunning() async {
        let rows = (try? TaskStore.fetchRunning()) ?? []
        for orphan in rows.dropFirst() {
            let worked = orphan.startedAt.map { min(Int(Date().timeIntervalSince($0)), orphan.estimatedMinutes * 60) } ?? 0
            try? await TaskStore.pauseEntry(taskId: orphan.id, actualSeconds: max(worked, 0))
        }
        await MainActor.run {
            defer { restored = true; refreshCompleted() }
            guard phase == .idle, let row = rows.first, let started = row.startedAt else { return }
            let now = Date()
            let planned = row.estimatedMinutes * 60
            taskName = row.title
            activeTaskId = row.id
            priorSeconds = 0
            startedAt = started
            checkInEvery = Self.defaultCheckIn * 60
            estimatedTotalSeconds = planned
            endsAt = started.addingTimeInterval(TimeInterval(planned))
            nextCheckInAt = now.addingTimeInterval(TimeInterval(checkInEvery))
            currentSessionId = UUID()
            if endsAt <= now {
                enterReview(timedOut: true)
                actualSecondsWorked = planned
            } else {
                totalSecondsRemaining = Int(ceil(endsAt.timeIntervalSince(now)))
                phase = .running
                startTicking()
            }
        }
    }

    // MARK: - Computed

    var isRunning: Bool { phase == .running }

    /// Share of the timebox used, 0...1.
    var progress: Double {
        guard estimatedTotalSeconds > 0 else { return 0 }
        return min(max(1 - Double(totalSecondsRemaining) / Double(estimatedTotalSeconds), 0), 1)
    }

    var formattedRemaining: String {
        let s = totalSecondsRemaining
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }

    var checkInMinutesRunning: Int { checkInEvery / 60 }
    var minutesUntilCheckIn: Int { (secondsUntilCheckIn + 59) / 60 }

    // MARK: - Stats (Today tab)

    /// Entries that went through review, not the one running now.
    var reviewedToday: [HistoryEntry] {
        completedToday.filter { !$0.isPaused && $0.id != activeTaskId && ($0.finished || $0.actualSeconds > 0) }
    }
    var pausedToday: [HistoryEntry] { completedToday.filter { $0.isPaused } }
    var doneCount: Int { reviewedToday.filter(\.finished).count }
    var notDoneCount: Int { reviewedToday.count - doneCount }
    var focusedSeconds: Int { completedToday.filter { $0.id != activeTaskId }.reduce(0) { $0 + $1.actualSeconds } }
    /// Mean actual/estimate over reviewed tasks.
    var overEstimate: Double? {
        let r = reviewedToday.filter { $0.estimatedMinutes > 0 && $0.actualSeconds > 0 }
        guard !r.isEmpty else { return nil }
        return r.reduce(0.0) { $0 + Double($1.actualSeconds) / 60 / Double($1.estimatedMinutes) } / Double(r.count)
    }
    var plannedMinutes: Int {
        queue.reduce(0) { $0 + $1.minutes } + pausedToday.reduce(0) { $0 + $1.remainingMinutes }
    }

    // MARK: - Start

    func start() {
        UserDefaults.standard.set(durationMinutes, forKey: "lastDuration")
        begin(name: taskName, minutes: durationMinutes, taskId: nil, prior: 0)
    }

    func startQueued(_ task: QueueTask) {
        guard phase == .idle else { return }
        queue.removeAll { $0.id == task.id }
        begin(name: task.name, minutes: task.minutes, taskId: task.taskId, prior: 0)
    }

    func resume(_ entry: HistoryEntry) {
        begin(name: entry.task, minutes: max(entry.remainingMinutes, 5), taskId: entry.id, prior: entry.actualSeconds)
    }

    private func begin(name: String, minutes: Int, taskId: String?, prior: Int) {
        guard phase == .idle, restored else { return }  // never a second running row
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let title = trimmed.isEmpty ? "Untitled" : trimmed
        taskName = title
        reviewComment = ""; reviewDidFinish = true; reviewPark = false; saveError = nil
        activeTaskId = taskId
        priorSeconds = prior

        let now = Date()
        startedAt = now
        checkInEvery = checkInMinutes * 60
        checkInMinutes = Self.defaultCheckIn
        estimatedTotalSeconds = minutes * 60
        totalSecondsRemaining = estimatedTotalSeconds
        endsAt = now.addingTimeInterval(TimeInterval(estimatedTotalSeconds))
        nextCheckInAt = now.addingTimeInterval(TimeInterval(checkInEvery))
        secondsUntilCheckIn = checkInEvery
        checkInPrompt = false
        phase = .running
        startTicking()

        let sid = UUID()
        currentSessionId = sid
        Task {
            do {
                if let taskId {
                    try await TaskStore.markStarted(taskId: taskId)
                } else {
                    let pageId = try await TaskStore.createEntry(task: title, estimatedMinutes: minutes)
                    await MainActor.run {
                        if self.currentSessionId == sid {
                            self.activeTaskId = pageId
                        } else {
                            Task { try? await TaskStore.archiveEntry(taskId: pageId) }
                        }
                    }
                }
            } catch {
                print("Task store sync failed: \(error)")
            }
        }
    }

    // MARK: - Running

    private func elapsed() -> Int {
        priorSeconds + (startedAt.map { Int(Date().timeIntervalSince($0)) } ?? 0)
    }

    private func tick() {
        let now = Date()
        totalSecondsRemaining = max(0, Int(ceil(endsAt.timeIntervalSince(now))))
        if totalSecondsRemaining == 0 { timeIsUp(); return }
        secondsUntilCheckIn = max(0, Int(ceil(nextCheckInAt.timeIntervalSince(now))))
        if now >= nextCheckInAt {
            beep()
            checkInPrompt = true
            promptUntil = now.addingTimeInterval(TimeInterval(Self.promptSeconds))
            nextCheckInAt = now.addingTimeInterval(TimeInterval(checkInEvery))
        }
        if checkInPrompt && now >= promptUntil { checkInPrompt = false }
    }

    func dismissCheckIn() { checkInPrompt = false }

    private func timeIsUp() {
        beep()
        enterReview(timedOut: true)
    }

    func finishEarly() { enterReview(timedOut: false) }

    private func enterReview(timedOut: Bool) {
        actualSecondsWorked = elapsed()
        stopTicking()
        checkInPrompt = false
        self.timedOut = timedOut
        reviewDidFinish = true
        reviewPark = false
        phase = .review
    }

    /// +30 min, from the running view or from review.
    func extend() {
        let now = Date()
        let fromReview = phase == .review
        let extra = Self.extendMinutes * 60
        if fromReview {
            endsAt = now.addingTimeInterval(TimeInterval(extra))
            estimatedTotalSeconds = (startedAt.map { Int(now.timeIntervalSince($0)) } ?? 0) + extra
            nextCheckInAt = now.addingTimeInterval(TimeInterval(checkInEvery))
        } else {
            endsAt = endsAt.addingTimeInterval(TimeInterval(extra))
            estimatedTotalSeconds += extra
        }
        totalSecondsRemaining = max(0, Int(ceil(endsAt.timeIntervalSince(now))))
        phase = .running
        startTicking()
    }

    /// Stop: parks the task in the queue as paused (Resume there).
    func cancel() {
        let secs = elapsed()
        currentSessionId = nil   // an orphaned create will archive itself
        stopTicking()
        checkInPrompt = false
        let pageId = activeTaskId
        startedAt = nil
        activeTaskId = nil
        taskName = ""
        phase = .idle

        guard secs > 0 else { refreshCompleted(); return }
        Task {
            // The create may still be in flight: wait briefly for the id.
            var resolvedId = pageId
            if resolvedId == nil {
                for _ in 0..<10 {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    resolvedId = await MainActor.run { self.activeTaskId }
                    if resolvedId != nil { break }
                }
            }
            if let id = resolvedId, currentSessionId == nil {
                try? await TaskStore.pauseEntry(taskId: id, actualSeconds: secs)
                await MainActor.run { self.activeTaskId = nil }
            }
            await MainActor.run { self.refreshCompleted() }
        }
    }

    // MARK: - Review (updates existing local store row)

    func submitReview(startNext: Bool = false) {
        isSaving = true
        saveError = nil

        let pageId = activeTaskId
        let finished = reviewDidFinish
        let park = reviewPark && !finished
        let comments = reviewComment
        let secs = actualSecondsWorked

        Task {
            do {
                if let pageId {
                    if park {
                        try await TaskStore.pauseEntry(taskId: pageId, actualSeconds: secs, comments: comments)
                    } else {
                        try await TaskStore.updateEntry(taskId: pageId, actualSeconds: secs, finished: finished, comments: comments)
                    }
                }
                await MainActor.run {
                    self.isSaving = false
                    let next = startNext ? self.queue.first : nil
                    self.finishReview()
                    if let next { self.startQueued(next) }
                    self.refreshCompleted()
                }
            } catch {
                await MainActor.run {
                    self.isSaving = false
                    self.saveError = error.localizedDescription
                }
            }
        }
    }

    private func finishReview() {
        reviewComment = ""
        reviewDidFinish = true
        reviewPark = false
        taskName = ""
        currentSessionId = nil
        activeTaskId = nil
        startedAt = nil
        actualSecondsWorked = 0
        phase = .idle
    }

    // MARK: - Queue management

    /// Adds to the queue; returns false for an empty name. Works while a task runs.
    @discardableResult
    func addToQueue(name raw: String, minutes: Int) -> Bool {
        let name = raw.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return false }
        let task = QueueTask(name: name, minutes: minutes)
        let localId = task.id
        queue.append(task)
        flash("Added to queue · \(queue.count) waiting")

        Task {
            do {
                let pageId = try await TaskStore.createEntry(task: name, estimatedMinutes: minutes, isQueued: true)
                await MainActor.run {
                    if let idx = self.queue.firstIndex(where: { $0.id == localId }) {
                        self.queue[idx].taskId = pageId
                    }
                }
            } catch {
                print("Task store queue sync failed: \(error)")
            }
        }
        return true
    }

    func addFromQueueField() {
        if addToQueue(name: newQueueName, minutes: newQueueMinutes) { newQueueName = "" }
    }

    private func flash(_ text: String) {
        addedNote = text
        noteTimer?.invalidate()
        noteTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: false) { [weak self] _ in self?.addedNote = nil }
    }

    func removeFromQueue(id: UUID) {
        if let task = queue.first(where: { $0.id == id }), let pageId = task.taskId {
            Task { try? await TaskStore.archiveEntry(taskId: pageId) }
        }
        queue.removeAll { $0.id == id }
    }

    func deleteCompleted(entry: HistoryEntry) {
        completedToday.removeAll { $0.id == entry.id }
        Task { try? await TaskStore.archiveEntry(taskId: entry.id) }
    }

    // MARK: - Fetch from local store

    func refreshCompleted() {
        Task {
            do {
                let entries = try await TaskStore.fetchTodayEntries()
                let queued = try await TaskStore.fetchQueued()
                await MainActor.run {
                    self.completedToday = entries
                    self.applyQueued(queued)
                }
            } catch {}
        }
    }

    /// The DB 'queued' rows are the source of truth (so a queue synced from another laptop shows up);
    /// keep rows still being created (no taskId yet) and skip the one that is running.
    private func applyQueued(_ rows: [(id: String, title: String, estimatedMinutes: Int)]) {
        let existing = Dictionary(queue.compactMap { t in t.taskId.map { ($0, t) } }, uniquingKeysWith: { a, _ in a })
        let fromDB = rows.filter { $0.id != activeTaskId }.map { r in
            existing[r.id] ?? QueueTask(name: r.title, minutes: max(r.estimatedMinutes, 1), taskId: r.id)
        }
        queue = fromDB + queue.filter { $0.taskId == nil }
    }

    // MARK: - Timer internals

    private func startTicking() {
        ticker?.invalidate()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }

    private func stopTicking() { ticker?.invalidate(); ticker = nil }

    private func beep() { NSSound(named: "Glass")?.play() }
}
