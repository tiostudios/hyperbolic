import Foundation
import SQLite3

@main struct Test {
    static func main() async throws {
        switch CommandLine.arguments.dropFirst().first {
        case "migrate": try await migrate()
        case "sync": try await sync()
        case "migrate3": try await migrate3()
        case "migrate4": try await migrate4()
        case "migrate5": try await migrate5()
        case "migrate6": try await migrate6()
        case "migrate7": try await migrate7()
        case "overtime": try await overtime()
        case "backlog": try await backlog()
        case "runs": try await runs()
        case "crossmac": try await crossMac()
        case "unstart": try await unstart()
        case "requeue": try await requeue()
        case "live": live()
        default: try await roundTrip()
        }
    }

    static func rawOpen(_ url: URL) -> OpaquePointer? { var h: OpaquePointer?; sqlite3_open(url.path, &h); return h }
    static func scalar(_ h: OpaquePointer?, _ sql: String) -> String? {
        var s: OpaquePointer?; sqlite3_prepare_v2(h, sql, -1, &s, nil); defer { sqlite3_finalize(s) }
        guard sqlite3_step(s) == SQLITE_ROW, let t = sqlite3_column_text(s, 0) else { return nil }
        return String(cString: t)
    }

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
        let q = try await TaskStore.fetchQueued()
        assert(q.count == 1 && q[0].id == "c")

        let h2 = rawOpen(url)
        assert(scalar(h2, "PRAGMA user_version") == "7")
        assert(scalar(h2, "SELECT count(*) FROM tasks WHERE check_in_minutes IS NULL AND planned_start IS NULL") == "3", "v1 rows get the v3 and v4 columns too")
        assert(scalar(h2, "SELECT count(*) FROM tasks WHERE planned_minutes = estimated_minutes") == "3", "v1 rows get planned_minutes backfilled")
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
        _ = try await TaskStore.fetchQueued()
        let h = rawOpen(TaskStore.dbURL)
        func dirty(_ id: String) -> String? { scalar(h, "SELECT dirty FROM tasks WHERE id='\(id)'") }
        func field(_ id: String, _ col: String) -> String? { scalar(h, "SELECT \(col) FROM tasks WHERE id='\(id)'") }
        func row(_ id: String, _ upd: String, title: String = "remote") -> SyncRow {
            SyncRow(id: id, title: title, status: "done", created_at: "2026-01-01T00:00:00.000Z", updated_at: upd)
        }

        let id = try await TaskStore.createEntry(task: "mine", estimatedMinutes: 5, isQueued: true)
        assert(dirty(id) == "1" && field(id, "updated_at")!.count == 24, "create marks dirty with ms timestamp")
        let t0 = field(id, "updated_at")!
        try await Task.sleep(nanoseconds: 5_000_000)
        _ = try TaskStore.startRun(id: id, title: "mine", estimatedMinutes: 5, startedAt: Date(), checkInMinutes: 10)
        assert(field(id, "updated_at")! > t0, "update bumps updated_at")
        try await TaskStore.archiveEntry(taskId: id)
        assert(field(id, "deleted_at") != nil && dirty(id) == "1", "soft delete is a dirty write")

        let pushed = try TaskStore.fetchDirty()
        assert(pushed.count == 1 && pushed[0].deleted_at != nil)
        try await Task.sleep(nanoseconds: 5_000_000)
        try TaskStore.pauseEntry(taskId: id, actualSeconds: 1)
        try TaskStore.clearDirty(pushed)
        assert(dirty(id) == "1", "edited during push stays dirty")
        try TaskStore.clearDirty(try TaskStore.fetchDirty())
        assert(dirty(id) == "0")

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

        try TaskStore.upsertRemote([SyncRow(id: "q1", title: "from laptop B", status: "queued", created_at: "2026-02-01T00:00:00.000Z", updated_at: "2026-02-01T00:00:00.000Z")])
        let queued = try await TaskStore.fetchQueued()
        assert(queued.contains { $0.id == "q1" && $0.title == "from laptop B" })

        let json = String(data: try JSONEncoder().encode(row("w", "u")), encoding: .utf8)!
        assert(json.contains("\"started_at\":null") && json.contains("\"deleted_at\":null") && json.contains("\"check_in_minutes\":null") && json.contains("\"planned_start\":null"), json)
        var ci = row("ci", "2026-06-01T00:00:00.000Z"); ci.check_in_minutes = 15
        let back = try JSONDecoder().decode(SyncRow.self, from: try JSONEncoder().encode(ci))
        assert(back == ci, "check_in_minutes survives JSON")
        let old = try JSONDecoder().decode(SyncRow.self, from: Data(json.replacingOccurrences(of: ",\"check_in_minutes\":null", with: "").replacingOccurrences(of: ",\"planned_start\":null", with: "").utf8))
        assert(old.check_in_minutes == nil, "missing key decodes as nil")
        try TaskStore.upsertRemote([ci])
        assert(field("ci", "check_in_minutes") == "15", "pulled check-in stored")
        sqlite3_exec(h, "UPDATE tasks SET dirty=1 WHERE id='ci'", nil, nil, nil)
        let dirtyCi = try TaskStore.fetchDirty().first { $0.id == "ci" }
        assert(dirtyCi?.check_in_minutes == 15, "pushed check-in read back")
        sqlite3_exec(h, "UPDATE tasks SET dirty=0 WHERE id='ci'", nil, nil, nil)

