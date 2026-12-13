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
    let estimatedMinutes: Int     // total estimated time in minutes
    let actualSeconds: Int        // real elapsed seconds (precise)
    let finished: Bool
    let isPaused: Bool         // true when cancelled mid-session (shown in queue, not completed)
    let comments: String
    let createdAt: Date
    let startedAt: Date?          // when the timer was actually started (nil = not started)

    /// Actual time worked in whole minutes
    var actualMinutes: Int { actualSeconds / 60 }

    /// Remaining minutes if task was partial
    var remainingMinutes: Int { max(estimatedMinutes - (actualSeconds / 60), 0) }
}

// shim: remove at merge
enum NotionService { typealias HistoryEntry = intervalwidget.HistoryEntry }

nonisolated enum TaskStore {
    /// Override before first use (tests only).
    nonisolated(unsafe) static var dbURL: URL = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("IntervalWidget/intervals.sqlite")

    private static let lock = NSLock()
    nonisolated(unsafe) private static var db: OpaquePointer?

    // MARK: - Public API (async to keep callers unchanged; work is serialized by `lock`)

    static func createEntry(task: String, estimatedMinutes: Int, isQueued: Bool = false) async throws -> String {
        let id = UUID().uuidString
        let now = iso(Date())
        try run("""
            INSERT INTO tasks(id,title,estimated_minutes,status,created_at,started_at)
            VALUES(?,?,?,?,?,?)
            """, [id, task, estimatedMinutes, isQueued ? "queued" : "running", now, isQueued ? nil : now])
        return id
    }

    static func updateEntry(taskId: String, actualSeconds: Int, finished: Bool, comments: String) async throws {
        try run("UPDATE tasks SET actual_seconds=?, status=?, comments=?, finished_at=? WHERE id=?",
                [actualSeconds, finished ? "done" : "not_done", comments, iso(Date()), taskId])
    }

    static func markStarted(taskId: String) async throws {
        try run("UPDATE tasks SET status='running', started_at=? WHERE id=?", [iso(Date()), taskId])
    }

    static func pauseEntry(taskId: String, actualSeconds: Int) async throws {
        try run("UPDATE tasks SET actual_seconds=?, status='paused' WHERE id=?", [actualSeconds, taskId])
    }

    static func archiveEntry(taskId: String) async throws {
        try run("UPDATE tasks SET deleted_at=? WHERE id=?", [iso(Date()), taskId])
    }

    static func fetchTodayEntries() async throws -> [HistoryEntry] {
        let start = Calendar.current.startOfDay(for: Date())
        let end = Calendar.current.date(byAdding: .day, value: 1, to: start)!
        return try query("""
            SELECT id,title,estimated_minutes,actual_seconds,status,comments,created_at,started_at FROM tasks
            WHERE created_at >= ? AND created_at < ? AND status != 'queued' AND deleted_at IS NULL
            ORDER BY started_at
            """, [iso(start), iso(end)]) { s in
            let status = text(s, 4)!
            return HistoryEntry(
                id: text(s, 0)!, task: text(s, 1)!,
                estimatedMinutes: Int(sqlite3_column_int64(s, 2)),
                actualSeconds: Int(sqlite3_column_int64(s, 3)),
                finished: status == "done", isPaused: status == "paused",
                comments: text(s, 5)!,
                createdAt: date(text(s, 6)) ?? Date(), startedAt: date(text(s, 7)))
        }
    }

    // MARK: - SQLite plumbing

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
        let ddl = """
            PRAGMA journal_mode=WAL;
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
              deleted_at TEXT
            );
            PRAGMA user_version = 1;
            """
        guard sqlite3_exec(handle, ddl, nil, nil, nil) == SQLITE_OK else { let e = err(); sqlite3_close(handle); db = nil; throw e }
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
