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
    var estimateIntervals: Int
    var taskId: String?

    init(id: UUID = UUID(), name: String, estimateIntervals: Int = 1, taskId: String? = nil) {
        self.id = id
        self.name = name
        self.estimateIntervals = estimateIntervals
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

    // MARK: - State

    var phase: Phase = .idle

    // Now tab — setup
    var taskName: String = ""
    var intervalCount: Int = 1
    var intervalDurationMinutes: Int = 15
    var loadedFromQueue: Bool = false

    var totalMinutes: Int { intervalCount * intervalDurationMinutes }

    // Queue
    var queue: [QueueTask] = []
    var newQueueName: String = ""
    var newQueueEstimate: Int = 1

    // Completed today (from local store)
    var completedToday: [HistoryEntry] = []
    var isLoadingCompleted: Bool = false

    // Running state
    var secondsUntilNextBeep: Int = 0
    var totalSecondsRemaining: Int = 0
    var estimatedTotalSeconds: Int = 0
    var intervalMinutes: Int = 15
    var intervalsCompleted: Int = 0
    var totalIntervals: Int = 1

    // task ID for the active task (created on start, updated on review)
    var activeTaskId: String? = nil
    // Tracks current session to detect races between async create and cancel/done
    private var currentSessionId: UUID? = nil

    // Precise elapsed time tracking
    var startedAt: Date? = nil
    var actualSecondsWorked: Int = 0

    // Review
    var reviewDidFinish: Bool = true
    var reviewComment: String = ""
    var isSaving: Bool = false
    var saveError: String? = nil
    var extendCount: Int = 1

    private var beepTimer: Timer?
    private var countdownTimer: Timer?

    init() { refreshCompleted() }

    // MARK: - Computed

    var isRunning: Bool { phase == .running }
    var intervalSeconds: Int { intervalMinutes * 60 }

    var intervalProgress: Double {
        let full = Double(intervalSeconds)
        guard full > 0 else { return 0 }
        return min(Double(secondsUntilNextBeep) / full, 1.0)
    }

    var overallProgress: Double {
        let full = Double(estimatedTotalSeconds)
        guard full > 0 else { return 0 }
        return min(Double(totalSecondsRemaining) / full, 1.0)
    }

    var formattedCountdown: String { format(seconds: secondsUntilNextBeep) }
    var formattedTotalRemaining: String { format(seconds: totalSecondsRemaining) }

    private func format(seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    // MARK: - Stats

    // Entries that went through review (finished or partial)
    var reviewedToday: [HistoryEntry] { completedToday.filter { !$0.isPaused } }
    // Entries that were paused mid-session (shown in queue for resuming)
    var pausedToday: [HistoryEntry] { completedToday.filter { $0.isPaused } }

    var totalSecondsWorked: Int { reviewedToday.reduce(0) { $0 + $1.actualSeconds } }
    var finishedCount: Int { reviewedToday.filter(\.finished).count }
    var totalBudgetMinutes: Int {
        // Queue: full estimate (not started)
        let queued = queue.reduce(0) { $0 + $1.estimateIntervals * intervalDurationMinutes }
        // Paused: remaining minutes
        let paused = pausedToday.reduce(0) { $0 + $1.remainingMinutes }
        // Partial (reviewed but not finished): remaining minutes
        let partial = reviewedToday.filter { !$0.finished }.reduce(0) { $0 + $1.remainingMinutes }
        // Finished tasks contribute 0 — they're done
        return queued + paused + partial
    }

    // MARK: - Start

    func start() {
        self.intervalMinutes = intervalDurationMinutes
        self.totalIntervals = intervalCount
        self.intervalsCompleted = 0
        self.reviewComment = ""
        self.reviewDidFinish = true
        self.saveError = nil
        self.activeTaskId = nil

        startedAt = Date()
        actualSecondsWorked = 0
        phase = .running

        secondsUntilNextBeep = intervalSeconds
        estimatedTotalSeconds = totalIntervals * intervalSeconds
        totalSecondsRemaining = estimatedTotalSeconds
        startCountdown()

        beepTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(intervalSeconds), repeats: false) { [weak self] _ in
            self?.onIntervalEnd()
        }

        // Local store — reuse row if loaded from queue, otherwise create new
        let name = taskName.isEmpty ? "Untitled" : taskName
        let estMin = totalMinutes
        let sid = UUID()
        currentSessionId = sid
        let existingPageId = activeTaskId

        Task {
            do {
                if let pageId = existingPageId {
                    // Queue task — mark as started in local store
                    try await TaskStore.markStarted(taskId: pageId)
                    // activeTaskId is already set
                } else {
                    // New task — create local store row
                    let pageId = try await TaskStore.createEntry(
                        task: name, estimatedMinutes: estMin
                    )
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

    // MARK: - Queue → pre-fill Now

    func loadFromQueue(_ task: QueueTask) {
        taskName = task.name
        intervalCount = task.estimateIntervals
        loadedFromQueue = true
        activeTaskId = task.taskId  // reuse the local store row
        queue.removeAll { $0.id == task.id }
    }

    func backToQueue() {
        taskName = ""
        intervalCount = 1
        loadedFromQueue = false
    }

    // MARK: - Cancel / Finish Early

    func cancel() {
        let elapsed = startedAt.map { Int(Date().timeIntervalSince($0)) } ?? 0
        currentSessionId = nil   // invalidate — orphan create will self-archive
        stopTimers()
        let pageId = activeTaskId
        startedAt = nil
        actualSecondsWorked = 0
        activeTaskId = nil
        phase = .idle

        guard elapsed > 0 else { refreshCompleted(); return }

        Task {
            // If pageId is still nil, the create task is in-flight — wait briefly for it
            var resolvedId = pageId
            if resolvedId == nil {
                // Poll for up to 5 seconds in case create is still in-flight
                for _ in 0..<10 {
                    try? await Task.sleep(nanoseconds: 500_000_000) // 0.5s
                    resolvedId = await MainActor.run { self.activeTaskId }
                    if resolvedId != nil { break }
                }
            }
            if let id = resolvedId, currentSessionId == nil {
                // Session is confirmed ended — mark as cancelled
                try? await TaskStore.pauseEntry(
                    taskId: id,
                    actualSeconds: elapsed
                )
                // Clear the lingering ID set by the late create task
                await MainActor.run { self.activeTaskId = nil }
            }
            await MainActor.run { self.refreshCompleted() }
        }
    }

    func extend() {
        // Resume timer with extra intervals — keeps startedAt so total time accumulates
        let extra = extendCount
        totalIntervals += extra
        estimatedTotalSeconds = totalIntervals * intervalSeconds
        totalSecondsRemaining = extra * intervalSeconds
        secondsUntilNextBeep = intervalSeconds
        extendCount = 1
        phase = .running
        startCountdown()

        beepTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(intervalSeconds), repeats: false) { [weak self] _ in
            self?.onIntervalEnd()
        }
    }

    func finishEarly() {
        actualSecondsWorked = startedAt.map { Int(Date().timeIntervalSince($0)) } ?? 0
        currentSessionId = nil   // will be handled by submitReview/skipReview
        stopTimers()
        reviewDidFinish = true
        phase = .review
    }

    // MARK: - Interval completion

    private func onIntervalEnd() {
        beep()
        intervalsCompleted += 1

        if intervalsCompleted >= totalIntervals {
            actualSecondsWorked = startedAt.map { Int(Date().timeIntervalSince($0)) } ?? 0
            stopTimers()
            phase = .review
        } else {
            secondsUntilNextBeep = intervalSeconds
            beepTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(intervalSeconds), repeats: false) { [weak self] _ in
                self?.onIntervalEnd()
            }
        }
    }

    // MARK: - Restart partial task from history

    func restartPartial(_ entry: HistoryEntry) {
        taskName = entry.task
        // Set intervals based on remaining minutes and current interval duration
        let remaining = entry.remainingMinutes
        intervalCount = max(Int(ceil(Double(remaining) / Double(intervalDurationMinutes))), 1)
    }

    // MARK: - Review (updates existing local store row)

    func submitReview() {
        isSaving = true
        saveError = nil

        let pageId = activeTaskId
        let finished = reviewDidFinish
        let comments = reviewComment
        let actualSecs = actualSecondsWorked

        Task {
            do {
                if let pageId {
                    try await TaskStore.updateEntry(
                        taskId: pageId,
                        actualSeconds: actualSecs,
                        finished: finished,
                        comments: comments
                    )
                }
                await MainActor.run {
                    self.isSaving = false
                    self.finishReview()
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

    func skipReview() {
        finishReview()
        refreshCompleted()
    }

    private func finishReview() {
        reviewComment = ""
        reviewDidFinish = true
        extendCount = 1
        taskName = ""
        intervalCount = 1
        loadedFromQueue = false
        currentSessionId = nil
        activeTaskId = nil
        startedAt = nil
        actualSecondsWorked = 0
        phase = .idle
    }

    // MARK: - Queue management

    func addToQueue() {
        let name = newQueueName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        let estIntervals = newQueueEstimate
        let estMin = estIntervals * intervalDurationMinutes
        let task = QueueTask(name: name, estimateIntervals: estIntervals)
        let taskId = task.id
        queue.append(task)
        newQueueName = ""
        newQueueEstimate = 1

        // Sync to local store immediately
        Task {
            do {
                let pageId = try await TaskStore.createEntry(
                    task: name, estimatedMinutes: estMin, isQueued: true
                )
                await MainActor.run {
                    if let idx = self.queue.firstIndex(where: { $0.id == taskId }) {
                        self.queue[idx].taskId = pageId
                    }
                }
            } catch {
                print("Task store queue sync failed: \(error)")
            }
        }
    }

    func removeFromQueue(id: UUID) {
        if let task = queue.first(where: { $0.id == id }), let pageId = task.taskId {
            Task { try? await TaskStore.archiveEntry(taskId: pageId) }
        }
        queue.removeAll { $0.id == id }
    }

    func deleteCompleted(entry: HistoryEntry) {
        completedToday.removeAll { $0.id == entry.id }
        Task {
            try? await TaskStore.archiveEntry(taskId: entry.id)
        }
    }

    // MARK: - Fetch completed today from local store

    func refreshCompleted() {
        isLoadingCompleted = true
        Task {
            do {
                let entries = try await TaskStore.fetchTodayEntries()
                let queued = try await TaskStore.fetchQueued()
                await MainActor.run {
                    self.completedToday = entries
                    self.applyQueued(queued)
                    self.isLoadingCompleted = false
                }
            } catch {
                await MainActor.run { self.isLoadingCompleted = false }
            }
        }
    }

    /// The DB 'queued' rows are the source of truth (so a queue synced from another laptop shows up);
    /// keep rows still being created (no taskId yet) and skip the one loaded into the Now tab.
    private func applyQueued(_ rows: [(id: String, title: String, estimatedMinutes: Int)]) {
        let existing = Dictionary(queue.compactMap { t in t.taskId.map { ($0, t) } }, uniquingKeysWith: { a, _ in a })
        let fromDB = rows.filter { $0.id != activeTaskId }.map { r in
            existing[r.id] ?? QueueTask(name: r.title,
                                        estimateIntervals: max(1, r.estimatedMinutes / max(intervalDurationMinutes, 1)),
                                        taskId: r.id)
        }
        queue = fromDB + queue.filter { $0.taskId == nil }
    }

    // MARK: - Timer internals

    private func startCountdown() {
        countdownTimer?.invalidate()
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.secondsUntilNextBeep > 0 { self.secondsUntilNextBeep -= 1 }
            if self.totalSecondsRemaining > 0 { self.totalSecondsRemaining -= 1 }
        }
    }

    private func stopTimers() {
        beepTimer?.invalidate(); beepTimer = nil
        countdownTimer?.invalidate(); countdownTimer = nil
        secondsUntilNextBeep = 0
        totalSecondsRemaining = 0
    }

    private func beep() { NSSound(named: "Glass")?.play() }

}
