// Round-trip test for TaskStore. Run: scripts/test-taskstore.sh
import Foundation
import SQLite3

@main struct Test {
    static func main() async throws {
        switch CommandLine.arguments.dropFirst().first {
        case "migrate": try await migrate()
        case "sync": try await sync()
        default: try await roundTrip()
        }
    }

    static func rawOpen(_ url: URL) -> OpaquePointer? { var h: OpaquePointer?; sqlite3_open(url.path, &h); return h }
    static func scalar(_ h: OpaquePointer?, _ sql: String) -> String? {
        var s: OpaquePointer?; sqlite3_prepare_v2(h, sql, -1, &s, nil); defer { sqlite3_finalize(s) }
        guard sqlite3_step(s) == SQLITE_ROW, let t = sqlite3_column_text(s, 0) else { return nil }
        return String(cString: t)
    }

    /// v1 database on disk -> opened by TaskStore -> v2 with backfilled updated_at, rows dirty, data intact.
    static func migrate() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("v1-\(UUID().uuidString)/intervals.sqlite")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let h = rawOpen(url)
        let v1 = """
            CREATE TABLE tasks(id TEXT PRIMARY KEY, title TEXT NOT NULL, estimated_minutes INTEGER NOT NULL,
              actual_seconds INTEGER NOT NULL DEFAULT 0,
              status TEXT NOT NULL CHECK(status IN ('queued','running','paused','done','not_done')),
              comments TEXT NOT NULL DEFAULT '', created_at TEXT NOT NULL, started_at TEXT, finished_at TEXT, deleted_at TEXT);
            PRAGMA user_version = 1;
            INSERT INTO tasks VALUES('a','done one',15,900,'done','c','2026-01-01T10:00:00Z','2026-01-01T10:01:00Z','2026-01-01T10:20:00Z',NULL);
            INSERT INTO tasks VALUES('b','running',15,0,'running','','2026-01-02T10:00:00Z','2026-01-02T10:01:00Z',NULL,NULL);
            INSERT INTO tasks VALUES('c','queued',15,0,'queued','','2026-01-03T10:00:00Z',NULL,NULL,NULL);
            """
        assert(sqlite3_exec(h, v1, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(h)

        TaskStore.dbURL = url
        let q = try await TaskStore.fetchQueued()   // first use triggers migration
        assert(q.count == 1 && q[0].id == "c")

        let h2 = rawOpen(url)
        assert(scalar(h2, "PRAGMA user_version") == "2")
        assert(scalar(h2, "SELECT updated_at FROM tasks WHERE id='a'") == "2026-01-01T10:20:00.000Z", "finished_at wins")
        assert(scalar(h2, "SELECT updated_at FROM tasks WHERE id='b'") == "2026-01-02T10:01:00.000Z", "started_at next")
        assert(scalar(h2, "SELECT updated_at FROM tasks WHERE id='c'") == "2026-01-03T10:00:00.000Z", "created_at last")
        assert(scalar(h2, "SELECT count(*) FROM tasks WHERE dirty=1") == "3", "existing rows must upload once")
        assert(scalar(h2, "SELECT comments FROM tasks WHERE id='a'") == "c" && scalar(h2, "SELECT actual_seconds FROM tasks WHERE id='a'") == "900")
        sqlite3_close(h2)
        print("migration OK")
    }

    static func sync() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sy-\(UUID().uuidString)")
        TaskStore.dbURL = dir.appendingPathComponent("intervals.sqlite")
        _ = try await TaskStore.fetchQueued()   // creates the db
        let h = rawOpen(TaskStore.dbURL)
        func dirty(_ id: String) -> String? { scalar(h, "SELECT dirty FROM tasks WHERE id='\(id)'") }
        func field(_ id: String, _ col: String) -> String? { scalar(h, "SELECT \(col) FROM tasks WHERE id='\(id)'") }
        func row(_ id: String, _ upd: String, title: String = "remote") -> SyncRow {
            SyncRow(id: id, title: title, status: "done", created_at: "2026-01-01T00:00:00.000Z", updated_at: upd)
        }

        // every write sets updated_at + dirty
        let id = try await TaskStore.createEntry(task: "mine", estimatedMinutes: 5, isQueued: true)
        assert(dirty(id) == "1" && field(id, "updated_at")!.count == 24, "create marks dirty with ms timestamp")
        let t0 = field(id, "updated_at")!
        try await Task.sleep(nanoseconds: 5_000_000)
        try await TaskStore.markStarted(taskId: id)
        assert(field(id, "updated_at")! > t0, "update bumps updated_at")
        try await TaskStore.archiveEntry(taskId: id)
        assert(field(id, "deleted_at") != nil && dirty(id) == "1", "soft delete is a dirty write")

        // clearDirty only if updated_at unchanged since push
        let pushed = try TaskStore.fetchDirty()
        assert(pushed.count == 1 && pushed[0].deleted_at != nil)
        try await Task.sleep(nanoseconds: 5_000_000)
        try await TaskStore.pauseEntry(taskId: id, actualSeconds: 1)   // edit mid-flight
        try TaskStore.clearDirty(pushed)
        assert(dirty(id) == "1", "edited during push stays dirty")
        try TaskStore.clearDirty(try TaskStore.fetchDirty())
        assert(dirty(id) == "0")

        // merge rules
        try TaskStore.upsertRemote([row("r1", "2026-06-01T00:00:00.000Z")])
        assert(field("r1", "title") == "remote" && dirty("r1") == "0", "unknown remote row inserted clean")
        try TaskStore.upsertRemote([row("r1", "2026-07-01T00:00:00.000Z", title: "newer")])
        assert(field("r1", "title") == "newer", "remote newer wins")
        try TaskStore.upsertRemote([row("r1", "2026-05-01T00:00:00.000Z", title: "older")])
        assert(field("r1", "title") == "newer", "remote older ignored")
        try TaskStore.upsertRemote([row("r1", "2026-07-01T00:00:00.000Z", title: "same")])
        assert(field("r1", "title") == "newer", "equal timestamp ignored")

        let mine = try await TaskStore.createEntry(task: "local edit", estimatedMinutes: 5)
        try TaskStore.upsertRemote([row(mine, "2020-01-01T00:00:00.000Z", title: "stale remote")])
        assert(field(mine, "title") == "local edit" && dirty(mine) == "1", "dirty local row not overwritten by older remote")
        try TaskStore.upsertRemote([row(mine, "2099-01-01T00:00:00.000Z", title: "future remote")])
        assert(field(mine, "title") == "future remote" && dirty(mine) == "0", "newer remote wins over dirty local")
        try TaskStore.upsertRemote([SyncRow(id: "bad", title: "x", status: "bogus", created_at: "x", updated_at: "2030")])
        assert(field("bad", "id") == nil, "invalid row skipped, not fatal")

        // queued rows round-trip into the queue source
        try TaskStore.upsertRemote([SyncRow(id: "q1", title: "from laptop B", status: "queued", created_at: "2026-02-01T00:00:00.000Z", updated_at: "2026-02-01T00:00:00.000Z")])
        let queued = try await TaskStore.fetchQueued()
        assert(queued.contains { $0.id == "q1" && $0.title == "from laptop B" })

        // wire format: nulls present as JSON null
        let json = String(data: try JSONEncoder().encode(row("w", "u")), encoding: .utf8)!
        assert(json.contains("\"started_at\":null") && json.contains("\"deleted_at\":null"), json)

        // engine: push dirty, clear, pull, advance since
        final class Fake: SyncTransport {
            var pushed: [[SyncRow]] = []; var fail = false; var remote: [SyncRow] = []; var sinceSeen: String?
            func pull(since: String) async throws -> (rows: [SyncRow], now: String) {
                if fail { throw URLError(.notConnectedToInternet) }
                sinceSeen = since; return (remote, "NOW1")
            }
            func push(_ rows: [SyncRow]) async throws { if fail { throw URLError(.notConnectedToInternet) }; pushed.append(rows) }
        }
        let f = Fake()
        f.fail = true
        _ = try await TaskStore.createEntry(task: "offline edit", estimatedMinutes: 5)
        let before = try TaskStore.fetchDirty().count
        assert(before > 0)
        do { _ = try await SyncEngine.run(transport: f, since: "S0"); assert(false, "should throw") } catch {}
        let still = try TaskStore.fetchDirty().count
        assert(still == before, "network error keeps dirty")

        f.fail = false
        f.remote = [row("r2", "2026-08-01T00:00:00.000Z")]
        let next = try await SyncEngine.run(transport: f, since: "S0")
        assert(next == "NOW1" && f.sinceSeen == "S0")
        let left = try TaskStore.fetchDirty()
        assert(f.pushed.flatMap { $0 }.count == before && left.isEmpty, "pushed and cleared")
        assert(field("r2", "title") == "remote", "pulled row merged")

        // batching: 1200 dirty rows go out in 500/500/200
        for i in 0..<1200 { try TaskStore.upsertRemote([row("bulk\(i)", "2026-09-01T00:00:00.000Z")]) }
        sqlite3_exec(h, "UPDATE tasks SET dirty=1 WHERE id LIKE 'bulk%'", nil, nil, nil)
        let f2 = Fake()
        _ = try await SyncEngine.run(transport: f2, since: nil)
        assert(f2.pushed.map(\.count) == [500, 500, 200] && f2.sinceSeen == SyncEngine.epoch, "\(f2.pushed.map(\.count))")
        print("sync merge OK")
    }

