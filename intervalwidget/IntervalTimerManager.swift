//
//  IntervalTimerManager.swift
//  intervalwidget
//
//  Created by Anh-Truc Lam on 05.04.26.
//

import Foundation
import AppKit
import Observation
import CoreAudio
import AVFoundation

// MARK: - Queue Task

struct QueueTask: Identifiable, Codable {
    let id: UUID
    var name: String
    var minutes: Int
    var taskId: String?
    /// Pinned time on the day timeline; nil flows into the first free gap.
    var plannedStart: Date?
    /// One-line note, stored in the row's comments.
    var note = ""

    init(id: UUID = UUID(), name: String, minutes: Int = 30, taskId: String? = nil, plannedStart: Date? = nil) {
        self.id = id
        self.name = name
        self.minutes = minutes
        self.taskId = taskId
        self.plannedStart = plannedStart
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
        static let extendMinutes = 30
    static let defaultCheckIn = 10

    // MARK: - State

    var phase: Phase = .idle

    // Start screen
    var taskName: String = ""
    // Queue
    var queue: [QueueTask] = []
    /// Tiny confirmation after a quick add; clears itself.
    var addedNote: String? = nil

    // Today (from local store)
    var completedToday: [HistoryEntry] = []

    // Running state
    var totalSecondsRemaining: Int = 0
    var estimatedTotalSeconds: Int = 0
    /// The original plan of the active task; +30 and resize leave it alone.
    var plannedMinutes: Int = 0

    // task row for the active task
    var activeTaskId: String? = nil

    /// The run lives in its tasks row: started_at (backdated by prior work, so elapsed = now - startedAt),
    /// estimated_minutes (end = start + estimate) and check_in_minutes (beeps at start + k*checkIn).
    private var startedAt: Date? = nil
    private var endsAt: Date { (startedAt ?? Date()).addingTimeInterval(TimeInterval(estimatedTotalSeconds)) }
    /// The bar measures the current block: it is full at blockStart (run start, or the last +30) and empties at endsAt.
    /// In memory only; a relaunch or adopted run falls back to started_at.
    private var blockStart: Date? = nil
    private var checkInEvery = 600
    private var checkInsDone = 0
    private var noteTimer: Timer?
    var actualSecondsWorked: Int = 0

    // Review
    var reviewDidFinish: Bool = true
    var reviewComment: String = ""
    var timedOut: Bool = true
    var isSaving: Bool = false
    var saveError: String? = nil

    private var ticker: Timer?
    private var floatTimer: Timer?

    /// False until the launch restore has looked at the store; Start waits for it.
    private var restored = false

    init() {
        Task { syncRunning(); restored = true; refreshCompleted() }
        floatTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in self?.pushPins() }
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
        plannedMinutes = row.plannedMinutes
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

    /// Earliest a queued task may start: after the running block and every finished block today (drag and placement).
    func anchor(now: Date) -> Date {
        DayLayout.anchor(now: now, runEnd: runWindow?.end, finishedEnds: completedToday.compactMap { e in
            guard e.id != activeTaskId, e.actualSeconds > 0, let s = e.startedAt else { return nil }
            return s.addingTimeInterval(TimeInterval(e.actualSeconds))
        })
    }

    // MARK: - Stats (Today tab)

    /// Entries that ended today (a stopped one counts as not done), not the one running now.
    var reviewedToday: [HistoryEntry] {
        completedToday.filter { $0.id != activeTaskId && ($0.finished || $0.actualSeconds > 0) }
    }
    var doneCount: Int { reviewedToday.filter(\.finished).count }
    var notDoneCount: Int { reviewedToday.count - doneCount }
    var focusedSeconds: Int { completedToday.filter { $0.id != activeTaskId }.reduce(0) { $0 + $1.actualSeconds } }
    /// Mean worked/planned over today's finished tasks (the original plan, so +30 can't hide an overrun).
    var overEstimate: Double? {
        let r = reviewedToday.filter { $0.finished && $0.plannedMinutes > 0 && $0.actualSeconds > 0 }
        guard !r.isEmpty else { return nil }
        return r.reduce(0.0) { $0 + Double($1.actualSeconds) / 60 / Double($1.plannedMinutes) } / Double(r.count)
    }

    /// Review: worked / planned.
    var reviewRatio: Double { Double(actualSecondsWorked) / 60 / Double(max(plannedMinutes, 1)) }

    // MARK: - Start

    func startQueued(_ task: QueueTask) {
        guard phase == .idle else { return }
        queue.removeAll { $0.id == task.id }
        begin(name: task.name, minutes: task.minutes, taskId: task.taskId)
    }

    private func begin(name: String, minutes: Int, taskId: String?) {
        guard phase == .idle, restored else { return }  // never a second running row
        beep("start", "Hero", say: "\(minutes) minutes. Go.")  // cheerful "you're on" cue
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let title = trimmed.isEmpty ? "Untitled" : trimmed
        reviewComment = ""; reviewDidFinish = true; saveError = nil
        do {
            _ = try TaskStore.startRun(id: taskId, title: title, estimatedMinutes: minutes,
                                       startedAt: Date(), checkInMinutes: Self.defaultCheckIn)
        } catch {
            print("Task store start failed: \(error)")
            return
        }
        syncRunning()
        blockStart = Date()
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
            let m = max(1, (totalSecondsRemaining + 30) / 60)
            beep("checkin", "Ping", say: "\(m) \(m == 1 ? "minute" : "minutes") left")
        }
    }

