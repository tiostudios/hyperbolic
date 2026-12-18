
import Foundation
import SQLite3

struct HistoryEntry: Identifiable {
    let id: String
    let task: String
    let estimatedMinutes: Int
    let plannedMinutes: Int
    let actualSeconds: Int
    let finished: Bool
    let isPaused: Bool
    let isNotDone: Bool
    let comments: String
    let createdAt: Date
    let startedAt: Date?
}

struct BacklogItem: Identifiable {
    let id: String
    let title: String
}


nonisolated enum TaskStore {
    nonisolated(unsafe) static var dbURL: URL = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("IntervalWidget/intervals.sqlite")

    private static let lock = NSLock()
    nonisolated(unsafe) private static var db: OpaquePointer?


    static func createEntry(task: String, estimatedMinutes: Int, isQueued: Bool = false, plannedStart: Date? = nil, backlog: Bool = false) async throws -> String {
        let id = UUID().uuidString
        let now = iso(Date())
        try write("""
            INSERT INTO tasks(id,title,estimated_minutes,planned_minutes,status,created_at,started_at,updated_at,dirty,planned_start,backlog)
            VALUES(?,?,?,?,?,?,?,?,1,?,?)
            """, [id, task, estimatedMinutes, estimatedMinutes, isQueued || backlog ? "queued" : "running", now, isQueued || backlog ? nil : now, stamp(),
                   backlog ? nil : plannedStart.map(isoMs), backlog ? 1 : 0])
        return id
    }

    static func planBacklog(taskId: String) throws {
        try write("UPDATE tasks SET backlog=0, planned_start=NULL, updated_at=?, dirty=1 WHERE id=? AND status='queued'", [stamp(), taskId])
    }

    static func setPlannedStart(taskId: String, _ plannedStart: Date?) throws {
        try write("UPDATE tasks SET planned_start=?, updated_at=?, dirty=1 WHERE id=?", [plannedStart.map(isoMs), stamp(), taskId])
    }

    static func updateQueued(taskId: String, title: String, estimatedMinutes: Int, comments: String) throws {
        try write("UPDATE tasks SET title=?, estimated_minutes=?, planned_minutes=?, comments=?, updated_at=?, dirty=1 WHERE id=?",
                  [title, estimatedMinutes, estimatedMinutes, comments, stamp(), taskId])
    }

    static func updateEntry(taskId: String, actualSeconds: Int, finished: Bool, comments: String) async throws {
        let applied = try write("UPDATE tasks SET actual_seconds=?, status=?, comments=?, finished_at=?, updated_at=?, dirty=1 WHERE id=? AND status IN ('running','paused') AND deleted_at IS NULL",
                 [actualSeconds, finished ? "done" : "not_done", comments, iso(Date()), stamp(), taskId])
        guard applied == 0, !comments.isEmpty else { return }
        try write("""
            UPDATE tasks SET comments = CASE WHEN comments='' THEN ?1 ELSE comments || char(10) || '---' || char(10) || ?1 END,
              updated_at=MAX(?2, strftime('%Y-%m-%dT%H:%M:%fZ', updated_at, '+0.001 seconds')), dirty=1
            WHERE id=?3 AND status IN ('done','not_done') AND deleted_at IS NULL AND instr(comments, ?1) = 0
            """, [comments, stamp(), taskId])
    }

    static func unstartRun(taskId: String) throws {
        let slot = (Date().timeIntervalSince1970 / 300).rounded(.up) * 300
        try write("""
            UPDATE tasks SET status='queued', started_at=NULL, finished_at=NULL, actual_seconds=0, backlog=0,
              planned_start=?, updated_at=?, dirty=1 WHERE id=?
            """, [isoMs(Date(timeIntervalSince1970: slot)), stamp(), taskId])
    }

    static func requeue(taskId: String, minutes: Int? = nil) throws -> (id: String, title: String, minutes: Int) {
        let found = try query("SELECT title, status, COALESCE(planned_minutes, estimated_minutes) FROM tasks WHERE id=? AND deleted_at IS NULL", [taskId]) { s in
            (title: text(s, 0)!, status: text(s, 1)!, minutes: Int(sqlite3_column_int64(s, 2)))
        }
        guard let old = found.first, old.status == "paused" || old.status == "not_done" else {
            throw NSError(domain: "TaskStore", code: 2, userInfo: [NSLocalizedDescriptionKey: "Only paused or not-done tasks can be requeued"])
        }
        let id = UUID().uuidString
        let length = minutes ?? max(old.minutes, 1)
        try run("BEGIN IMMEDIATE", [])
        do {
            let removed = try run("UPDATE tasks SET deleted_at=?, updated_at=?, dirty=1 WHERE id=? AND status IN ('paused','not_done') AND deleted_at IS NULL", [iso(Date()), stamp(), taskId])
            guard removed == 1 else { throw NSError(domain: "TaskStore", code: 3, userInfo: [NSLocalizedDescriptionKey: "Task changed meanwhile"]) }
            try run("""
                INSERT INTO tasks(id,title,estimated_minutes,planned_minutes,status,created_at,updated_at,dirty,backlog)
                VALUES(?,?,?,?,'queued',?,?,1,0)
                """, [id, old.title, length, length, iso(Date()), stamp()])
            try run("COMMIT", [])
        } catch {
            _ = try? run("ROLLBACK", [])
            throw error
        }
        onWrite?()
        return (id, old.title, length)
    }

    static func isOpen(taskId: String) throws -> Bool {
        try !query("SELECT 1 FROM tasks WHERE id=? AND status IN ('running','paused') AND deleted_at IS NULL", [taskId]) { _ in 1 }.isEmpty
    }

    static func startRun(id: String?, title: String, estimatedMinutes: Int, startedAt: Date, checkInMinutes: Int) throws -> String {
        let runId = id ?? UUID().uuidString
        try pauseRunning(except: runId)
        if id == nil {
            try write("""
                INSERT INTO tasks(id,title,estimated_minutes,planned_minutes,status,created_at,started_at,updated_at,dirty,check_in_minutes)
                VALUES(?,?,?,?,'running',?,?,?,1,?)
                """, [runId, title, estimatedMinutes, estimatedMinutes, iso(Date()), iso(startedAt), stamp(), checkInMinutes])
        } else {
            try write("UPDATE tasks SET status='running', started_at=?, estimated_minutes=?, planned_minutes=COALESCE(planned_minutes, ?), check_in_minutes=?, updated_at=?, dirty=1 WHERE id=?",
                      [iso(startedAt), estimatedMinutes, estimatedMinutes, checkInMinutes, stamp(), runId])
        }
        return runId
    }

    static func pauseRunning(except id: String) throws {
        try write("""
            UPDATE tasks SET status='paused', updated_at=?, dirty=1,
              actual_seconds=MAX(actual_seconds, COALESCE(strftime('%s','now') - strftime('%s',started_at), 0))
            WHERE status='running' AND deleted_at IS NULL AND id != ?
            """, [stamp(), id])
    }

    static func extendRun(taskId: String, estimatedMinutes: Int, actualSeconds: Int? = nil) throws {
        try write("UPDATE tasks SET estimated_minutes=?, actual_seconds=COALESCE(?, actual_seconds), extensions=extensions+1, updated_at=?, dirty=1 WHERE id=?",
                  [estimatedMinutes, actualSeconds, stamp(), taskId])
    }

    static func resizeRun(taskId: String, estimatedMinutes: Int) throws {
        try write("UPDATE tasks SET estimated_minutes=?, updated_at=?, dirty=1 WHERE id=?", [estimatedMinutes, stamp(), taskId])
    }

    static func pauseEntry(taskId: String, actualSeconds: Int) throws {
        try write("UPDATE tasks SET actual_seconds=?, status='paused', updated_at=?, dirty=1 WHERE id=?", [actualSeconds, stamp(), taskId])
    }

    static func archiveEntry(taskId: String) async throws {
        try write("UPDATE tasks SET deleted_at=?, updated_at=?, dirty=1 WHERE id=?", [iso(Date()), stamp(), taskId])
    }

    static func fetchTodayEntries() async throws -> [HistoryEntry] {
        let start = Calendar.current.startOfDay(for: Date())
        let end = Calendar.current.date(byAdding: .day, value: 1, to: start)!
        return try query("""
            SELECT id,title,estimated_minutes,actual_seconds,status,comments,created_at,started_at,COALESCE(planned_minutes,estimated_minutes) FROM tasks
            WHERE COALESCE(started_at, created_at) >= ? AND COALESCE(started_at, created_at) < ? AND status != 'queued' AND deleted_at IS NULL
            ORDER BY started_at
            """, [iso(start), iso(end)]) { s in
            let status = text(s, 4)!
            return HistoryEntry(
                id: text(s, 0)!, task: text(s, 1)!,
                estimatedMinutes: Int(sqlite3_column_int64(s, 2)), plannedMinutes: Int(sqlite3_column_int64(s, 8)),
                actualSeconds: Int(sqlite3_column_int64(s, 3)),
                finished: status == "done", isPaused: status == "paused", isNotDone: status == "not_done",
                comments: text(s, 5)!,
                createdAt: date(text(s, 6)) ?? Date(), startedAt: date(text(s, 7)))
        }
    }

    static func fetchQueued() async throws -> [(id: String, title: String, estimatedMinutes: Int, plannedStart: Date?, comments: String)] {
        try query("SELECT id,title,estimated_minutes,planned_start,comments FROM tasks WHERE status='queued' AND backlog=0 AND deleted_at IS NULL ORDER BY created_at",
                  []) { s in (text(s, 0)!, text(s, 1)!, Int(sqlite3_column_int64(s, 2)), text(s, 3).flatMap(dateMs), text(s, 4) ?? "") }
    }

    static func fetchBacklog() throws -> [BacklogItem] {
        try query("SELECT id,title FROM tasks WHERE status='queued' AND backlog=1 AND deleted_at IS NULL ORDER BY created_at",
                  []) { s in BacklogItem(id: text(s, 0)!, title: text(s, 1)!) }
    }

    static func fetchRunning() throws -> [(id: String, title: String, estimatedMinutes: Int, startedAt: Date?, checkInMinutes: Int?, plannedMinutes: Int, actualSeconds: Int)] {
        try query("SELECT id,title,estimated_minutes,started_at,check_in_minutes,COALESCE(planned_minutes,estimated_minutes),actual_seconds FROM tasks WHERE status='running' AND deleted_at IS NULL ORDER BY started_at DESC, id DESC",
                  []) { s in
            (text(s, 0)!, text(s, 1)!, Int(sqlite3_column_int64(s, 2)), date(text(s, 3)),
             sqlite3_column_type(s, 4) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(s, 4)), Int(sqlite3_column_int64(s, 5)), Int(sqlite3_column_int64(s, 6)))
        }
    }

    static func saveProgress(taskId: String, actualSeconds: Int) throws {
        try write("UPDATE tasks SET actual_seconds=?, updated_at=?, dirty=1 WHERE id=?", [actualSeconds, stamp(), taskId])
    }


    nonisolated(unsafe) static var onWrite: (() -> Void)?

    static func fetchDirty(limit: Int = 500) throws -> [SyncRow] {
        try query("SELECT \(SyncRow.columns) FROM tasks WHERE dirty=1 ORDER BY updated_at LIMIT ?", [limit], SyncRow.init)
    }

    static func clearDirty(_ rows: [SyncRow]) throws {
        for r in rows { try run("UPDATE tasks SET dirty=0 WHERE id=? AND updated_at=?", [r.id, r.updated_at]) }
    }

    static func upsertRemote(_ rows: [SyncRow]) throws {
        for r in rows {
            _ = try? run("""
                INSERT INTO tasks(\(SyncRow.columns),dirty) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,COALESCE(?16,0),0)
                ON CONFLICT(id) DO UPDATE SET title=excluded.title, estimated_minutes=excluded.estimated_minutes,
                  actual_seconds=excluded.actual_seconds, status=excluded.status, comments=excluded.comments,
                  created_at=excluded.created_at, started_at=excluded.started_at, finished_at=excluded.finished_at,
                  deleted_at=excluded.deleted_at, updated_at=excluded.updated_at,
                  check_in_minutes=excluded.check_in_minutes, planned_start=excluded.planned_start,
                  planned_minutes=excluded.planned_minutes, backlog=excluded.backlog, extensions=COALESCE(?16, tasks.extensions), dirty=0
                WHERE excluded.updated_at > tasks.updated_at
                """, [r.id, r.title, r.estimated_minutes, r.actual_seconds, r.status, r.comments,
                      r.created_at, r.started_at, r.finished_at, r.deleted_at, r.updated_at, r.check_in_minutes, r.planned_start, r.planned_minutes, r.backlog ?? 0, r.extensions])
        }
    }


    @discardableResult
    private static func write(_ sql: String, _ args: [Any?]) throws -> Int32 { let changed = try run(sql, args); onWrite?(); return changed }
    private static func stamp() -> String { isoMs(Date()) }
    private static func isoMs(_ d: Date) -> String {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: d)
    }
    private static func dateMs(_ s: String) -> Date? {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }

    private static func iso(_ d: Date) -> String { ISO8601DateFormatter().string(from: d) }
    private static func date(_ s: String?) -> Date? { s.flatMap { ISO8601DateFormatter().date(from: $0) } }
    private static func text(_ s: OpaquePointer?, _ i: Int32) -> String? {
        sqlite3_column_text(s, i).map { String(cString: $0) }
    }

    private static func err(_ code: Int32 = 1) -> NSError {
        NSError(domain: "TaskStore", code: Int(code),
                userInfo: [NSLocalizedDescriptionKey: db.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite error"])
    }

    private static func open() throws {
        guard db == nil else { return }
        try FileManager.default.createDirectory(at: dbURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var handle: OpaquePointer?
        guard sqlite3_open(dbURL.path, &handle) == SQLITE_OK else { db = handle; defer { sqlite3_close(handle); db = nil }; throw err() }
        db = handle
        sqlite3_busy_timeout(handle, 5000)
        let ddl = """
            PRAGMA journal_mode=WAL;
            BEGIN IMMEDIATE;
            CREATE TABLE IF NOT EXISTS tasks(
              id TEXT PRIMARY KEY,
              title TEXT NOT NULL,
              estimated_minutes INTEGER NOT NULL,
              actual_seconds INTEGER NOT NULL DEFAULT 0,
              status TEXT NOT NULL CHECK(status IN ('queued','running','paused','done','not_done')),
              comments TEXT NOT NULL DEFAULT '',
              created_at TEXT NOT NULL,
              started_at TEXT,
              finished_at TEXT,
              deleted_at TEXT,
              updated_at TEXT NOT NULL DEFAULT '',
              dirty INTEGER NOT NULL DEFAULT 0,
              check_in_minutes INTEGER,
              planned_start TEXT,
              planned_minutes INTEGER,
              backlog INTEGER NOT NULL DEFAULT 0,
              extensions INTEGER NOT NULL DEFAULT 0
            );
            COMMIT;
            """
        guard sqlite3_exec(handle, ddl, nil, nil, nil) == SQLITE_OK else { let e = err(); sqlite3_close(handle); db = nil; throw e }
        var s: OpaquePointer?
        sqlite3_prepare_v2(handle, "PRAGMA user_version", -1, &s, nil); sqlite3_step(s)
        let version = sqlite3_column_int(s, 0); sqlite3_finalize(s)
        if version < 7 {
            let up = """
                BEGIN IMMEDIATE;
                \(version == 1 ? "ALTER TABLE tasks ADD COLUMN updated_at TEXT NOT NULL DEFAULT ''; ALTER TABLE tasks ADD COLUMN dirty INTEGER NOT NULL DEFAULT 0;" : "")
                \(version < 2 ? "UPDATE tasks SET updated_at = substr(coalesce(finished_at,started_at,created_at),1,19)||'.000Z', dirty=1 WHERE updated_at='';" : "")
                \(version > 0 && version < 3 ? "ALTER TABLE tasks ADD COLUMN check_in_minutes INTEGER;" : "")
                \(version > 0 && version < 4 ? "ALTER TABLE tasks ADD COLUMN planned_start TEXT;" : "")
                \(version > 0 && version < 5 ? "ALTER TABLE tasks ADD COLUMN planned_minutes INTEGER; UPDATE tasks SET planned_minutes = estimated_minutes;" : "")
                \(version > 0 && version < 6 ? "ALTER TABLE tasks ADD COLUMN backlog INTEGER NOT NULL DEFAULT 0;" : "")
                \(version > 0 ? "ALTER TABLE tasks ADD COLUMN extensions INTEGER NOT NULL DEFAULT 0;" : "")
                PRAGMA user_version = 7;
                COMMIT;
                """
            guard sqlite3_exec(handle, up, nil, nil, nil) == SQLITE_OK else {
                let e = err(); sqlite3_exec(handle, "ROLLBACK", nil, nil, nil); sqlite3_close(handle); db = nil; throw e
            }
        }
    }

    private static func prepare(_ sql: String, _ args: [Any?]) throws -> OpaquePointer {
        try open()
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK, let s else { throw err() }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, a) in args.enumerated() {
            let n = Int32(i + 1)
            switch a {
            case let v as Int: sqlite3_bind_int64(s, n, Int64(v))
            case let v as String: sqlite3_bind_text(s, n, v, -1, transient)
            default: sqlite3_bind_null(s, n)
            }
        }
        return s
    }

    @discardableResult
    private static func run(_ sql: String, _ args: [Any?]) throws -> Int32 {
        lock.lock(); defer { lock.unlock() }
        let s = try prepare(sql, args); defer { sqlite3_finalize(s) }
        guard sqlite3_step(s) == SQLITE_DONE else { throw err() }
        return sqlite3_changes(db)
    }

    private static func query<T>(_ sql: String, _ args: [Any?], _ row: (OpaquePointer) -> T) throws -> [T] {
        lock.lock(); defer { lock.unlock() }
        let s = try prepare(sql, args); defer { sqlite3_finalize(s) }
        var out: [T] = []
        while sqlite3_step(s) == SQLITE_ROW { out.append(row(s)) }
        return out
    }
}

nonisolated struct SyncRow: Codable, Equatable {
    var id, title: String
    var estimated_minutes, actual_seconds: Int
    var status, comments, created_at: String
    var started_at, finished_at, deleted_at: String?
    var updated_at: String
    var check_in_minutes: Int?
    var planned_start: String?
    var planned_minutes: Int?
    var backlog: Int?
    var extensions: Int?

    static let columns = "id,title,estimated_minutes,actual_seconds,status,comments,created_at,started_at,finished_at,deleted_at,updated_at,check_in_minutes,planned_start,planned_minutes,backlog,extensions"

    init(id: String, title: String, estimated_minutes: Int = 10, actual_seconds: Int = 0, status: String = "queued",
         comments: String = "", created_at: String, started_at: String? = nil, finished_at: String? = nil,
         deleted_at: String? = nil, updated_at: String, check_in_minutes: Int? = nil, planned_start: String? = nil, planned_minutes: Int? = nil, backlog: Int? = nil, extensions: Int? = nil) {
        self.id = id; self.title = title; self.estimated_minutes = estimated_minutes; self.actual_seconds = actual_seconds
        self.status = status; self.comments = comments; self.created_at = created_at; self.started_at = started_at
        self.finished_at = finished_at; self.deleted_at = deleted_at; self.updated_at = updated_at
        self.check_in_minutes = check_in_minutes; self.planned_start = planned_start; self.planned_minutes = planned_minutes
        self.backlog = backlog; self.extensions = extensions
    }

    init(_ s: OpaquePointer) {
        func t(_ i: Int32) -> String? { sqlite3_column_text(s, i).map { String(cString: $0) } }
        self.init(id: t(0)!, title: t(1)!, estimated_minutes: Int(sqlite3_column_int64(s, 2)),
                  actual_seconds: Int(sqlite3_column_int64(s, 3)), status: t(4)!, comments: t(5)!, created_at: t(6)!,
                  started_at: t(7), finished_at: t(8), deleted_at: t(9), updated_at: t(10)!,
                  check_in_minutes: sqlite3_column_type(s, 11) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(s, 11)),
                  planned_start: t(12),
                  planned_minutes: sqlite3_column_type(s, 13) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(s, 13)),
                  backlog: Int(sqlite3_column_int64(s, 14)), extensions: Int(sqlite3_column_int64(s, 15)))
    }

    func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id); try c.encode(title, forKey: .title)
        try c.encode(estimated_minutes, forKey: .estimated_minutes); try c.encode(actual_seconds, forKey: .actual_seconds)
        try c.encode(status, forKey: .status); try c.encode(comments, forKey: .comments)
        try c.encode(created_at, forKey: .created_at); try c.encode(started_at, forKey: .started_at)
        try c.encode(finished_at, forKey: .finished_at); try c.encode(deleted_at, forKey: .deleted_at)
        try c.encode(updated_at, forKey: .updated_at); try c.encode(check_in_minutes, forKey: .check_in_minutes)
        try c.encode(planned_start, forKey: .planned_start); try c.encode(planned_minutes, forKey: .planned_minutes)
        try c.encode(backlog, forKey: .backlog); try c.encode(extensions, forKey: .extensions)
    }
}
