//
//  TaskStore.swift
//  intervalwidget
//
//  Local SQLite store (replaces Notion). Schema is a contract with the MCP server, do not rename.
//

import Foundation
import SQLite3

struct HistoryEntry: Identifiable {
    let id: String
    let task: String
    let estimatedMinutes: Int     // current timebox in minutes (grows with +30)
    let plannedMinutes: Int       // the original plan (planned_minutes, else estimated_minutes)
    let actualSeconds: Int        // real elapsed seconds (precise)
    let finished: Bool
    let isPaused: Bool         // true when stopped mid-session (over for the day, shown as not done)
    let comments: String
    let createdAt: Date
    let startedAt: Date?          // when the timer was actually started (nil = not started)
}


nonisolated enum TaskStore {
    /// Override before first use (tests only).
    nonisolated(unsafe) static var dbURL: URL = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("IntervalWidget/intervals.sqlite")

    private static let lock = NSLock()
    nonisolated(unsafe) private static var db: OpaquePointer?

    // MARK: - Public API (async to keep callers unchanged; work is serialized by `lock`)

    static func createEntry(task: String, estimatedMinutes: Int, isQueued: Bool = false, plannedStart: Date? = nil) async throws -> String {
        let id = UUID().uuidString
        let now = iso(Date())
        try write("""
            INSERT INTO tasks(id,title,estimated_minutes,planned_minutes,status,created_at,started_at,updated_at,dirty,planned_start)
            VALUES(?,?,?,?,?,?,?,?,1,?)
            """, [id, task, estimatedMinutes, estimatedMinutes, isQueued ? "queued" : "running", now, isQueued ? nil : now, stamp(), plannedStart.map(isoMs)])
        return id
    }

    /// Pins a queued task to a time on the day timeline (nil = flows into the first free gap). Sync so a refresh reads it back.
    static func setPlannedStart(taskId: String, _ plannedStart: Date?) throws {
        try write("UPDATE tasks SET planned_start=?, updated_at=?, dirty=1 WHERE id=?", [plannedStart.map(isoMs), stamp(), taskId])
    }

    /// Edit or resize a queued task (title, length, note). Still planning, so the plan moves with the length.
    static func updateQueued(taskId: String, title: String, estimatedMinutes: Int, comments: String) throws {
        try write("UPDATE tasks SET title=?, estimated_minutes=?, planned_minutes=?, comments=?, updated_at=?, dirty=1 WHERE id=?",
                  [title, estimatedMinutes, estimatedMinutes, comments, stamp(), taskId])
    }

    static func updateEntry(taskId: String, actualSeconds: Int, finished: Bool, comments: String) async throws {
        try write("UPDATE tasks SET actual_seconds=?, status=?, comments=?, finished_at=?, updated_at=?, dirty=1 WHERE id=?",
                 [actualSeconds, finished ? "done" : "not_done", comments, iso(Date()), stamp(), taskId])
    }

    /// Makes `id` (or a new row when nil) the one running row: every other running row is paused first.
    /// `startedAt` is the effective start (backdated by prior work), so the run ends at started_at + estimated_minutes.
    /// Sync on purpose: the row must exist before the next pull reconciles runs.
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

    /// Pauses every running row but `id`, crediting the time since its start (capped at its estimate, never less than recorded).
    static func pauseRunning(except id: String) throws {
        try write("""
            UPDATE tasks SET status='paused', updated_at=?, dirty=1,
              actual_seconds=MAX(actual_seconds, COALESCE(MIN(estimated_minutes*60, strftime('%s','now') - strftime('%s',started_at)), 0))
            WHERE status='running' AND deleted_at IS NULL AND id != ?
            """, [stamp(), id])
    }

    /// +30 or resize on the active run: moves the timebox only, never planned_minutes.
    static func extendRun(taskId: String, estimatedMinutes: Int) throws {
        try write("UPDATE tasks SET estimated_minutes=?, updated_at=?, dirty=1 WHERE id=?", [estimatedMinutes, stamp(), taskId])
    }

    /// Sync so a pull right after Stop can't re-adopt the row.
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
            WHERE created_at >= ? AND created_at < ? AND status != 'queued' AND deleted_at IS NULL
            ORDER BY started_at
            """, [iso(start), iso(end)]) { s in
            let status = text(s, 4)!
            return HistoryEntry(
                id: text(s, 0)!, task: text(s, 1)!,
                estimatedMinutes: Int(sqlite3_column_int64(s, 2)), plannedMinutes: Int(sqlite3_column_int64(s, 8)),
                actualSeconds: Int(sqlite3_column_int64(s, 3)),
                finished: status == "done", isPaused: status == "paused",
                comments: text(s, 5)!,
                createdAt: date(text(s, 6)) ?? Date(), startedAt: date(text(s, 7)))
        }
    }

    /// Queued rows (the queue lives in these; synced from other laptops too).
    static func fetchQueued() async throws -> [(id: String, title: String, estimatedMinutes: Int, plannedStart: Date?, comments: String)] {
        try query("SELECT id,title,estimated_minutes,planned_start,comments FROM tasks WHERE status='queued' AND deleted_at IS NULL ORDER BY created_at",
                  []) { s in (text(s, 0)!, text(s, 1)!, Int(sqlite3_column_int64(s, 2)), text(s, 3).flatMap(dateMs), text(s, 4) ?? "") }
    }

    /// Rows still marked running, newest start first (ties by id so every laptop picks the same winner).
    static func fetchRunning() throws -> [(id: String, title: String, estimatedMinutes: Int, startedAt: Date?, checkInMinutes: Int?, plannedMinutes: Int)] {
        try query("SELECT id,title,estimated_minutes,started_at,check_in_minutes,COALESCE(planned_minutes,estimated_minutes) FROM tasks WHERE status='running' AND deleted_at IS NULL ORDER BY started_at DESC, id DESC",
                  []) { s in
            (text(s, 0)!, text(s, 1)!, Int(sqlite3_column_int64(s, 2)), date(text(s, 3)),
             sqlite3_column_type(s, 4) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(s, 4)), Int(sqlite3_column_int64(s, 5)))
        }
    }

    /// Keeps status 'running'; sync on purpose (called while the app is terminating).
    static func saveProgress(taskId: String, actualSeconds: Int) throws {
        try write("UPDATE tasks SET actual_seconds=?, updated_at=?, dirty=1 WHERE id=?", [actualSeconds, stamp(), taskId])
    }

    // MARK: - Sync

    /// Called after every local write (SyncClient debounces and pushes).
    nonisolated(unsafe) static var onWrite: (() -> Void)?

    static func fetchDirty(limit: Int = 500) throws -> [SyncRow] {
        try query("SELECT \(SyncRow.columns) FROM tasks WHERE dirty=1 ORDER BY updated_at LIMIT ?", [limit], SyncRow.init)
    }

    /// Clears dirty only where updated_at is unchanged since the push, so edits made mid-flight stay dirty.
    static func clearDirty(_ rows: [SyncRow]) throws {
        for r in rows { try run("UPDATE tasks SET dirty=0 WHERE id=? AND updated_at=?", [r.id, r.updated_at]) }
    }

    /// Last-write-wins: a remote row only lands if strictly newer than the local one (dirty or not).
    static func upsertRemote(_ rows: [SyncRow]) throws {
        for r in rows {
            // shortcut: a row the CHECK constraint rejects is skipped so one bad row can't wedge every pull.
            try? run("""
                INSERT INTO tasks(\(SyncRow.columns),dirty) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,0)
                ON CONFLICT(id) DO UPDATE SET title=excluded.title, estimated_minutes=excluded.estimated_minutes,
                  actual_seconds=excluded.actual_seconds, status=excluded.status, comments=excluded.comments,
                  created_at=excluded.created_at, started_at=excluded.started_at, finished_at=excluded.finished_at,
                  deleted_at=excluded.deleted_at, updated_at=excluded.updated_at,
                  check_in_minutes=excluded.check_in_minutes, planned_start=excluded.planned_start,
                  planned_minutes=excluded.planned_minutes, dirty=0
                WHERE excluded.updated_at > tasks.updated_at
                """, [r.id, r.title, r.estimated_minutes, r.actual_seconds, r.status, r.comments,
                      r.created_at, r.started_at, r.finished_at, r.deleted_at, r.updated_at, r.check_in_minutes, r.planned_start, r.planned_minutes])
        }
    }

    // MARK: - SQLite plumbing

    private static func write(_ sql: String, _ args: [Any?]) throws { try run(sql, args); onWrite?() }
    /// Millisecond UTC; fixed width so SQL string comparison matches time order.
    private static func stamp() -> String { isoMs(Date()) }
    private static func isoMs(_ d: Date) -> String {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: d)
    }
    private static func dateMs(_ s: String) -> Date? {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }

    // Fixed-width UTC so string comparison in SQL matches time order.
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
        sqlite3_busy_timeout(handle, 5000) // the MCP server reads/writes the same file
        // v1 -> v2: ALTER needs a default for NOT NULL; backfill then pins real values.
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
              planned_minutes INTEGER
            );
            COMMIT;
            """
        guard sqlite3_exec(handle, ddl, nil, nil, nil) == SQLITE_OK else { let e = err(); sqlite3_close(handle); db = nil; throw e }
        var s: OpaquePointer?
        sqlite3_prepare_v2(handle, "PRAGMA user_version", -1, &s, nil); sqlite3_step(s)
        let version = sqlite3_column_int(s, 0); sqlite3_finalize(s)
        // v2 -> v3: check_in_minutes (nullable, 10 when null). v3 -> v4: planned_start (nullable ISO ms UTC).
        // v4 -> v5: planned_minutes, the original plan (+30 only moves estimated_minutes); backfilled like D1 0005, so no re-upload.
        // A fresh table (version 0) already has every column.
        if version < 5 {
            let up = """
                BEGIN IMMEDIATE;
                \(version == 1 ? "ALTER TABLE tasks ADD COLUMN updated_at TEXT NOT NULL DEFAULT ''; ALTER TABLE tasks ADD COLUMN dirty INTEGER NOT NULL DEFAULT 0;" : "")
                \(version < 2 ? "UPDATE tasks SET updated_at = substr(coalesce(finished_at,started_at,created_at),1,19)||'.000Z', dirty=1 WHERE updated_at='';" : "")
                \(version > 0 && version < 3 ? "ALTER TABLE tasks ADD COLUMN check_in_minutes INTEGER;" : "")
                \(version > 0 && version < 4 ? "ALTER TABLE tasks ADD COLUMN planned_start TEXT;" : "")
                \(version > 0 ? "ALTER TABLE tasks ADD COLUMN planned_minutes INTEGER; UPDATE tasks SET planned_minutes = estimated_minutes;" : "")
                PRAGMA user_version = 5;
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

    private static func run(_ sql: String, _ args: [Any?]) throws {
        lock.lock(); defer { lock.unlock() }
        let s = try prepare(sql, args); defer { sqlite3_finalize(s) }
        guard sqlite3_step(s) == SQLITE_DONE else { throw err() }
    }

    private static func query<T>(_ sql: String, _ args: [Any?], _ row: (OpaquePointer) -> T) throws -> [T] {
        lock.lock(); defer { lock.unlock() }
        let s = try prepare(sql, args); defer { sqlite3_finalize(s) }
        var out: [T] = []
        while sqlite3_step(s) == SQLITE_ROW { out.append(row(s)) }
        return out
    }
}

/// One task row on the wire (snake_case = JSON keys = column names). Nils encode as JSON null.
nonisolated struct SyncRow: Codable, Equatable {
    var id, title: String
    var estimated_minutes, actual_seconds: Int
    var status, comments, created_at: String
    var started_at, finished_at, deleted_at: String?
    var updated_at: String
    var check_in_minutes: Int?
    var planned_start: String?
    var planned_minutes: Int?

    static let columns = "id,title,estimated_minutes,actual_seconds,status,comments,created_at,started_at,finished_at,deleted_at,updated_at,check_in_minutes,planned_start,planned_minutes"

    init(id: String, title: String, estimated_minutes: Int = 10, actual_seconds: Int = 0, status: String = "queued",
         comments: String = "", created_at: String, started_at: String? = nil, finished_at: String? = nil,
         deleted_at: String? = nil, updated_at: String, check_in_minutes: Int? = nil, planned_start: String? = nil, planned_minutes: Int? = nil) {
        self.id = id; self.title = title; self.estimated_minutes = estimated_minutes; self.actual_seconds = actual_seconds
        self.status = status; self.comments = comments; self.created_at = created_at; self.started_at = started_at
        self.finished_at = finished_at; self.deleted_at = deleted_at; self.updated_at = updated_at
        self.check_in_minutes = check_in_minutes; self.planned_start = planned_start; self.planned_minutes = planned_minutes
    }

    init(_ s: OpaquePointer) {
        func t(_ i: Int32) -> String? { sqlite3_column_text(s, i).map { String(cString: $0) } }
        self.init(id: t(0)!, title: t(1)!, estimated_minutes: Int(sqlite3_column_int64(s, 2)),
                  actual_seconds: Int(sqlite3_column_int64(s, 3)), status: t(4)!, comments: t(5)!, created_at: t(6)!,
                  started_at: t(7), finished_at: t(8), deleted_at: t(9), updated_at: t(10)!,
                  check_in_minutes: sqlite3_column_type(s, 11) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(s, 11)),
                  planned_start: t(12),
                  planned_minutes: sqlite3_column_type(s, 13) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(s, 13)))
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
    }
}