        let at = Date(timeIntervalSince1970: 1_800_000_000.25)
        let pq = try await TaskStore.createEntry(task: "pinned", estimatedMinutes: 30, isQueued: true, plannedStart: at)
        assert(field(pq, "planned_start") == "2027-01-15T08:00:00.250Z", field(pq, "planned_start") ?? "nil")
        let pqRow = try await TaskStore.fetchQueued().first { $0.id == pq }
        assert(pqRow?.plannedStart == at, "queue reads the pin")
        sqlite3_exec(h, "UPDATE tasks SET dirty=0 WHERE id='\(pq)'", nil, nil, nil)
        let later = at.addingTimeInterval(1800)
        try TaskStore.setPlannedStart(taskId: pq, later)
        let pushedPin = try TaskStore.fetchDirty().first { $0.id == pq }?.planned_start
        assert(dirty(pq) == "1" && pushedPin == "2027-01-15T08:30:00.250Z", "move is a dirty write that pushes the pin")
        var ps = row("ps", "2026-06-01T00:00:00.000Z"); ps.status = "queued"; ps.planned_start = "2026-06-01T15:30:00.000Z"
        let psBack = try JSONDecoder().decode(SyncRow.self, from: try JSONEncoder().encode(ps))
        assert(psBack == ps, "planned_start survives JSON")
        try TaskStore.upsertRemote([ps])
        assert(field("ps", "planned_start") == "2026-06-01T15:30:00.000Z", "pulled pin stored")
        ps.planned_start = nil; ps.updated_at = "2026-06-02T00:00:00.000Z"
        try TaskStore.upsertRemote([ps])
        assert(field("ps", "planned_start") == nil, "remote unpin lands")
        assert(json.contains("\"planned_minutes\":null"), json)
        var pm = row("pm", "2026-06-01T00:00:00.000Z"); pm.estimated_minutes = 83; pm.planned_minutes = 30
        let pmBack = try JSONDecoder().decode(SyncRow.self, from: try JSONEncoder().encode(pm))
        assert(pmBack == pm, "planned_minutes survives JSON")
        try TaskStore.upsertRemote([pm])
        assert(field("pm", "planned_minutes") == "30" && field("pm", "estimated_minutes") == "83", "pulled plan stored")
        sqlite3_exec(h, "UPDATE tasks SET dirty=1 WHERE id='pm'", nil, nil, nil)
        let pmPushed = try TaskStore.fetchDirty().first { $0.id == "pm" }
        assert(pmPushed?.planned_minutes == 30, "pushed plan read back")
        let noPin = try JSONDecoder().decode(SyncRow.self, from: Data(#"{"id":"o","title":"t","estimated_minutes":1,"actual_seconds":0,"status":"queued","comments":"","created_at":"c","updated_at":"u"}"#.utf8))
        assert(noPin.planned_start == nil && noPin.planned_minutes == nil, "missing key decodes as nil")
        try TaskStore.clearDirty(try TaskStore.fetchDirty())

        nonisolated final class Fake: SyncTransport {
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

        for i in 0..<1200 { try TaskStore.upsertRemote([row("bulk\(i)", "2026-09-01T00:00:00.000Z")]) }
        sqlite3_exec(h, "UPDATE tasks SET dirty=1 WHERE id LIKE 'bulk%'", nil, nil, nil)
        let f2 = Fake()
        _ = try await SyncEngine.run(transport: f2, since: nil)
        assert(f2.pushed.map(\.count) == [500, 500, 200] && f2.sinceSeen == SyncEngine.epoch, "\(f2.pushed.map(\.count))")
        print("sync merge OK")
    }

    static func migrate3() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("v2-\(UUID().uuidString)/intervals.sqlite")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let h = rawOpen(url)
        let v2 = """
            CREATE TABLE tasks(id TEXT PRIMARY KEY, title TEXT NOT NULL, estimated_minutes INTEGER NOT NULL,
              actual_seconds INTEGER NOT NULL DEFAULT 0,
              status TEXT NOT NULL CHECK(status IN ('queued','running','paused','done','not_done')),
              comments TEXT NOT NULL DEFAULT '', created_at TEXT NOT NULL, started_at TEXT, finished_at TEXT, deleted_at TEXT,
              updated_at TEXT NOT NULL DEFAULT '', dirty INTEGER NOT NULL DEFAULT 0);
            PRAGMA user_version = 2;
            INSERT INTO tasks VALUES('r','run',30,0,'running','','2026-01-02T10:00:00Z','2026-01-02T10:01:00Z',NULL,NULL,'2026-01-02T10:01:00.000Z',0);
            """
        assert(sqlite3_exec(h, v2, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(h)
        TaskStore.dbURL = url
        let running = try TaskStore.fetchRunning()
        assert(running.count == 1 && running[0].checkInMinutes == nil && running[0].estimatedMinutes == 30)
        let h2 = rawOpen(url)
        assert(scalar(h2, "PRAGMA user_version") == "7")
        assert(scalar(h2, "SELECT count(*) FROM tasks WHERE dirty=1") == "0", "v3 migration must not re-upload rows")
        assert(scalar(h2, "SELECT updated_at FROM tasks WHERE id='r'") == "2026-01-02T10:01:00.000Z")
        sqlite3_close(h2)
        print("v3 migration OK")
    }

    static func migrate4() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("v3-\(UUID().uuidString)/intervals.sqlite")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let h = rawOpen(url)
        let v3 = """
            CREATE TABLE tasks(id TEXT PRIMARY KEY, title TEXT NOT NULL, estimated_minutes INTEGER NOT NULL,
              actual_seconds INTEGER NOT NULL DEFAULT 0,
              status TEXT NOT NULL CHECK(status IN ('queued','running','paused','done','not_done')),
              comments TEXT NOT NULL DEFAULT '', created_at TEXT NOT NULL, started_at TEXT, finished_at TEXT, deleted_at TEXT,
              updated_at TEXT NOT NULL DEFAULT '', dirty INTEGER NOT NULL DEFAULT 0, check_in_minutes INTEGER);
            PRAGMA user_version = 3;
            INSERT INTO tasks VALUES('q','later',60,0,'queued','note','2026-01-02T10:00:00Z',NULL,NULL,NULL,'2026-01-02T10:00:00.000Z',0,15);
            """
        assert(sqlite3_exec(h, v3, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(h)
        TaskStore.dbURL = url
        let q = try await TaskStore.fetchQueued()
        assert(q.count == 1 && q[0].id == "q" && q[0].estimatedMinutes == 60 && q[0].plannedStart == nil)
        let h2 = rawOpen(url)
        assert(scalar(h2, "PRAGMA user_version") == "7")
        assert(scalar(h2, "SELECT count(*) FROM tasks WHERE dirty=1") == "0", "v4 migration must not re-upload rows")
        assert(scalar(h2, "SELECT check_in_minutes||comments||updated_at FROM tasks WHERE id='q'") == "15note2026-01-02T10:00:00.000Z", "row intact")
        sqlite3_close(h2)
        let h3 = rawOpen(url)
        assert(sqlite3_exec(h3, "SELECT planned_start FROM tasks", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(h3)
        print("v4 migration OK")
    }

    static func migrate5() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("v4-\(UUID().uuidString)/intervals.sqlite")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let h = rawOpen(url)
        let v4 = """
            CREATE TABLE tasks(id TEXT PRIMARY KEY, title TEXT NOT NULL, estimated_minutes INTEGER NOT NULL,
              actual_seconds INTEGER NOT NULL DEFAULT 0,
              status TEXT NOT NULL CHECK(status IN ('queued','running','paused','done','not_done')),
              comments TEXT NOT NULL DEFAULT '', created_at TEXT NOT NULL, started_at TEXT, finished_at TEXT, deleted_at TEXT,
              updated_at TEXT NOT NULL DEFAULT '', dirty INTEGER NOT NULL DEFAULT 0, check_in_minutes INTEGER, planned_start TEXT);
            PRAGMA user_version = 4;
            INSERT INTO tasks VALUES('d','done',83,4980,'done','','2026-01-02T10:00:00Z','2026-01-02T10:00:00Z','2026-01-02T11:23:00Z',NULL,'2026-01-02T11:23:00.000Z',0,NULL,NULL);
            INSERT INTO tasks VALUES('q','later',60,0,'queued','','2026-01-02T10:00:00Z',NULL,NULL,NULL,'2026-01-02T10:00:00.000Z',0,NULL,'2026-01-02T15:00:00.000Z');
            """
        assert(sqlite3_exec(h, v4, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(h)
        TaskStore.dbURL = url
        _ = try await TaskStore.fetchQueued()
        let h2 = rawOpen(url)
        assert(scalar(h2, "PRAGMA user_version") == "7")
        assert(scalar(h2, "SELECT group_concat(id||planned_minutes, ',') FROM (SELECT * FROM tasks ORDER BY id)") == "d83,q60", "backfill = estimated_minutes")
        assert(scalar(h2, "SELECT count(*) FROM tasks WHERE dirty=1") == "0", "v5 migration must not re-upload rows")
        assert(scalar(h2, "SELECT planned_start||updated_at FROM tasks WHERE id='q'") == "2026-01-02T15:00:00.000Z2026-01-02T10:00:00.000Z", "row intact")
        sqlite3_close(h2)
        print("v5 migration OK")
    }

    static func migrate6() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("v5-\(UUID().uuidString)/intervals.sqlite")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let h = rawOpen(url)
        let v5 = """
            CREATE TABLE tasks(id TEXT PRIMARY KEY, title TEXT NOT NULL, estimated_minutes INTEGER NOT NULL,
              actual_seconds INTEGER NOT NULL DEFAULT 0,
              status TEXT NOT NULL CHECK(status IN ('queued','running','paused','done','not_done')),
              comments TEXT NOT NULL DEFAULT '', created_at TEXT NOT NULL, started_at TEXT, finished_at TEXT, deleted_at TEXT,
              updated_at TEXT NOT NULL DEFAULT '', dirty INTEGER NOT NULL DEFAULT 0, check_in_minutes INTEGER, planned_start TEXT, planned_minutes INTEGER);
            PRAGMA user_version = 5;
            INSERT INTO tasks VALUES('d','done',83,4980,'done','','2026-01-02T10:00:00Z','2026-01-02T10:00:00Z','2026-01-02T11:23:00Z',NULL,'2026-01-02T11:23:00.000Z',0,NULL,NULL,30);
            INSERT INTO tasks VALUES('q','later',60,0,'queued','n','2026-01-02T10:00:00Z',NULL,NULL,NULL,'2026-01-02T10:00:00.000Z',0,NULL,'2026-01-02T15:00:00.000Z',60);
            """
        assert(sqlite3_exec(h, v5, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(h)
        TaskStore.dbURL = url
        let q = try await TaskStore.fetchQueued()
        assert(q.map(\.id) == ["q"], "existing queued rows stay on the plan")
        let none = try TaskStore.fetchBacklog()
        assert(none.isEmpty)
        let h2 = rawOpen(url)
        assert(scalar(h2, "PRAGMA user_version") == "7")
        assert(scalar(h2, "SELECT group_concat(id||backlog||planned_minutes, ',') FROM (SELECT * FROM tasks ORDER BY id)") == "d030,q060", "backlog defaults to 0, plan kept")
        assert(scalar(h2, "SELECT count(*) FROM tasks WHERE dirty=1") == "0", "v6 migration must not re-upload rows")
        assert(scalar(h2, "SELECT planned_start||updated_at||comments FROM tasks WHERE id='q'") == "2026-01-02T15:00:00.000Z2026-01-02T10:00:00.000Zn", "row intact")
        sqlite3_close(h2)
        print("v6 migration OK")
    }

    static func migrate7() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("v6-\(UUID().uuidString)/intervals.sqlite")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let h = rawOpen(url)
        let v6 = """
            CREATE TABLE tasks(id TEXT PRIMARY KEY, title TEXT NOT NULL, estimated_minutes INTEGER NOT NULL,
              actual_seconds INTEGER NOT NULL DEFAULT 0,
              status TEXT NOT NULL CHECK(status IN ('queued','running','paused','done','not_done')),
              comments TEXT NOT NULL DEFAULT '', created_at TEXT NOT NULL, started_at TEXT, finished_at TEXT, deleted_at TEXT,
              updated_at TEXT NOT NULL DEFAULT '', dirty INTEGER NOT NULL DEFAULT 0, check_in_minutes INTEGER, planned_start TEXT, planned_minutes INTEGER,
              backlog INTEGER NOT NULL DEFAULT 0);
            PRAGMA user_version = 6;
            INSERT INTO tasks VALUES('d','done',83,4980,'done','','2026-01-02T10:00:00Z','2026-01-02T10:00:00Z','2026-01-02T11:23:00Z',NULL,'2026-01-02T11:23:00.000Z',0,NULL,NULL,30,0);
            INSERT INTO tasks VALUES('b','idea',20,0,'queued','n','2026-01-02T10:00:00Z',NULL,NULL,NULL,'2026-01-02T10:00:00.000Z',0,NULL,NULL,20,1);
            """
        assert(sqlite3_exec(h, v6, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(h)
        TaskStore.dbURL = url
        let bl = try TaskStore.fetchBacklog()
        assert(bl.map(\.id) == ["b"], "backlog kept")
        let h2 = rawOpen(url)
        assert(scalar(h2, "PRAGMA user_version") == "7")
        assert(scalar(h2, "SELECT group_concat(id||extensions||backlog||planned_minutes, ',') FROM (SELECT * FROM tasks ORDER BY id)") == "b0120,d0030", "extensions defaults to 0, rest kept")
        assert(scalar(h2, "SELECT count(*) FROM tasks WHERE dirty=1") == "0", "v7 migration must not re-upload rows")
        assert(scalar(h2, "SELECT actual_seconds||updated_at||comments FROM tasks WHERE id='d'") == "49802026-01-02T11:23:00.000Z", "row intact")
        sqlite3_close(h2)
        print("v7 migration OK")
    }

    static func overtime() async throws {
        TaskStore.dbURL = FileManager.default.temporaryDirectory.appendingPathComponent("ot-\(UUID().uuidString)/intervals.sqlite")
        _ = try TaskStore.fetchRunning()
        let h = rawOpen(TaskStore.dbURL)
        func field(_ id: String, _ col: String) -> String? { scalar(h, "SELECT \(col) FROM tasks WHERE id='\(id)'") }
        func settle() async throws { try await Task.sleep(nanoseconds: 50_000_000) }
        func near(_ a: Int, _ b: Int) -> Bool { abs(a - b) <= 2 }
        let iso = ISO8601DateFormatter()
        func ago(_ s: Int) -> String { iso.string(from: Date().addingTimeInterval(-TimeInterval(s))) }
        func timedOutRun(_ name: String, overtime: Int, _ m: IntervalTimerManager) -> String {
            m.startQueued(QueueTask(name: name, minutes: 15))
            let id = m.activeTaskId!
            sqlite3_exec(h, "UPDATE tasks SET started_at='\(ago(15 * 60 + overtime))' WHERE id='\(id)'", nil, nil, nil)
            m.syncRunning()
            return id
        }

        let m = IntervalTimerManager()
        try await settle()
        let a = timedOutRun("four over", overtime: 240, m)
        assert(m.phase == .review && m.timedOut, "past the end opens Time's up")
        assert(near(m.actualSecondsWorked, 1140) && near(m.overtimeSeconds, 240), "worked includes overtime: \(m.actualSecondsWorked)")
        assert(m.formattedOvertime.hasPrefix("+4:0") && m.formattedOvertime.hasSuffix(" over"), m.formattedOvertime)
        assert(abs(m.reviewRatio - 19.0 / 15) < 0.01, "ratio uses worked incl. overtime: \(m.reviewRatio)")
        m.submitReview(finished: true)
        try await settle()
        assert(m.phase == .idle && field(a, "status") == "done" && near(Int(field(a, "actual_seconds")!)!, 1140), "saved actual = planned + 4m, not capped at 900")

        sqlite3_exec(h, "INSERT INTO tasks(id,title,estimated_minutes,planned_minutes,status,created_at,started_at,updated_at) VALUES('R','restored',15,15,'running','\(ago(1500))','\(ago(1500))','2026-01-01T00:00:00.000Z')", nil, nil, nil)
        let relaunched = IntervalTimerManager()
        try await settle()
        assert(relaunched.phase == .review && relaunched.activeTaskId == "R" && relaunched.timedOut, "restored past its end opens Time's up")
        let atRestore = relaunched.actualSecondsWorked
        assert(near(atRestore, 1500) && near(relaunched.overtimeSeconds, 600), "restore counts from started_at, not capped: \(atRestore)")
        try await Task.sleep(nanoseconds: 1_300_000_000)
        relaunched.submitReview(finished: true)
        try await settle()
        assert(Int(field("R", "actual_seconds")!)! >= atRestore + 1, "restored run keeps counting until save")

        let p = IntervalTimerManager()
        try await settle()
        let s = timedOutRun("long gap stop", overtime: 20 * 60, p)
        p.submitReview(finished: true)
        try await settle()
        assert(p.phase == .review && p.pendingSave != nil && field(s, "status") == "running", "over 15 min asks before saving")
        p.resolveOvertime(stillWorking: false)
        try await settle()
        assert(p.phase == .idle && field(s, "status") == "done" && field(s, "actual_seconds") == "900", "No saves the time's-up value: \(field(s, "actual_seconds")!)")

        let y = timedOutRun("long gap yes", overtime: 20 * 60, p)
        p.submitReview(finished: false)
        assert(p.pendingSave?.finished == false, "Not done asks too")
        p.resolveOvertime(stillWorking: true)
        try await settle()
        assert(field(y, "status") == "not_done" && near(Int(field(y, "actual_seconds")!)!, 2100), "Yes counts the overtime")

        let e = timedOutRun("extend clears ask", overtime: 20 * 60 + 30, p)
        p.submitReview(finished: true)
        p.extend()
        assert(p.phase == .running && p.pendingSave == nil && field(e, "estimated_minutes") == "41" && field(e, "extensions") == "1", "extend in review continues from real elapsed")
        p.cancel()

        let short = timedOutRun("under 15", overtime: 14 * 60, p)
        p.submitReview(finished: true)
        try await settle()
        assert(p.pendingSave == nil && field(short, "status") == "done", "14 min over saves without asking")
        let k = timedOutRun("keep going", overtime: 20 * 60, p)
        let workedAtReview = p.actualSecondsWorked
        p.keepGoing()
        assert(p.phase == .running && p.inOvertime && p.pendingSave == nil, "Keep going returns to running in overtime")
        assert(near(p.actualSecondsWorked, workedAtReview) && near(p.overtimeSeconds, 1200), "Keep going loses nothing: \(p.actualSecondsWorked)")
        assert(field(k, "status") == "running" && field(k, "extensions") == "1" && field(k, "estimated_minutes") == "15", "Keep going counts as an extension, estimate unchanged")
        assert(p.formattedRemaining.hasPrefix("+20:0") && p.barLeft == 1 && p.barMarks.isEmpty, "overtime counts up on a full bar: \(p.formattedRemaining)")
        let kept = IntervalTimerManager()
        try await settle()
        assert(kept.phase == .running && kept.inOvertime && kept.activeTaskId == k, "restore of a kept-going run stays running in overtime")
        let restoredOver = kept.overtimeSeconds
        try await Task.sleep(nanoseconds: 1_300_000_000)
        kept.syncRunning()
        assert(kept.phase == .running && kept.overtimeSeconds >= restoredOver + 1, "restored overtime keeps counting up")
        p.finishEarly()
        p.submitReview(finished: true)
        try await settle()
        assert(p.pendingSave == nil && field(k, "status") == "done" && Int(field(k, "actual_seconds")!)! >= 2100, "Done after Keep going saves full elapsed without the long-gap question")

        let c = timedOutRun("keep going other mac", overtime: 5 * 60, p)
        let other = IntervalTimerManager()
        try await settle()
        assert(other.phase == .review && other.activeTaskId == c, "other Mac sees Time's up")
        p.keepGoing()
        other.syncRunning()
        assert(other.phase == .running && other.inOvertime, "other Mac follows Keep going into overtime")
        p.cancel()

        let x = timedOutRun("keep going then extend", overtime: 3 * 60, p)
        p.keepGoing()
        p.extend()
        assert(p.phase == .running && !p.inOvertime && field(x, "estimated_minutes") == "23" && field(x, "extensions") == "2", "extend from overtime is a normal countdown")
        p.cancel()
        print("overtime OK")
    }

    static func backlog() async throws {
        TaskStore.dbURL = FileManager.default.temporaryDirectory.appendingPathComponent("bl-\(UUID().uuidString)/intervals.sqlite")
        _ = try TaskStore.fetchBacklog()
        let h = rawOpen(TaskStore.dbURL)
        func field(_ id: String, _ col: String) -> String? { scalar(h, "SELECT \(col) FROM tasks WHERE id='\(id)'") }

        let b = try await TaskStore.createEntry(task: "someday", estimatedMinutes: 60, plannedStart: Date(), backlog: true)
        assert(field(b, "status") == "queued" && field(b, "backlog") == "1" && field(b, "started_at") == nil && field(b, "planned_start") == nil && field(b, "dirty") == "1")
        let q0 = try await TaskStore.fetchQueued(), b0 = try TaskStore.fetchBacklog(), t0 = try await TaskStore.fetchTodayEntries()
        assert(q0.isEmpty, "backlog never reaches the queue")
        assert(b0.map(\.id) == [b])
        assert(t0.isEmpty, "backlog never counts as today's work")
        let pushed = try TaskStore.fetchDirty().first { $0.id == b }
        assert(pushed?.backlog == 1, "backlog flag pushed")
        let json = String(data: try JSONEncoder().encode(pushed!), encoding: .utf8)!
        assert(json.contains("\"backlog\":1"), json)
        try TaskStore.clearDirty(try TaskStore.fetchDirty())

        try TaskStore.planBacklog(taskId: b)
        assert(field(b, "backlog") == "0" && field(b, "dirty") == "1" && field(b, "planned_start") == nil)
        let q = try await TaskStore.fetchQueued()
        assert(q.count == 1 && q[0].id == b && q[0].plannedStart == nil, "planned item flows unpinned")
        let b1 = try TaskStore.fetchBacklog(), d1 = try TaskStore.fetchDirty()
        assert(b1.isEmpty)
        assert(d1.first { $0.id == b }?.backlog == 0, "plan pushes backlog=0")
        try TaskStore.clearDirty(try TaskStore.fetchDirty())

        let r = SyncRow(id: "rb", title: "from B", created_at: "2026-02-01T00:00:00.000Z", updated_at: "2026-02-01T00:00:00.000Z", backlog: 1)
        let rBack = try JSONDecoder().decode(SyncRow.self, from: try JSONEncoder().encode(r))
        assert(rBack == r, "backlog survives JSON")
        try TaskStore.upsertRemote([r])
        assert(field("rb", "backlog") == "1" && field("rb", "dirty") == "0", "pulled backlog stored")
        let b2 = try TaskStore.fetchBacklog(), q2 = try await TaskStore.fetchQueued()
        assert(b2.map(\.id) == ["rb"] && !q2.contains { $0.id == "rb" })
        var planned = r; planned.backlog = 0; planned.updated_at = "2026-02-02T00:00:00.000Z"
        try TaskStore.upsertRemote([planned])
        let q3 = try await TaskStore.fetchQueued()
        assert(field("rb", "backlog") == "0" && q3.contains { $0.id == "rb" }, "remote plan lands")
        let old = try JSONDecoder().decode(SyncRow.self, from: Data(#"{"id":"o","title":"t","estimated_minutes":1,"actual_seconds":0,"status":"queued","comments":"","created_at":"2026-02-01T00:00:00.000Z","updated_at":"2026-02-01T00:00:00.000Z"}"#.utf8))
        assert(old.backlog == nil, "missing key decodes as nil")
        try TaskStore.upsertRemote([old])
        assert(field("o", "backlog") == "0", "old-client row lands on the plan")
        assert(old.extensions == nil && field("o", "extensions") == "0", "missing extensions lands as 0")
        var ext = SyncRow(id: "ex", title: "extended on B", status: "done", created_at: "2026-02-01T00:00:00.000Z", updated_at: "2026-02-01T00:00:00.000Z", extensions: 3)
        let extBack = try JSONDecoder().decode(SyncRow.self, from: try JSONEncoder().encode(ext))
        assert(extBack == ext, "extensions survives JSON")
        try TaskStore.upsertRemote([ext])
        assert(field("ex", "extensions") == "3" && field("ex", "dirty") == "0", "pulled extensions stored")
        ext.extensions = nil; ext.title = "old client edit"; ext.updated_at = "2026-02-02T00:00:00.000Z"
        try TaskStore.upsertRemote([ext])
        assert(field("ex", "title") == "old client edit" && field("ex", "extensions") == "3", "a row without extensions keeps the count")

        let m = IntervalTimerManager()
        try await Task.sleep(nanoseconds: 50_000_000)
        m.addToBacklog(name: "  idea  ")
        try await Task.sleep(nanoseconds: 100_000_000)
        let item = m.backlog.first { $0.title == "idea" }!
        assert(!m.queue.contains { $0.taskId == item.id } && m.nextQueued?.taskId != item.id, "backlog stays off the queue and Up next")
        m.planBacklog(item)
        try await Task.sleep(nanoseconds: 100_000_000)
        assert(!m.backlog.contains { $0.id == item.id } && m.queue.contains { $0.taskId == item.id }, "planned item joins the queue")
        m.addToBacklog(name: "drop me")
        try await Task.sleep(nanoseconds: 100_000_000)
        let drop = m.backlog.first { $0.title == "drop me" }!
        m.removeFromBacklog(drop)
        try await Task.sleep(nanoseconds: 50_000_000)
        let b4 = try TaskStore.fetchBacklog()
        assert(field(drop.id, "deleted_at") != nil && b4.allSatisfy { $0.id != drop.id }, "delete is a soft delete")
        print("backlog OK")
    }

    static func runs() async throws {
        TaskStore.dbURL = FileManager.default.temporaryDirectory.appendingPathComponent("rn-\(UUID().uuidString)/intervals.sqlite")
        _ = try TaskStore.fetchRunning()
        let h = rawOpen(TaskStore.dbURL)
        func field(_ id: String, _ col: String) -> String? { scalar(h, "SELECT \(col) FROM tasks WHERE id='\(id)'") }
        func settle() async throws { try await Task.sleep(nanoseconds: 50_000_000) }
        func near(_ a: Int, _ b: Int) -> Bool { abs(a - b) <= 2 }
        let iso = ISO8601DateFormatter()
        func ago(_ s: Int) -> String { iso.string(from: Date().addingTimeInterval(-TimeInterval(s))) }

        let m = IntervalTimerManager()
        try await settle()
        m.startQueued(QueueTask(name: "write", minutes: 30))
        let id = m.activeTaskId!
        assert(m.phase == .running && field(id, "status") == "running" && field(id, "estimated_minutes") == "30")
        assert(field(id, "check_in_minutes") == "10" && m.checkInMinutesRunning == 10, "check-in rhythm stored")
        assert(field(id, "planned_minutes") == "30" && m.plannedMinutes == 30, "a direct start records the plan")

        sqlite3_exec(h, "UPDATE tasks SET dirty=0", nil, nil, nil)
        m.extend()
        assert(field(id, "estimated_minutes") == "35" && field(id, "dirty") == "1" && field(id, "extensions") == "1", "+5 persisted as a normal write and counted")
        assert(abs(m.barLeft - 1) < 0.01 && m.barMarks.count == 3, "+5 grows the whole-run bar")
        assert(IntervalTimerManager.barMarks(total: 3060, every: 600) == [600, 1200, 1800, 2400, 3000].map { $0 / 3060.0 }, "marks every 10 min back from the end")
        assert(IntervalTimerManager.barMarks(total: 1200, every: 600) == [0.5])
        assert(near(m.totalSecondsRemaining, 2100))
        assert(field(id, "planned_minutes") == "30" && m.plannedMinutes == 30, "+5 leaves the plan alone")
        m.resizeRun(minutes: 90)
        assert(field(id, "estimated_minutes") == "90" && field(id, "planned_minutes") == "30" && field(id, "extensions") == "1", "running resize leaves the plan and the extension count alone")
        m.extend()
        assert(field(id, "estimated_minutes") == "95" && field(id, "planned_minutes") == "30")
        m.nudgeExtend(by: -5)
        assert(m.extendAmount == 5, "extend amount floors at 5")
        for _ in 0..<20 { m.nudgeExtend(by: 5) }
        assert(m.extendAmount == 60, "extend amount caps at 60")
        m.nudgeExtend(by: -45)
        m.extend()
        assert(field(id, "estimated_minutes") == "110" && m.extendAmount == 5, "applies the chosen amount, then resets to 5")
        m.extend()
        assert(field(id, "extensions") == "4", "every extend counts")
        let pushedExt = try TaskStore.fetchDirty().first { $0.id == id }
        assert(pushedExt?.extensions == 4, "extensions pushed")
        let extJson = String(data: try JSONEncoder().encode(pushedExt!), encoding: .utf8)!
        assert(extJson.contains("\"extensions\":4"), extJson)

        let relaunched = IntervalTimerManager()
        try await settle()
        assert(relaunched.phase == .running && relaunched.activeTaskId == id && relaunched.estimatedTotalSeconds == 6900 && relaunched.plannedMinutes == 30, "relaunch keeps +5 and the plan")
        assert(near(relaunched.totalSecondsRemaining, 6900) && relaunched.checkInMinutesRunning == 10)

        let b = SyncRow(id: "B", title: "from B", estimated_minutes: 30, status: "running", created_at: ago(600),
                        started_at: ago(600), updated_at: "2099-01-01T00:00:00.000Z", check_in_minutes: 15)
        sqlite3_exec(h, "UPDATE tasks SET started_at='\(ago(1200))' WHERE id='\(id)'", nil, nil, nil)
        try TaskStore.upsertRemote([b])
        m.syncRunning()
        assert(m.activeTaskId == "B" && m.phase == .running && m.taskName == "from B" && m.checkInMinutesRunning == 15, "adopted remote run")
        assert(near(m.totalSecondsRemaining, 1200), "time left from started_at + estimate: \(m.totalSecondsRemaining)")
        assert(field(id, "status") == "paused" && near(Int(field(id, "actual_seconds")!)!, 1200) && field(id, "dirty") == "1", "older run paused and synced")

        var bStopped = b; bStopped.status = "paused"; bStopped.updated_at = "2099-01-02T00:00:00.000Z"
        try TaskStore.upsertRemote([bStopped])
        m.syncRunning()
        assert(m.phase == .idle && m.activeTaskId == nil, "remote stop ends the local run")

        let c = SyncRow(id: "C", title: "late", estimated_minutes: 30, status: "running", created_at: ago(2400),
                        started_at: ago(2400), updated_at: "2099-01-03T00:00:00.000Z")
        try TaskStore.upsertRemote([c])
        m.syncRunning()
        assert(m.phase == .review && m.activeTaskId == "C" && near(m.actualSecondsWorked, 2400) && m.checkInMinutesRunning == 10, "null check-in = 10")
        m.submitReview(finished: true)
        try await settle()
        assert(m.phase == .idle && field("C", "status") == "done")

        m.startQueued(QueueTask(name: "not done", minutes: 30))
        let nd = m.activeTaskId!
        m.finishEarly()
        m.submitReview(finished: false)
        try await settle()
        assert(m.phase == .idle && field(nd, "status") == "not_done", "Not done saves not_done")

        m.startQueued(QueueTask(name: "extend in review", minutes: 30))
        let er = m.activeTaskId!
        sqlite3_exec(h, "UPDATE tasks SET started_at='\(ago(620))' WHERE id='\(er)'", nil, nil, nil)
        m.syncRunning()
        m.finishEarly()
        m.extend()
        assert(m.phase == .running && field(er, "estimated_minutes") == "16" && near(m.totalSecondsRemaining, 340), "review +5 rounds worked up to the minute: \(field(er, "estimated_minutes")!)")
        assert(field(er, "extensions") == "1", "review extend counts")
        m.cancel()

        m.startQueued(QueueTask(name: "stop me", minutes: 30))
        let sid = m.activeTaskId!
        sqlite3_exec(h, "UPDATE tasks SET started_at='\(ago(300))' WHERE id='\(sid)'", nil, nil, nil)
        m.syncRunning()
        m.cancel()
        assert(m.phase == .idle && field(sid, "status") == "paused" && near(Int(field(sid, "actual_seconds")!)!, 300))
        m.syncRunning()
        assert(m.phase == .idle, "a stopped run is not re-adopted")
        try await settle()
        assert(m.reviewedToday.contains { $0.id == sid && !$0.finished }, "stopped task counts as not done")

        m.addToQueue(name: "pin me", minutes: 30)
        try await settle()
        let pin = m.queue.first { $0.name == "pin me" }!
        let when = Date(timeIntervalSince1970: 1_900_000_000)
        m.plan(pin.id, at: when)
        assert(field(pin.taskId!, "planned_start") == "2030-03-17T17:46:40.000Z" && m.queue.first { $0.id == pin.id }?.plannedStart == when)
        m.refreshCompleted()
        try await settle()
        assert(m.queue.first { $0.taskId == pin.taskId }?.plannedStart == when, "pin survives a refresh from the DB")

        assert(field(pin.taskId!, "planned_minutes") == "30", "queued add records the plan")
        m.editQueued(pin.id, name: "pin me", minutes: 45, note: "")
        assert(field(pin.taskId!, "planned_minutes") == "45" && field(pin.taskId!, "estimated_minutes") == "45", "queued edit moves both")
        m.startQueued(m.queue.first { $0.id == pin.id }!)
        sqlite3_exec(h, "UPDATE tasks SET started_at='\(ago(83 * 60 - 1))' WHERE id='\(pin.taskId!)'", nil, nil, nil)
        m.extend()
        m.syncRunning()
        m.finishEarly()
        assert(field(pin.taskId!, "planned_minutes") == "45" && field(pin.taskId!, "estimated_minutes") == "50" && m.plannedMinutes == 45)
        assert(abs(m.reviewRatio - 83.0 / 45) < 0.01, "review ratio is worked / planned: \(m.reviewRatio)")
        m.submitReview()
        try await settle()
        assert(m.completedToday.first { $0.id == pin.taskId }?.plannedMinutes == 45)
        let o = m.overEstimate!
        assert(abs(o - (40.0 / 30 + 83.0 / 45) / 2) < 0.02, "Over estimate = mean worked/planned over finished tasks, overtime included: \(o)")
        let fin = SyncRow(id: "F", title: "finished", estimated_minutes: 30, actual_seconds: 25 * 60, status: "done", created_at: ago(20 * 60),
                          started_at: ago(20 * 60), finished_at: ago(-5 * 60), updated_at: "2026-01-01T00:00:00.000Z")
        let onTop = SyncRow(id: "P1", title: "ai pinned", estimated_minutes: 30, created_at: ago(60), updated_at: "2026-01-01T00:00:01.000Z", planned_start: ago(60))
        let past = SyncRow(id: "P2", title: "ai past", estimated_minutes: 15, created_at: ago(60), updated_at: "2026-01-01T00:00:02.000Z", planned_start: ago(7200))
        try TaskStore.upsertRemote([fin, onTop, past])
        m.refreshCompleted()
        try await settle()
        let finEnd = Date().addingTimeInterval(5 * 60)
        let ms = ISO8601DateFormatter(); ms.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let p1 = ms.date(from: field("P1", "planned_start")!)!, p2 = ms.date(from: field("P2", "planned_start")!)!
        assert(p2 >= finEnd.addingTimeInterval(-2) && p2 < finEnd.addingTimeInterval(5 * 60), "earliest pin moves after the finished block: \(p2)")
        assert(p1 == p2.addingTimeInterval(15 * 60), "the next pin cascades behind it: \(p1)")
        assert(field("P1", "dirty") == "1" && field("P2", "dirty") == "1", "moved pins sync")
        assert(field("F", "dirty") == "0" && field("F", "updated_at") == "2026-01-01T00:00:00.000Z" && field("F", "planned_start") == nil, "finished row untouched")
        print("runs OK")
    }

    static func crossMac() async throws {
        TaskStore.dbURL = FileManager.default.temporaryDirectory.appendingPathComponent("cm-\(UUID().uuidString)/intervals.sqlite")
        _ = try TaskStore.fetchRunning()
        let h = rawOpen(TaskStore.dbURL)
        func field(_ id: String, _ col: String) -> String? { scalar(h, "SELECT \(col) FROM tasks WHERE id='\(id)'") }
        func settle() async throws { try await Task.sleep(nanoseconds: 50_000_000) }
        var stamp = 0
        func finishedOnA(_ id: String, comments: String) throws {
            stamp += 1
            let r = SyncRow(id: id, title: field(id, "title")!, estimated_minutes: 30, actual_seconds: 1500, status: "done", comments: comments,
                            created_at: field(id, "created_at")!, started_at: field(id, "started_at"), finished_at: "2099-01-01T00:00:00Z",
                            updated_at: "2099-01-0\(stamp)T00:00:00.000Z", planned_minutes: 30)
            try TaskStore.upsertRemote([r])
            sqlite3_exec(h, "UPDATE tasks SET dirty=0", nil, nil, nil)
        }
        func untouched(_ id: String, comments: String) -> Bool {
            field(id, "status") == "done" && field(id, "comments") == comments && field(id, "actual_seconds") == "1500"
                && field(id, "updated_at") == "2099-01-0\(stamp)T00:00:00.000Z" && field(id, "dirty") == "0"
        }

        let m = IntervalTimerManager()
        try await settle()
        m.startQueued(QueueTask(name: "running on both", minutes: 30))
        let a = m.activeTaskId!
        try finishedOnA(a, comments: "noteA")
        m.syncRunning()
        assert(m.phase == .idle && m.activeTaskId == nil && m.taskName == "", "remote finish ends the local run")
        assert(untouched(a, comments: "noteA"), "closing locally writes nothing")

        m.startQueued(QueueTask(name: "reviewing on B", minutes: 30))
        let b = m.activeTaskId!
        m.finishEarly()
        m.reviewComment = "half typed"
        try finishedOnA(b, comments: "noteA")
        m.syncRunning()
        assert(m.phase == .idle && m.activeTaskId == nil && m.reviewComment == "", "remote finish closes the open review")
        assert(untouched(b, comments: "noteA"), "closing the review writes nothing")

        m.startQueued(QueueTask(name: "stale save", minutes: 30))
        let c = m.activeTaskId!
        m.finishEarly()
        try finishedOnA(c, comments: "noteA")
        m.reviewComment = ""
        m.submitReview()
        try await settle()
        assert(m.phase == .idle, "stale save closes the review")
        assert(untouched(c, comments: "noteA"), "a late empty save changes nothing: \(field(c, "comments")!) \(field(c, "updated_at")!)")

        m.startQueued(QueueTask(name: "two notes", minutes: 30))
        let d = m.activeTaskId!
        m.finishEarly()
        try finishedOnA(d, comments: "noteA")
        m.reviewComment = "noteB"
        m.submitReview()
        try await settle()
        assert(m.phase == .idle && field(d, "comments") == "noteA\n---\nnoteB", "both notes kept: \(field(d, "comments")!)")
        assert(field(d, "status") == "done" && field(d, "actual_seconds") == "1500" && field(d, "dirty") == "1", "only the note changes")
        assert(field(d, "updated_at")! > "2099-01-0\(stamp)T00:00:00.000Z", "merged note wins last-write-wins: \(field(d, "updated_at")!)")
        try await TaskStore.updateEntry(taskId: d, actualSeconds: 60, finished: false, comments: "noteB")
        assert(field(d, "comments") == "noteA\n---\nnoteB", "same note is not appended twice")

        let empty = try await TaskStore.createEntry(task: "finished blank", estimatedMinutes: 30)
        try finishedOnA(empty, comments: "")
        try await TaskStore.updateEntry(taskId: empty, actualSeconds: 60, finished: false, comments: "late note")
        assert(field(empty, "comments") == "late note" && field(empty, "status") == "done", "late note fills an empty one")
        print("crossmac OK")
    }

    static func unstart() async throws {
        TaskStore.dbURL = FileManager.default.temporaryDirectory.appendingPathComponent("us-\(UUID().uuidString)/intervals.sqlite")
        _ = try TaskStore.fetchRunning()
        let h = rawOpen(TaskStore.dbURL)
        func field(_ id: String, _ col: String) -> String? { scalar(h, "SELECT \(col) FROM tasks WHERE id='\(id)'") }
        let id = try await TaskStore.createEntry(task: "distracted", estimatedMinutes: 25)
        try TaskStore.saveProgress(taskId: id, actualSeconds: 90)
        sqlite3_exec(h, "UPDATE tasks SET dirty=0, backlog=1", nil, nil, nil)
        assert(field(id, "status") == "running" && field(id, "started_at") != nil)

        let before = Date()
        try TaskStore.unstartRun(taskId: id)
        assert(field(id, "status") == "queued", "back in the queue")
        assert(field(id, "started_at") == nil && field(id, "finished_at") == nil, "no start left")
        assert(field(id, "actual_seconds") == "0" && field(id, "backlog") == "0" && field(id, "dirty") == "1", "run erased and pushed")
        assert(field(id, "estimated_minutes") == "25", "estimate kept")
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let slot = f.date(from: field(id, "planned_start")!)!.timeIntervalSince1970
        assert(slot >= before.timeIntervalSince1970 - 0.001 && slot.truncatingRemainder(dividingBy: 300) == 0, "next 5-minute slot, not in the past")
        let running = try TaskStore.fetchRunning()
        let open = try TaskStore.isOpen(taskId: id)
        assert(running.isEmpty && !open, "other Macs drop the run")
        print("unstart OK")
    }

    static func requeue() async throws {
        TaskStore.dbURL = FileManager.default.temporaryDirectory.appendingPathComponent("rq-\(UUID().uuidString)/intervals.sqlite")
        _ = try TaskStore.fetchRunning()
        let h = rawOpen(TaskStore.dbURL)
        func field(_ id: String, _ col: String) -> String? { scalar(h, "SELECT \(col) FROM tasks WHERE id='\(id)'") }
        func fails(_ id: String) -> Bool { (try? TaskStore.requeue(taskId: id)) == nil }

        let paused = try await TaskStore.createEntry(task: "stopped by accident", estimatedMinutes: 40)
        try TaskStore.pauseEntry(taskId: paused, actualSeconds: 600)
        sqlite3_exec(h, "UPDATE tasks SET dirty=0", nil, nil, nil)
        let fresh = try TaskStore.requeue(taskId: paused)
        assert(fresh.id != paused && fresh.title == "stopped by accident" && fresh.minutes == 40, "same title and planned length")
        assert(field(fresh.id, "status") == "queued" && field(fresh.id, "planned_start") == nil && field(fresh.id, "started_at") == nil, "unstarted, flows into the first gap")
        assert(field(fresh.id, "actual_seconds") == "0" && field(fresh.id, "planned_minutes") == "40" && field(fresh.id, "dirty") == "1", "new row is clean and pushed")
        assert(field(paused, "deleted_at") != nil && field(paused, "dirty") == "1", "original is soft-deleted and pushed")
        assert(scalar(h, "SELECT count(*) FROM tasks WHERE deleted_at IS NULL AND status IN ('running','paused')") == "0", "no live duplicate")
        let today = try await TaskStore.fetchTodayEntries()
        assert(today.allSatisfy { $0.id != paused }, "original vanishes from the day")
        assert(fails(paused), "a deleted task can't be requeued")

        let notDone = try await TaskStore.createEntry(task: "gave up", estimatedMinutes: 25)
        try await TaskStore.updateEntry(taskId: notDone, actualSeconds: 300, finished: false, comments: "")
        assert(field(notDone, "status") == "not_done")
        let override = try TaskStore.requeue(taskId: notDone, minutes: 15)
        assert(override.minutes == 15 && field(override.id, "planned_minutes") == "15" && field(notDone, "deleted_at") != nil, "override minutes, not_done original deleted")

        let done = try await TaskStore.createEntry(task: "finished", estimatedMinutes: 25)
        try await TaskStore.updateEntry(taskId: done, actualSeconds: 1500, finished: true, comments: "")
        let before = scalar(h, "SELECT count(*) FROM tasks")
        assert(fails(done) && field(done, "status") == "done" && field(done, "deleted_at") == nil, "done can't be requeued")

        let running = try await TaskStore.createEntry(task: "live", estimatedMinutes: 10)
        assert(fails(running) && field(running, "status") == "running", "running can't be requeued")
        assert(fails(fresh.id) && field(fresh.id, "status") == "queued", "queued can't be requeued")
        assert(fails("missing"), "unknown id")
        assert(scalar(h, "SELECT count(*) FROM tasks") == (Int(before!)! + 1).description, "failed requeues add nothing")

        sqlite3_exec(h, "CREATE TRIGGER no_queued_insert BEFORE INSERT ON tasks WHEN NEW.status='queued' BEGIN SELECT RAISE(ABORT,'boom'); END", nil, nil, nil)
        let victim = try await TaskStore.createEntry(task: "atomic", estimatedMinutes: 10)
        try TaskStore.pauseEntry(taskId: victim, actualSeconds: 5)
        assert(fails(victim) && field(victim, "deleted_at") == nil && field(victim, "status") == "paused", "failed insert leaves the original alone")
        print("requeue OK")
    }

    static func roundTrip() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ts-\(UUID().uuidString)")
        TaskStore.dbURL = dir.appendingPathComponent("sub/intervals.sqlite")

        let q = try await TaskStore.createEntry(task: "queued one", estimatedMinutes: 10, isQueued: true)
        let e0 = try await TaskStore.fetchTodayEntries()
        assert(e0.isEmpty, "queued must not be fetched")

        _ = try TaskStore.startRun(id: q, title: "queued one", estimatedMinutes: 10, startedAt: Date(), checkInMinutes: 10)
        let run = try await TaskStore.fetchTodayEntries()
        assert(run.count == 1 && !run[0].finished && !run[0].isPaused && run[0].startedAt != nil && run[0].estimatedMinutes == 10)

        try TaskStore.pauseEntry(taskId: q, actualSeconds: 90)
        let p = try await TaskStore.fetchTodayEntries()
        assert(p[0].isPaused && p[0].actualSeconds == 90)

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

        let raw = rawOpen(TaskStore.dbURL)
        sqlite3_exec(raw, "UPDATE tasks SET created_at='\(ISO8601DateFormatter().string(from: Date().addingTimeInterval(-3 * 86400)))' WHERE id='\(direct)'", nil, nil, nil)
        sqlite3_close(raw)
        let startedToday = try await TaskStore.fetchTodayEntries()
        assert(startedToday.map(\.id) == [direct], "queued days ago, started today: still today's")

        var h: OpaquePointer?
        sqlite3_open(TaskStore.dbURL.path, &h)
        var s: OpaquePointer?
        sqlite3_prepare_v2(h, "PRAGMA user_version", -1, &s, nil); sqlite3_step(s)
        assert(sqlite3_column_int(s, 0) == 7); sqlite3_finalize(s)
        sqlite3_prepare_v2(h, "PRAGMA journal_mode", -1, &s, nil); sqlite3_step(s)
        assert(String(cString: sqlite3_column_text(s, 0)) == "wal"); sqlite3_finalize(s)
        sqlite3_prepare_v2(h, "SELECT deleted_at FROM tasks WHERE id=?", -1, &s, nil)
        sqlite3_bind_text(s, 1, q, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)); sqlite3_step(s)
        assert(sqlite3_column_text(s, 0) != nil, "soft delete keeps row")
        print("TaskStore round-trip OK")
    }

    static func live() {
        let seq = (0..<7).map { LiveChannel.delay(attempt: $0) }
        assert(seq == [1, 2, 5, 10, 30, 30, 30].map { Duration.seconds($0) }, "backoff 1,2,5,10,30 then stays at 30")
        assert(LiveChannel.liveURL("https://timebox.tiostudios.com")?.absoluteString == "wss://timebox.tiostudios.com/live", "https -> wss")
        assert(LiveChannel.liveURL("http://localhost:8787/")?.absoluteString == "ws://localhost:8787/live", "http -> ws")
        assert(LiveChannel.liveURL("") == nil, "empty -> nil")
        print("live ok")
    }
}
