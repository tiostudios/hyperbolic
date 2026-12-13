// Round-trip test for TaskStore. Run: scripts/test-taskstore.sh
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
        case "runs": try await runs()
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
        assert(scalar(h2, "PRAGMA user_version") == "5")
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
        _ = try TaskStore.startRun(id: id, title: "mine", estimatedMinutes: 5, startedAt: Date(), checkInMinutes: 10)
        assert(field(id, "updated_at")! > t0, "update bumps updated_at")
        try await TaskStore.archiveEntry(taskId: id)
        assert(field(id, "deleted_at") != nil && dirty(id) == "1", "soft delete is a dirty write")

        // clearDirty only if updated_at unchanged since push
        let pushed = try TaskStore.fetchDirty()
        assert(pushed.count == 1 && pushed[0].deleted_at != nil)
        try await Task.sleep(nanoseconds: 5_000_000)
        try TaskStore.pauseEntry(taskId: id, actualSeconds: 1)   // edit mid-flight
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

        // wire format: nulls present as JSON null; check_in_minutes round-trips and may be absent from an old server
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

        // planned_start: written by the app (ms UTC), read back into the queue, pushed, pulled, absent from an old client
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
        // planned_minutes: JSON null by default, round-trips, lands on pull, pushes back, absent from an old client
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

        // engine: push dirty, clear, pull, advance since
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

        // batching: 1200 dirty rows go out in 500/500/200
        for i in 0..<1200 { try TaskStore.upsertRemote([row("bulk\(i)", "2026-09-01T00:00:00.000Z")]) }
        sqlite3_exec(h, "UPDATE tasks SET dirty=1 WHERE id LIKE 'bulk%'", nil, nil, nil)
        let f2 = Fake()
        _ = try await SyncEngine.run(transport: f2, since: nil)
        assert(f2.pushed.map(\.count) == [500, 500, 200] && f2.sinceSeen == SyncEngine.epoch, "\(f2.pushed.map(\.count))")
        print("sync merge OK")
    }

    /// v2 database (current shipped schema) -> v3: column added, rows untouched and not re-uploaded.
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
        assert(scalar(h2, "PRAGMA user_version") == "5")
        assert(scalar(h2, "SELECT count(*) FROM tasks WHERE dirty=1") == "0", "v3 migration must not re-upload rows")
        assert(scalar(h2, "SELECT updated_at FROM tasks WHERE id='r'") == "2026-01-02T10:01:00.000Z")
        sqlite3_close(h2)
        print("v3 migration OK")
    }

    /// v3 database (current shipped schema) -> v4: planned_start added as NULL, rows untouched and not re-uploaded.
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
        assert(scalar(h2, "PRAGMA user_version") == "5")
        assert(scalar(h2, "SELECT count(*) FROM tasks WHERE dirty=1") == "0", "v4 migration must not re-upload rows")
        assert(scalar(h2, "SELECT check_in_minutes||comments||updated_at FROM tasks WHERE id='q'") == "15note2026-01-02T10:00:00.000Z", "row intact")
        // migration ran once: reopening is a no-op (a second ALTER would fail)
        sqlite3_close(h2)
        let h3 = rawOpen(url)
        assert(sqlite3_exec(h3, "SELECT planned_start FROM tasks", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(h3)
        print("v4 migration OK")
    }

    /// v4 database (current shipped schema) -> v5: planned_minutes backfilled from estimated_minutes, not re-uploaded.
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
        assert(scalar(h2, "PRAGMA user_version") == "5")
        assert(scalar(h2, "SELECT group_concat(id||planned_minutes, ',') FROM (SELECT * FROM tasks ORDER BY id)") == "d83,q60", "backfill = estimated_minutes")
        assert(scalar(h2, "SELECT count(*) FROM tasks WHERE dirty=1") == "0", "v5 migration must not re-upload rows")
        assert(scalar(h2, "SELECT planned_start||updated_at FROM tasks WHERE id='q'") == "2026-01-02T15:00:00.000Z2026-01-02T10:00:00.000Z", "row intact")
        sqlite3_close(h2)
        print("v5 migration OK")
    }

    /// The real IntervalTimerManager against a temp DB: every run change lands in the row, and the newest running row wins.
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
        assert(field(id, "estimated_minutes") == "60" && field(id, "dirty") == "1", "+30 persisted as a normal write")
        assert(near(m.totalSecondsRemaining, 3600))
        assert(field(id, "planned_minutes") == "30" && m.plannedMinutes == 30, "+30 leaves the plan alone")
        m.resizeRun(minutes: 90)
        assert(field(id, "estimated_minutes") == "90" && field(id, "planned_minutes") == "30", "running resize leaves the plan alone")
        m.extend()
        assert(field(id, "estimated_minutes") == "120" && field(id, "planned_minutes") == "30")

        let relaunched = IntervalTimerManager()
        try await settle()
        assert(relaunched.phase == .running && relaunched.activeTaskId == id && relaunched.estimatedTotalSeconds == 7200 && relaunched.plannedMinutes == 30, "relaunch keeps +30 and the plan")
        assert(near(relaunched.totalSecondsRemaining, 7200) && relaunched.checkInMinutesRunning == 10)

        // laptop B started a run after ours: two running rows, newest start wins everywhere, ours is paused with its time
        let b = SyncRow(id: "B", title: "from B", estimated_minutes: 30, status: "running", created_at: ago(600),
                        started_at: ago(600), updated_at: "2099-01-01T00:00:00.000Z", check_in_minutes: 15)
        sqlite3_exec(h, "UPDATE tasks SET started_at='\(ago(1200))' WHERE id='\(id)'", nil, nil, nil)
        try TaskStore.upsertRemote([b])
        m.syncRunning()
        assert(m.activeTaskId == "B" && m.phase == .running && m.taskName == "from B" && m.checkInMinutesRunning == 15, "adopted remote run")
        assert(near(m.totalSecondsRemaining, 1200), "time left from started_at + estimate: \(m.totalSecondsRemaining)")
        assert(field(id, "status") == "paused" && near(Int(field(id, "actual_seconds")!)!, 1200) && field(id, "dirty") == "1", "older run paused and synced")

        // B stopped on laptop B -> nothing running here either
        var bStopped = b; bStopped.status = "paused"; bStopped.updated_at = "2099-01-02T00:00:00.000Z"
        try TaskStore.upsertRemote([bStopped])
        m.syncRunning()
        assert(m.phase == .idle && m.activeTaskId == nil, "remote stop ends the local run")

        // a remote run whose end already passed opens Review
        let c = SyncRow(id: "C", title: "late", estimated_minutes: 30, status: "running", created_at: ago(2400),
                        started_at: ago(2400), updated_at: "2099-01-03T00:00:00.000Z")
        try TaskStore.upsertRemote([c])
        m.syncRunning()
        assert(m.phase == .review && m.activeTaskId == "C" && m.actualSecondsWorked == 1800 && m.checkInMinutesRunning == 10, "null check-in = 10")
        m.reviewDidFinish = true
        m.submitReview()
        try await settle()
        assert(m.phase == .idle && field("C", "status") == "done")

        // Stop ends the task for the day: paused with its time, counted as not done, never re-adopted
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

        // drag pins a queued task: row and queue both carry it
        m.addToQueue(name: "pin me", minutes: 30)
        try await settle()
        let pin = m.queue.first { $0.name == "pin me" }!
        let when = Date(timeIntervalSince1970: 1_900_000_000)
        m.plan(pin.id, at: when)
        assert(field(pin.taskId!, "planned_start") == "2030-03-17T17:46:40.000Z" && m.queue.first { $0.id == pin.id }?.plannedStart == when)
        m.refreshCompleted()
        try await settle()
        assert(m.queue.first { $0.taskId == pin.taskId }?.plannedStart == when, "pin survives a refresh from the DB")

        // queued edit is still planning: both columns move; starting it keeps that plan, +30 doesn't touch it
        assert(field(pin.taskId!, "planned_minutes") == "30", "queued add records the plan")
        m.editQueued(pin.id, name: "pin me", minutes: 45, note: "")
        assert(field(pin.taskId!, "planned_minutes") == "45" && field(pin.taskId!, "estimated_minutes") == "45", "queued edit moves both")
        m.startQueued(m.queue.first { $0.id == pin.id }!)
        sqlite3_exec(h, "UPDATE tasks SET started_at='\(ago(83 * 60 - 1))' WHERE id='\(pin.taskId!)'", nil, nil, nil)
        m.extend()
        m.syncRunning()
        m.finishEarly()
        assert(field(pin.taskId!, "planned_minutes") == "45" && field(pin.taskId!, "estimated_minutes") == "75" && m.plannedMinutes == 45)
        assert(abs(m.reviewRatio - 83.0 / 45) < 0.01, "review ratio is worked / planned: \(m.reviewRatio)")
        m.submitReview()
        try await settle()
        assert(m.completedToday.first { $0.id == pin.taskId }?.plannedMinutes == 45)
        let o = m.overEstimate!
        assert(abs(o - (1.0 + 83.0 / 45) / 2) < 0.02, "Over estimate = mean worked/planned over finished tasks: \(o)")
        // placement after a pull: queued pins in the past or on a finished block move after it; finished rows are never written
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

        // schema contract
        var h: OpaquePointer?
        sqlite3_open(TaskStore.dbURL.path, &h)
        var s: OpaquePointer?
        sqlite3_prepare_v2(h, "PRAGMA user_version", -1, &s, nil); sqlite3_step(s)
        assert(sqlite3_column_int(s, 0) == 5); sqlite3_finalize(s)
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
