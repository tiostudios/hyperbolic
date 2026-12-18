
import Foundation
import AppKit
import Observation
import CoreAudio
import AVFoundation


enum NextPick {
    case none
    case queued(QueueTask)
    case requeue(String)
}

struct NextChoice: Identifiable {
    let id: String
    let title: String
    let minutes: Int
    let pick: NextPick
    let stopped: Bool
}

struct QueueTask: Identifiable, Codable {
    let id: UUID
    var name: String
    var minutes: Int
    var taskId: String?
    var plannedStart: Date?
    var note = ""

    init(id: UUID = UUID(), name: String, minutes: Int = 30, taskId: String? = nil, plannedStart: Date? = nil) {
        self.id = id
        self.name = name
        self.minutes = minutes
        self.taskId = taskId
        self.plannedStart = plannedStart
    }
}


@Observable
final class IntervalTimerManager {

    enum Phase {
        case idle
        case running
        case review
    }

    static let durations = [20, 30, 60, 90, 120]
    static let defaultTaskMinutes = 20
        static let extendMinutes = 5
    static let defaultCheckIn = 10
    static let askStillWorkingAfter = 15 * 60


    var phase: Phase = .idle

    var taskName: String = ""
    var queue: [QueueTask] = []
    var backlog: [BacklogItem] = []
    var addedNote: String? = nil

    var completedToday: [HistoryEntry] = []

    var totalSecondsRemaining: Int = 0
    var estimatedTotalSeconds: Int = 0
    var plannedMinutes: Int = 0

    var activeTaskId: String? = nil

    private var startedAt: Date? = nil
    private var endsAt: Date { (startedAt ?? Date()).addingTimeInterval(TimeInterval(estimatedTotalSeconds)) }
    private var checkInEvery = 600
    private var checkInsDone = 0
    private(set) var openEnded = false
    private var noteTimer: Timer?
    var actualSecondsWorked: Int = 0

    var reviewComment: String = ""
    var timedOut: Bool = true
    var isSaving: Bool = false
    var pendingSave: (finished: Bool, next: NextPick)? = nil
    var saveError: String? = nil

    private var ticker: Timer?
    private var floatTimer: Timer?

    private var restored = false
    var pullBeforeSave: (() async -> Void)?