    static func roundTrip() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ts-\(UUID().uuidString)")
        TaskStore.dbURL = dir.appendingPathComponent("sub/intervals.sqlite")

        let q = try await TaskStore.createEntry(task: "queued one", estimatedMinutes: 10, isQueued: true)
        let e0 = try await TaskStore.fetchTodayEntries()
        assert(e0.isEmpty, "queued must not be fetched")

        try await TaskStore.markStarted(taskId: q)
        let run = try await TaskStore.fetchTodayEntries()
        assert(run.count == 1 && !run[0].finished && !run[0].isPaused && run[0].startedAt != nil && run[0].estimatedMinutes == 10)

        try await TaskStore.pauseEntry(taskId: q, actualSeconds: 90)
        let p = try await TaskStore.fetchTodayEntries()
        assert(p[0].isPaused && p[0].actualSeconds == 90 && p[0].actualMinutes == 1 && p[0].remainingMinutes == 9)

        try await TaskStore.pauseEntry(taskId: q, actualSeconds: 90, comments: "parked note")
        let c1 = try await TaskStore.fetchTodayEntries()[0].comments
        assert(c1 == "parked note", "park keeps the review note")
        try await TaskStore.pauseEntry(taskId: q, actualSeconds: 90)
        let c2 = try await TaskStore.fetchTodayEntries()[0].comments
        assert(c2 == "parked note", "pause without a note keeps the old one")