    private func timeIsUp() {
        beep("timeup", "Sosumi", say: "Time's up.")
        enterReview(timedOut: true)
    }

    func finishEarly() { enterReview(timedOut: false) }

    private func enterReview(timedOut: Bool) {
        actualSecondsWorked = elapsed()
        stopTicking()
        self.timedOut = timedOut
        reviewDidFinish = true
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
        pushPins()
    }

    /// Drag the running block's bottom border: new timebox length, never shorter than now + 1 min. Persists like +30.
    func resizeRun(minutes: Int) {
        guard phase == .running, let id = activeTaskId else { return }
        let before = estimatedTotalSeconds
        defer { if estimatedTotalSeconds > before { pushPins() } }
        estimatedTotalSeconds = max(minutes * 60, (elapsed() + 60 + 59) / 60 * 60)
        do { try TaskStore.extendRun(taskId: id, estimatedMinutes: estimatedTotalSeconds / 60) } catch { print("Resize save failed: \(error)") }
        blockStart = Date()
        showRunning()
    }

    /// Stop: the task is over for the day; it stays on the timeline as a not-done block at its real time.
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
        let comments = reviewComment
        let secs = actualSecondsWorked

        Task {
            do {
                if let pageId {
                    try await TaskStore.updateEntry(taskId: pageId, actualSeconds: secs, finished: finished, comments: comments)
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
        actualSecondsWorked = 0
        clearRun()
    }

    // MARK: - Queue management

    /// Adds to the queue; returns false for an empty name. Works while a task runs.
    @discardableResult
    func addToQueue(name raw: String, minutes: Int, plannedStart: Date? = nil) -> Bool {
        let name = raw.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return false }
        let task = QueueTask(name: name, minutes: minutes, plannedStart: plannedStart)
        let localId = task.id
        queue.append(task)
        flash("Added to queue · \(queue.count) waiting")

        Task {
            do {
                let pageId = try await TaskStore.createEntry(task: name, estimatedMinutes: minutes, isQueued: true, plannedStart: plannedStart)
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

    /// Pins a queued task to `start` (drag on the timeline). A task whose row is still being created is skipped.
    func plan(_ id: UUID, at start: Date) {
        guard let i = queue.firstIndex(where: { $0.id == id }), let taskId = queue[i].taskId else { return }
        do {
            try TaskStore.setPlannedStart(taskId: taskId, start)
            queue[i].plannedStart = start
        } catch {
            print("Plan save failed: \(error)")
        }
    }

    /// Edits a queued task (double-click editor, bottom-border resize). A task whose row is still being created is skipped.
    func editQueued(_ id: UUID, name raw: String, minutes: Int, note: String) {
        let name = raw.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, let i = queue.firstIndex(where: { $0.id == id }), let taskId = queue[i].taskId else { return }
        do {
            try TaskStore.updateQueued(taskId: taskId, title: name, estimatedMinutes: minutes, comments: note)
            let grew = minutes > queue[i].minutes
            queue[i].name = name; queue[i].minutes = minutes; queue[i].note = note
            if grew { pushPins() }
        } catch {
            print("Queue edit failed: \(error)")
        }
    }

    /// Placement resolution (after an extension, every pull, on open, every 5 min): pinned queued tasks in the past or on top
    /// of a running or finished block move after it, and the pins behind them cascade. Each move is a normal pin write (syncs).
    private func pushPins() {
        guard phase != .review else { return }
        let q = queue.map { ($0.id.uuidString, $0.name, $0.minutes, $0.plannedStart) }
        for (id, start) in DayLayout.pushedQueue(q, from: anchor(now: Date())) { if let u = UUID(uuidString: id) { plan(u, at: start) } }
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
                    self.pushPins()  // float: a plan that slipped into the past moves forward
                }
            } catch {}
        }
    }

    /// The DB 'queued' rows are the source of truth (so a queue synced from another laptop shows up);
    /// keep rows still being created (no taskId yet) and skip the one that is running.
    private func applyQueued(_ rows: [(id: String, title: String, estimatedMinutes: Int, plannedStart: Date?, comments: String)]) {
        let existing = Dictionary(queue.compactMap { t in t.taskId.map { ($0, t) } }, uniquingKeysWith: { a, _ in a })
        let fromDB = rows.filter { $0.id != activeTaskId }.map { r in
            var t = existing[r.id] ?? QueueTask(name: r.title, minutes: max(r.estimatedMinutes, 1), taskId: r.id)
            t.plannedStart = r.plannedStart  // a pin moved on another laptop shows up here
            t.name = r.title; t.minutes = max(r.estimatedMinutes, 1); t.note = r.comments
            return t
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
    private func beep(_ kind: String, _ fallback: String, say text: String) {
        let name = SoundPrefs.name(kind, fallback)
        SoundPrefs.play(name)
        Voice.say(text, after: name == SoundPrefs.none ? 0 : 0.6)  // let the chime finish first
    }
}

/// Spoken announcements (offline AVSpeechSynthesizer). UserDefaults: voice.enabled (default on), voice.id (empty = system default).
enum Voice {
    private static let synth = AVSpeechSynthesizer()
    private static var pending: DispatchWorkItem?

    static var enabled: Bool {
        UserDefaults.standard.object(forKey: "voice.enabled") == nil ? true : UserDefaults.standard.bool(forKey: "voice.enabled")
    }

    /// Voices for the current language, Premium first, then Enhanced, then the rest; name-sorted within each.
    static var choices: [AVSpeechSynthesisVoice] {
        let lang = Locale.current.language.languageCode?.identifier ?? "en"
        return AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(lang) }
            .sorted { ($0.quality.rawValue, $1.name) > ($1.quality.rawValue, $0.name) }
    }

    /// "Ava (Premium)" style label so the good voices are recognisable in the picker.
    static func label(_ v: AVSpeechSynthesisVoice) -> String {
        switch v.quality { case .premium: "\(v.name) (Premium)"; case .enhanced: "\(v.name) (Enhanced)"; default: v.name }
    }

    /// The chosen voice, else the best installed one (Premium > Enhanced > default) instead of the compact system voice.
    static var current: AVSpeechSynthesisVoice? {
        let id = UserDefaults.standard.string(forKey: "voice.id") ?? ""
        if !id.isEmpty, let v = AVSpeechSynthesisVoice(identifier: id) { return v }
        return choices.first
    }

    static func say(_ text: String, after delay: TimeInterval = 0, force: Bool = false) {
        guard force || enabled else { return }
        pending?.cancel(); synth.stopSpeaking(at: .immediate)  // never overlap two utterances
        let w = DispatchWorkItem {
            let u = AVSpeechUtterance(string: text)
            u.voice = current
            u.volume = SoundPrefs.volume
            synth.speak(u)
        }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }
}


/// Sound choices live in UserDefaults (sound.start / sound.checkin / sound.timeup, sound.volume 0...1).
/// Volume is relative to the system output volume; macOS apps cannot exceed it or play while muted.
enum SoundPrefs {
    static let none = "None"
    static let available: [String] = [none] + ((try? FileManager.default.contentsOfDirectory(atPath: "/System/Library/Sounds")) ?? [])
        .filter { $0.hasSuffix(".aiff") }.map { String($0.dropLast(5)) }.sorted()

    static func name(_ kind: String, _ fallback: String) -> String {
        UserDefaults.standard.string(forKey: "sound.\(kind)") ?? fallback
    }

    static var volume: Float {
        UserDefaults.standard.object(forKey: "sound.volume") == nil ? 1 : UserDefaults.standard.float(forKey: "sound.volume")
    }

    static func play(_ name: String) {
        guard name != none, let s = NSSound(named: name) else { return }
        s.volume = volume
        s.play()
    }

    static var systemMuted: Bool {
        var dev = AudioDeviceID(0); var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev) == noErr else { return false }
        var mute: UInt32 = 0; size = UInt32(MemoryLayout<UInt32>.size)
        addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        return AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &mute) == noErr && mute != 0
    }
}
