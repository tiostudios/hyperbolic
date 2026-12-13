// Round-trip test for TaskStore. Run: scripts/test-taskstore.sh
import Foundation
import SQLite3

@main struct Test {
    static func main() async throws {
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

        try await TaskStore.updateEntry(taskId: q, actualSeconds: 600, finished: true, comments: "it's \"fine\"; DROP")
        let d = try await TaskStore.fetchTodayEntries()
        assert(d[0].finished && !d[0].isPaused && d[0].actualSeconds == 600 && d[0].comments == "it's \"fine\"; DROP")

        let direct = try await TaskStore.createEntry(task: "direct", estimatedMinutes: 5)
        let e2 = try await TaskStore.fetchTodayEntries()
        assert(e2.count == 2)

        try await TaskStore.archiveEntry(taskId: q)
        let after = try await TaskStore.fetchTodayEntries()
        assert(after.count == 1 && after[0].id == direct)

        // schema contract
        var h: OpaquePointer?
        sqlite3_open(TaskStore.dbURL.path, &h)
        var s: OpaquePointer?
        sqlite3_prepare_v2(h, "PRAGMA user_version", -1, &s, nil); sqlite3_step(s)
        assert(sqlite3_column_int(s, 0) == 1); sqlite3_finalize(s)
        sqlite3_prepare_v2(h, "PRAGMA journal_mode", -1, &s, nil); sqlite3_step(s)
        assert(String(cString: sqlite3_column_text(s, 0)) == "wal"); sqlite3_finalize(s)
        sqlite3_prepare_v2(h, "SELECT deleted_at FROM tasks WHERE id=?", -1, &s, nil)
        sqlite3_bind_text(s, 1, q, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)); sqlite3_step(s)
        assert(sqlite3_column_text(s, 0) != nil, "soft delete keeps row")
        print("TaskStore round-trip OK")
    }
}
