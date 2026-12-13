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

    // task row for the active task
    var activeTaskId: String? = nil

    /// The run lives in its tasks row: started_at (backdated by prior work, so elapsed = now - startedAt),
    /// estimated_minutes (end = start + estimate) and check_in_minutes (beeps at start + k*checkIn).
    private var startedAt: Date? = nil
    private var endsAt: Date { (startedAt ?? Date()).addingTimeInterval(TimeInterval(estimatedTotalSeconds)) }
    /// The bar measures the current block: it is full at blockStart (run start, or the last +30 / resume) and empties at endsAt.
    /// In memory only; a relaunch or adopted run falls back to started_at.
    private var blockStart: Date? = nil
    private var checkInEvery = 600
    private var checkInsDone = 0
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
        Task { syncRunning(); restored = true; refreshCompleted() }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            // Row stays 'running' so the next launch resumes it.
            MainActor.assumeIsolated {
                guard let self, self.phase != .idle, let id = self.activeTaskId else { return }
                try? TaskStore.saveProgress(taskId: id, actualSeconds: self.elapsed())
            }
        }
    }

    /// The newest 'running' row is the live run on every laptop: show it (or review it if its time ran out).
    /// Older 'running' rows (a relaunch orphan, a run started elsewhere) get paused. Runs at launch and after every pull.
    func syncRunning() {
        guard let rows = try? TaskStore.fetchRunning() else { return }
        if let newest = rows.first, rows.count > 1 {
            do { try TaskStore.pauseRunning(except: newest.id) } catch { print("Pause extra runs failed: \(error)") }
        }
        guard phase != .review else { return }  // never yank an open review; the next sync after it closes adopts
        guard let row = rows.first, let started = row.startedAt else {
            if phase == .running { stopTicking(); clearRun() }  // stopped or finished on another laptop
            return
        }
        taskName = row.title
        if activeTaskId != row.id || blockStart == nil { blockStart = started }
        activeTaskId = row.id
        startedAt = started
        estimatedTotalSeconds = row.estimatedMinutes * 60
        checkInEvery = max(row.checkInMinutes ?? Self.defaultCheckIn, 1) * 60
        if endsAt <= Date() {
            enterReview(timedOut: true)
            actualSecondsWorked = estimatedTotalSeconds
        } else {
            showRunning()
        }
    }

    // MARK: - Computed

    var isRunning: Bool { phase == .running }

    private var blockSeconds: Double { max((blockStart.map { endsAt.timeIntervalSince($0) } ?? 0), 1) }

    /// Share of the current block still left, 1...0 (full when the block starts).
    var barLeft: Double { min(max(Double(totalSecondsRemaining) / blockSeconds, 0), 1) }

    /// Check-in marks every checkInEvery counted back from the END (end−10m, end−20m, …) inside the current block,
    /// as the share of the block still left at each. So with 10-min check-ins the last 10 minutes are always one segment.
    var barMarks: [Double] {
        guard let b = blockStart, checkInEvery > 0 else { return [] }
        let end = endsAt, len = blockSeconds
        var out: [Double] = [], k = 1
        while out.count < 60 {
            let t = end.addingTimeInterval(-TimeInterval(k * checkInEvery)); k += 1
            if t <= b { break }
            out.append(end.timeIntervalSince(t) / len)
        }
        return out
    }

    var blockSecondsTotal: Double { blockSeconds }

    /// The timebox as set (incl. +30), e.g. "30:00", not the odd remainder of a restored block.
    var formattedBlock: String { Self.clock(estimatedTotalSeconds) }

    var formattedRemaining: String { Self.clock(totalSecondsRemaining) }

    private static func clock(_ s: Int) -> String {
        s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }

    /// Start and end of the live run, for the day timeline.
    var runWindow: (start: Date, end: Date)? { phase == .running ? startedAt.map { ($0, endsAt) } : nil }

    var checkInMinutesRunning: Int { checkInEvery / 60 }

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
        begin(name: entry.task, minutes: entry.actualMinutes + max(entry.remainingMinutes, 5), taskId: entry.id, prior: entry.actualSeconds)
    }

    /// `minutes` is the whole estimate; `prior` seconds already worked backdate the start.
    private func begin(name: String, minutes: Int, taskId: String?, prior: Int) {
        guard phase == .idle, restored else { return }  // never a second running row
        beep("Hero")  // cheerful "you're on" cue
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let title = trimmed.isEmpty ? "Untitled" : trimmed
        reviewComment = ""; reviewDidFinish = true; reviewPark = false; saveError = nil
        do {
            _ = try TaskStore.startRun(id: taskId, title: title, estimatedMinutes: minutes,
                                       startedAt: Date().addingTimeInterval(-TimeInterval(prior)), checkInMinutes: checkInMinutes)
        } catch {
            print("Task store start failed: \(error)")
            return
        }
        checkInMinutes = Self.defaultCheckIn
        syncRunning()
        blockStart = Date()  // resume or fresh start: the bar begins full now
    }

    // MARK: - Running

    private func elapsed() -> Int {
        startedAt.map { max(0, Int(Date().timeIntervalSince($0))) } ?? 0
    }

    private func showRunning() {
        totalSecondsRemaining = max(0, Int(ceil(endsAt.timeIntervalSinceNow)))
        checkInsDone = totalSecondsRemaining / max(checkInEvery, 1)
        phase = .running
        startTicking()
    }

    private func tick() {
        let now = Date()
        totalSecondsRemaining = max(0, Int(ceil(endsAt.timeIntervalSince(now))))
        if totalSecondsRemaining == 0 { timeIsUp(); return }
        let marksLeft = totalSecondsRemaining / max(checkInEvery, 1) // marks sit at end−k·checkIn
        if marksLeft > checkInsDone { checkInsDone = marksLeft } // +30 added marks ahead
        if marksLeft < checkInsDone { // passed a mark: just the sound, the marks are the only visual
            checkInsDone = marksLeft
            beep("Ping")
        }
    }

    private func timeIsUp() {
        beep("Sosumi")
        enterReview(timedOut: true)
    }

    func finishEarly() { enterReview(timedOut: false) }

    private func enterReview(timedOut: Bool) {
        actualSecondsWorked = elapsed()
        stopTicking()
        self.timedOut = timedOut
        reviewDidFinish = true
        reviewPark = false
        phase = .review
    }

    /// +30 min, from the running view or from review (then 30 min from now, rounded up to whole minutes).
    func extend() {
        let extra = Self.extendMinutes * 60
        estimatedTotalSeconds = (phase == .review ? (elapsed() + 59) / 60 * 60 : estimatedTotalSeconds) + extra
        if let id = activeTaskId {
            do { try TaskStore.extendRun(taskId: id, estimatedMinutes: estimatedTotalSeconds / 60) } catch { print("Extend save failed: \(error)") }
        }
        blockStart = Date()
        showRunning()
    }

    /// Stop: parks the task in the queue as paused (Resume there).
    func cancel() {
        let secs = elapsed()
        stopTicking()
        if let id = activeTaskId {
            do { try TaskStore.pauseEntry(taskId: id, actualSeconds: secs) } catch { print("Stop save failed: \(error)") }
        }
        clearRun()
        refreshCompleted()
    }

    private func clearRun() {
        startedAt = nil
        blockStart = nil
        activeTaskId = nil
        taskName = ""
        phase = .idle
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
                        try TaskStore.pauseEntry(taskId: pageId, actualSeconds: secs, comments: comments)
                    } else {
                        try await TaskStore.updateEntry(taskId: pageId, actualSeconds: secs, finished: finished, comments: comments)
                    }
                }
                await MainActor.run {
                    self.isSaving = false
                    let next = startNext ? self.queue.first : nil
                    self.finishReview()
                    if let next { self.startQueued(next) } else { self.syncRunning() }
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
        actualSecondsWorked = 0
        clearRun()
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

    // "Glass" was too quiet to notice; louder system sounds at full sound volume.
    private func beep(_ name: String) { let s = NSSound(named: name); s?.volume = 1; s?.play() }
}