        try await TaskStore.updateEntry(taskId: q, actualSeconds: 600, finished: true, comments: "it's \"fine\"; DROP")
        let d = try await TaskStore.fetchTodayEntries()
        assert(d[0].finished && !d[0].isPaused && d[0].actualSeconds == 600 && d[0].comments == "it's \"fine\"; DROP")

        let direct = try await TaskStore.createEntry(task: "direct", estimatedMinutes: 5)
        let e2 = try await TaskStore.fetchTodayEntries()
        assert(e2.count == 2)

        let running = try TaskStore.fetchRunning()
        assert(running.count == 1 && running[0].id == direct && running[0].estimatedMinutes == 5 && running[0].startedAt != nil)
        try TaskStore.saveProgress(taskId: direct, actualSeconds: 42)
        let kept = try await TaskStore.fetchTodayEntries().first { $0.id == direct }!
        assert(kept.actualSeconds == 42 && !kept.finished && !kept.isPaused, "saveProgress keeps running")

        try await TaskStore.archiveEntry(taskId: q)
        let after = try await TaskStore.fetchTodayEntries()
        assert(after.count == 1 && after[0].id == direct)

        // schema contract
        var h: OpaquePointer?
        sqlite3_open(TaskStore.dbURL.path, &h)
        var s: OpaquePointer?
        sqlite3_prepare_v2(h, "PRAGMA user_version", -1, &s, nil); sqlite3_step(s)
        assert(sqlite3_column_int(s, 0) == 2); sqlite3_finalize(s)
        sqlite3_prepare_v2(h, "PRAGMA journal_mode", -1, &s, nil); sqlite3_step(s)
        assert(String(cString: sqlite3_column_text(s, 0)) == "wal"); sqlite3_finalize(s)
        sqlite3_prepare_v2(h, "SELECT deleted_at FROM tasks WHERE id=?", -1, &s, nil)
        sqlite3_bind_text(s, 1, q, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)); sqlite3_step(s)
        assert(sqlite3_column_text(s, 0) != nil, "soft delete keeps row")
        print("TaskStore round-trip OK")
    }
}