    init() {
        Task { syncRunning(); restored = true; refreshCompleted() }
        floatTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in self?.pushPins() }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.phase == .running, let id = self.activeTaskId else { return }
                try? TaskStore.saveProgress(taskId: id, actualSeconds: self.elapsed())
            }
        }
    }

    func syncRunning() {
        guard let rows = try? TaskStore.fetchRunning() else { return }
        if let newest = rows.first, rows.count > 1 {
            do { try TaskStore.pauseRunning(except: newest.id) } catch { print("Pause extra runs failed: \(error)") }
        }
        if phase == .review, let id = activeTaskId, (try? TaskStore.isOpen(taskId: id)) == false { dropRun() }
        guard phase != .review || timedOut && rows.first?.id == activeTaskId else { return }
        guard let row = rows.first, let started = row.startedAt else {
            if phase == .running { dropRun() }
            return
        }
        taskName = row.title
        activeTaskId = row.id
        startedAt = started
        estimatedTotalSeconds = row.estimatedMinutes * 60
        plannedMinutes = row.plannedMinutes
        checkInEvery = max(row.checkInMinutes ?? Self.defaultCheckIn, 1) * 60
        openEnded = estimatedTotalSeconds > 0 && row.actualSeconds >= estimatedTotalSeconds
        if endsAt <= Date() && !openEnded {
            enterReview(timedOut: true)
        } else {
            showRunning()
        }
    }


    var isRunning: Bool { phase == .running }

    var inOvertime: Bool { phase == .running && openEnded }

    var barLeft: Double { inOvertime ? 1 : min(max(Double(totalSecondsRemaining) / Double(max(estimatedTotalSeconds, 1)), 0), 1) }

    var barMarks: [Double] { inOvertime ? [] : Self.barMarks(total: estimatedTotalSeconds, every: checkInEvery) }

    static func barMarks(total: Int, every: Int) -> [Double] {
        guard total > 0, every > 0 else { return [] }
        return stride(from: every, to: total, by: every).prefix(60).map { Double($0) / Double(total) }
    }

    var formattedBlock: String { Self.clock(estimatedTotalSeconds) }

    var formattedRemaining: String { inOvertime ? "+\(Self.clock(overtimeSeconds))" : Self.clock(totalSecondsRemaining) }

    private static func clock(_ s: Int) -> String {
        String(format: "%d:%02d", s / 60, s % 60)
    }

    var runWindow: (start: Date, end: Date)? { phase == .running ? startedAt.map { ($0, max(endsAt, Date())) } : nil }

    var checkInMinutesRunning: Int { checkInEvery / 60 }

    var nextQueued: QueueTask? {
        let q = queue.map { ($0.id.uuidString, $0.name, $0.minutes, $0.plannedStart) }
        guard let id = DayLayout.nextId(q, from: anchor(now: Date())) else { return nil }
        return queue.first { $0.id.uuidString == id }
    }

    var nextChoices: [NextChoice] {
        let q = queue.map { ($0.id.uuidString, $0.name, $0.minutes, $0.plannedStart) }
        let planned = DayLayout.planned(q, from: anchor(now: Date())).compactMap { b in queue.first { $0.id.uuidString == b.id } }
            .map { NextChoice(id: $0.id.uuidString, title: $0.name, minutes: $0.minutes, pick: .queued($0), stopped: false) }
        let stopped = completedToday.filter { ($0.isPaused || $0.isNotDone) && $0.id != activeTaskId }
            .map { NextChoice(id: $0.id, title: $0.task, minutes: max($0.plannedMinutes, 1), pick: .requeue($0.id), stopped: true) }
        return planned + stopped
    }

    func anchor(now: Date) -> Date {
        DayLayout.anchor(now: now, runEnd: runWindow?.end, finishedEnds: completedToday.compactMap { e in
            guard e.id != activeTaskId, e.actualSeconds > 0, let s = e.startedAt else { return nil }
            return s.addingTimeInterval(TimeInterval(e.actualSeconds))
        })
    }


    var reviewedToday: [HistoryEntry] {
        completedToday.filter { $0.id != activeTaskId && ($0.finished || $0.actualSeconds > 0) }
    }
    var doneCount: Int { reviewedToday.filter(\.finished).count }
    var notDoneCount: Int { reviewedToday.count - doneCount }
    var focusedSeconds: Int { completedToday.filter { $0.id != activeTaskId }.reduce(0) { $0 + $1.actualSeconds } }
    var overEstimate: Double? {
        let r = reviewedToday.filter { $0.finished && $0.plannedMinutes > 0 && $0.actualSeconds > 0 }
        guard !r.isEmpty else { return nil }
        return r.reduce(0.0) { $0 + Double($1.actualSeconds) / 60 / Double($1.plannedMinutes) } / Double(r.count)
    }

    var reviewRatio: Double { Double(actualSecondsWorked) / 60 / Double(max(plannedMinutes, 1)) }

    var overtimeSeconds: Int { timedOut ? max(0, actualSecondsWorked - estimatedTotalSeconds) : 0 }

    var formattedOvertime: String { "+\(Self.clock(overtimeSeconds)) over" }


    func startQueued(_ task: QueueTask) {
        guard phase == .idle else { return }
        queue.removeAll { $0.id == task.id }
        begin(name: task.name, minutes: task.minutes, taskId: task.taskId)
    }

    private func begin(name: String, minutes: Int, taskId: String?) {
        guard phase == .idle, restored else { return }
        beep("start", "Hero", say: "\(minutes) minutes. Go.")
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let title = trimmed.isEmpty ? "Untitled" : trimmed
        reviewComment = ""; saveError = nil
        do {
            _ = try TaskStore.startRun(id: taskId, title: title, estimatedMinutes: minutes,
                                       startedAt: Date(), checkInMinutes: Self.defaultCheckIn)
        } catch {
            print("Task store start failed: \(error)")
            return
        }
        syncRunning()
    }


    private func elapsed() -> Int {
        startedAt.map { max(0, Int(Date().timeIntervalSince($0))) } ?? 0
    }

    private func showRunning() {
        totalSecondsRemaining = max(0, Int(ceil(endsAt.timeIntervalSinceNow)))
        openEnded = openEnded && elapsed() >= estimatedTotalSeconds
        if openEnded {
            timedOut = true
            actualSecondsWorked = elapsed()
            checkInsDone = overtimeSeconds / max(checkInEvery, 1)
        } else {
            checkInsDone = totalSecondsRemaining / max(checkInEvery, 1)
        }
        phase = .running
        startTicking()
    }

    private func tick() {
        if phase == .review { actualSecondsWorked = elapsed(); return }
        let now = Date()
        totalSecondsRemaining = max(0, Int(ceil(endsAt.timeIntervalSince(now))))
        if openEnded { overtimeTick(); return }
        if totalSecondsRemaining == 0 { timeIsUp(); return }
        let marksLeft = totalSecondsRemaining / max(checkInEvery, 1)
        if marksLeft > checkInsDone { checkInsDone = marksLeft }
        if marksLeft < checkInsDone {
            checkInsDone = marksLeft
            let m = max(1, (totalSecondsRemaining + 30) / 60)
            beep("checkin", "Ping", say: "\(m) \(m == 1 ? "minute" : "minutes") left")
        }
    }

    private func overtimeTick() {
        actualSecondsWorked = elapsed()
        let marks = overtimeSeconds / max(checkInEvery, 1)
        guard marks > checkInsDone else { return }
        checkInsDone = marks
        let m = overtimeSeconds / 60
        beep("checkin", "Ping", say: "\(m) \(m == 1 ? "minute" : "minutes") over")
    }

    private func timeIsUp() {
        beep("timeup", "Sosumi", say: "Time's up.")
        enterReview(timedOut: true)
    }

    func finishEarly() { enterReview(timedOut: false) }

    func keepGoing() {
        guard phase == .review, let id = activeTaskId else { return }
        pendingSave = nil
        openEnded = true
        do { try TaskStore.extendRun(taskId: id, estimatedMinutes: estimatedTotalSeconds / 60, actualSeconds: elapsed()) } catch { print("Keep going save failed: \(error)") }
        showRunning()
    }

    private func enterReview(timedOut: Bool) {
        actualSecondsWorked = elapsed()
        self.timedOut = timedOut
        phase = .review
        if timedOut { startTicking() } else { stopTicking() }
    }

    var extendAmount = extendMinutes

    func nudgeExtend(by minutes: Int) {
        extendAmount = min(60, max(Self.extendMinutes, extendAmount + minutes))
    }

    func extend() {
        let extra = extendAmount * 60
        extendAmount = Self.extendMinutes
        pendingSave = nil
        estimatedTotalSeconds = (phase == .review || openEnded ? (elapsed() + 59) / 60 * 60 : estimatedTotalSeconds) + extra
        if let id = activeTaskId {
            do { try TaskStore.extendRun(taskId: id, estimatedMinutes: estimatedTotalSeconds / 60) } catch { print("Extend save failed: \(error)") }
        }
        showRunning()
        pushPins()
    }

    func resizeRun(minutes: Int) {
        guard phase == .running, let id = activeTaskId else { return }
        let before = estimatedTotalSeconds
        defer { if estimatedTotalSeconds > before { pushPins() } }
        estimatedTotalSeconds = max(minutes * 60, (elapsed() + 60 + 59) / 60 * 60)
        do { try TaskStore.resizeRun(taskId: id, estimatedMinutes: estimatedTotalSeconds / 60) } catch { print("Resize save failed: \(error)") }
        showRunning()
    }

    func cancel() {
        let secs = elapsed()
        stopTicking()
        if let id = activeTaskId {
            do { try TaskStore.pauseEntry(taskId: id, actualSeconds: secs) } catch { print("Stop save failed: \(error)") }
        }
        clearRun()
        refreshCompleted()
    }

    func unstart() {
        guard phase == .running || phase == .review, let id = activeTaskId else { return }
        Voice.stop()
        do { try TaskStore.unstartRun(taskId: id) } catch { print("Unstart failed: \(error)") }
        finishReview()
        refreshCompleted()
    }

    private func clearRun() {
        startedAt = nil
        openEnded = false
        activeTaskId = nil
        taskName = ""
        phase = .idle
    }


    func submitReview(finished: Bool = true, next: NextPick = .none) {
        if timedOut { actualSecondsWorked = elapsed() }
        if overtimeSeconds > Self.askStillWorkingAfter {
            pendingSave = (finished, next)
            return
        }
        save(finished: finished, next: next, secs: actualSecondsWorked)
    }

    func resolveOvertime(stillWorking: Bool) {
        guard let p = pendingSave else { return }
        pendingSave = nil
        save(finished: p.finished, next: p.next, secs: stillWorking ? elapsed() : estimatedTotalSeconds)
    }

    private func save(finished: Bool, next: NextPick, secs: Int) {
        isSaving = true
        saveError = nil

        let pageId = activeTaskId
        let comments = reviewComment

        Task {
            do {
                await pullBeforeSave?()
                if let pageId {
                    try await TaskStore.updateEntry(taskId: pageId, actualSeconds: secs, finished: finished, comments: comments)
                }
                await MainActor.run {
                    self.isSaving = false
                    self.finishReview()
                    switch next {
                    case .none: self.syncRunning()
                    case .queued(let task): self.startQueued(task)
                    case .requeue(let id): self.startRequeued(id)
                    }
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

    func requeue(_ id: String) {
        do { _ = try TaskStore.requeue(taskId: id) } catch { print("Requeue failed: \(error)") }
        refreshCompleted()
    }

    private func startRequeued(_ id: String) {
        do {
            let task = try TaskStore.requeue(taskId: id)
            begin(name: task.title, minutes: task.minutes, taskId: task.id)
        } catch {
            print("Requeue failed: \(error)")
            syncRunning()
        }
    }

    private func dropRun() {
        Voice.stop()
        finishReview()
    }

    private func finishReview() {
        stopTicking()
        reviewComment = ""
        pendingSave = nil
        actualSecondsWorked = 0
        clearRun()
    }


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

    func plan(_ id: UUID, at start: Date) {
        guard let i = queue.firstIndex(where: { $0.id == id }), let taskId = queue[i].taskId else { return }
        do {
            try TaskStore.setPlannedStart(taskId: taskId, start)
            queue[i].plannedStart = start
        } catch {
            print("Plan save failed: \(error)")
        }
    }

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

    func addToBacklog(name raw: String) {
        let name = raw.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        Task {
            do {
                _ = try await TaskStore.createEntry(task: name, estimatedMinutes: Self.defaultTaskMinutes, backlog: true)
                refreshCompleted()
            } catch {
                print("Backlog add failed: \(error)")
            }
        }
    }

    func planBacklog(_ item: BacklogItem) {
        do {
            try TaskStore.planBacklog(taskId: item.id)
            backlog.removeAll { $0.id == item.id }
            flash("Planned · \(item.title)")
            refreshCompleted()
        } catch {
            print("Backlog plan failed: \(error)")
        }
    }

    func removeFromBacklog(_ item: BacklogItem) {
        backlog.removeAll { $0.id == item.id }
        Task { try? await TaskStore.archiveEntry(taskId: item.id) }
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


    func refreshCompleted() {
        Task {
            do {
                let entries = try await TaskStore.fetchTodayEntries()
                let queued = try await TaskStore.fetchQueued()
                let backlog = try TaskStore.fetchBacklog()
                await MainActor.run {
                    self.completedToday = entries
                    self.backlog = backlog
                    self.applyQueued(queued)
                    self.pushPins()
                }
            } catch {}
        }
    }

    private func applyQueued(_ rows: [(id: String, title: String, estimatedMinutes: Int, plannedStart: Date?, comments: String)]) {
        let existing = Dictionary(queue.compactMap { t in t.taskId.map { ($0, t) } }, uniquingKeysWith: { a, _ in a })
        let fromDB = rows.filter { $0.id != activeTaskId }.map { r in
            var t = existing[r.id] ?? QueueTask(name: r.title, minutes: max(r.estimatedMinutes, 1), taskId: r.id)
            t.plannedStart = r.plannedStart
            t.name = r.title; t.minutes = max(r.estimatedMinutes, 1); t.note = r.comments
            return t
        }
        queue = fromDB + queue.filter { $0.taskId == nil }
    }


    private func startTicking() {
        ticker?.invalidate()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }

    private func stopTicking() { ticker?.invalidate(); ticker = nil }

    private func beep(_ kind: String, _ fallback: String, say text: String) {
        let name = SoundPrefs.name(kind, fallback)
        let duration = SoundPrefs.play(name)
        Voice.say(text, after: duration > 0 ? duration + 0.15 : 0)
    }
}

enum Voice {
    private static let synth = AVSpeechSynthesizer()
    private static var pending: DispatchWorkItem?

    static var enabled: Bool {
        UserDefaults.standard.object(forKey: "voice.enabled") == nil ? true : UserDefaults.standard.bool(forKey: "voice.enabled")
    }

    static var choices: [AVSpeechSynthesisVoice] {
        let lang = Locale.current.language.languageCode?.identifier ?? "en"
        return AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(lang) }
            .sorted { ($0.quality.rawValue, $1.name) > ($1.quality.rawValue, $0.name) }
    }

    static func label(_ v: AVSpeechSynthesisVoice) -> String {
        switch v.quality { case .premium: "\(v.name) (Premium)"; case .enhanced: "\(v.name) (Enhanced)"; default: v.name }
    }

    static var current: AVSpeechSynthesisVoice? {
        let id = UserDefaults.standard.string(forKey: "voice.id") ?? ""
        if !id.isEmpty, let v = AVSpeechSynthesisVoice(identifier: id) { return v }
        return choices.first
    }

    static func stop() { pending?.cancel(); synth.stopSpeaking(at: .immediate) }

    static func say(_ text: String, after delay: TimeInterval = 0, force: Bool = false) {
        guard force || enabled else { return }
        stop()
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

    private static var playing: NSSound?

    @discardableResult
    static func play(_ name: String) -> TimeInterval {
        playing?.stop()
        guard name != none, let s = NSSound(named: name) else { return 0 }
        playing = s
        s.volume = volume
        s.play()
        return s.duration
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
