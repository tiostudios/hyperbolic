//
//  SyncClient.swift
//  intervalwidget
//
//  Cloud sync: local SQLite stays the working copy, the Worker is the shared copy.
//  Push dirty rows, pull rows changed since last pull, last-write-wins on updated_at.
//

import Foundation
import Security
import Observation

nonisolated protocol SyncTransport {
    func pull(since: String) async throws -> (rows: [SyncRow], now: String)
    func push(_ rows: [SyncRow]) async throws
}

/// Pure sync step (no UI, no globals besides TaskStore), so tests drive it with a fake transport.
nonisolated enum SyncEngine {
    static let epoch = "1970-01-01T00:00:00.000Z"
    static let batch = 500

    /// Returns the `since` to use next time. Throws on network/server error; local data is never touched on failure
    /// (dirty rows stay dirty, `since` only advances after a successful pull+upsert).
    static func run(transport: SyncTransport, since: String?) async throws -> String {
        while true {
            let rows = try TaskStore.fetchDirty(limit: batch)
            if rows.isEmpty { break }
            try await transport.push(rows)
            try TaskStore.clearDirty(rows)
            if rows.count < batch { break }
        }
        let (remote, now) = try await transport.pull(since: since ?? epoch)
        try TaskStore.upsertRemote(remote)
        return now
    }
}

nonisolated struct HTTPTransport: SyncTransport {
    let base: URL
    let token: String

    private struct Pulled: Decodable { let tasks: [SyncRow]; let now: String }

    private func send(_ req: URLRequest) async throws -> Data {
        var req = req
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 20
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let code = (resp as? HTTPURLResponse)?.statusCode else { throw URLError(.badServerResponse) }
        guard code == 200 else {
            throw NSError(domain: "Sync", code: code, userInfo: [NSLocalizedDescriptionKey: code == 401 ? "unauthorized (check token)" : "server returned \(code)"])
        }
        return data
    }

    func pull(since: String) async throws -> (rows: [SyncRow], now: String) {
        var c = URLComponents(url: base.appendingPathComponent("api/tasks"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "since", value: since)]
        let p = try JSONDecoder().decode(Pulled.self, from: try await send(URLRequest(url: c.url!)))
        return (p.tasks, p.now)
    }

    func push(_ rows: [SyncRow]) async throws {
        var req = URLRequest(url: base.appendingPathComponent("api/tasks"))
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(["tasks": rows])
        _ = try await send(req)
    }
}

enum SyncSettings {
    static let defaultURL = "https://timebox.tiostudios.com"
    static var serverURL: String {
        get { UserDefaults.standard.string(forKey: "syncServerURL") ?? defaultURL }
        set { UserDefaults.standard.set(newValue, forKey: "syncServerURL") }
    }

    private static let keychain: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "Hyperbolic",
        kSecAttrAccount as String: "sync-token",
    ]

    static var token: String? {
        get {
            var q = keychain; q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
            var out: CFTypeRef?
            guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
            return String(data: d, encoding: .utf8)
        }
        set {
            SecItemDelete(keychain as CFDictionary)
            guard let v = newValue, !v.isEmpty else { return }
            var q = keychain; q[kSecValueData as String] = Data(v.utf8)
            SecItemAdd(q as CFDictionary, nil)
        }
    }
}

@MainActor @Observable
final class SyncClient {
    /// Shown in the menu: "never", "ok 14:03", or "error: ...".
    var status = "never"
    /// Called after a pull so the manager can refresh today/queue.
    var onPulled: (() -> Void)?
    let live = LiveChannel()
    /// "ok 14:52 · live"
    var line: String { live.isLive ? status + " · live" : status }

    private var running = false
    /// A sync was requested while one ran; run once more so a mid-sync remote change is not missed.
    private var rerun = false
    private var lastStart = Date.distantPast
    private var debounce: Task<Void, Never>?
    private var timer: Timer?
    private static let sinceKey = "syncLastPulledNow"

    func start() {
        TaskStore.onWrite = { [weak self] in Task { @MainActor in self?.scheduleSoon() } }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.syncNow() }
        }
        Task { await syncNow() }
        live.onChanged = { [weak self] in self?.scheduleSoon(after: .milliseconds(300)) }
        live.start()
    }

    private func scheduleSoon(after delay: Duration = .seconds(2)) {
        debounce?.cancel()
        debounce = Task { try? await Task.sleep(for: delay); if !Task.isCancelled { await syncNow() } }
    }

    /// Notch opened: pull now unless a sync started in the last 5 s.
    func syncIfStale() {
        guard Date.now.timeIntervalSince(lastStart) > 5 else { return }
        Task { await syncNow() }
    }

    func syncNow() async {
        guard !running else { rerun = true; return }
        guard let token = SyncSettings.token, !token.isEmpty, let base = URL(string: SyncSettings.serverURL) else { return }
        running = true; defer { running = false }
        lastStart = .now
        do {
            let since = UserDefaults.standard.string(forKey: Self.sinceKey)
            let next = try await SyncEngine.run(transport: HTTPTransport(base: base, token: token), since: since)
            UserDefaults.standard.set(next, forKey: Self.sinceKey)
            status = "ok " + Date.now.formatted(date: .omitted, time: .shortened)
            onPulled?()
        } catch {
            status = "error: \(error.localizedDescription)"
        }
        if rerun { rerun = false; Task { await syncNow() } }
    }
}
