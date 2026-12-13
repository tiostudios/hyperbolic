//
//  LiveChannel.swift
//  intervalwidget
//
//  WebSocket to the Worker's /live: the server says "changed", we pull. The 60 s poll stays as fallback.
//

import AppKit
import Network
import Observation

@MainActor @Observable
final class LiveChannel {
    /// True once the server answered our first ping on the current socket.
    private(set) var isLive = false
    var onChanged: (() -> Void)?

    nonisolated static let backoff: [Duration] = [.seconds(1), .seconds(2), .seconds(5), .seconds(10), .seconds(30)]
    nonisolated static func delay(attempt: Int) -> Duration { backoff[min(attempt, backoff.count - 1)] }

    private var loop: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?
    private let monitor = NWPathMonitor()

    func start() {
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconnect() }
        }
        // Both callbacks are delivered on the main queue. The path handler fires once at start too, which opens the first connection.
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            MainActor.assumeIsolated { self?.reconnect() }
        }
        monitor.start(queue: .main)
    }

    /// Drop the current socket (possibly dead after sleep or a network switch) and connect again with no delay.
    func reconnect() {
        loop?.cancel()
        socket?.cancel(with: .goingAway, reason: nil)
        isLive = false
        loop = Task { await run() }
    }

    private func run() async {
        var attempt = 0
        while !Task.isCancelled {
            if let token = SyncSettings.token, !token.isEmpty, let url = Self.liveURL(SyncSettings.serverURL) {
                var req = URLRequest(url: url)
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                let ws = URLSession.shared.webSocketTask(with: req)
                socket = ws
                ws.resume()
                let pinger = Task {
                    while !Task.isCancelled {
                        try? await ws.send(.string("ping"))
                        try? await Task.sleep(for: .seconds(25))
                    }
                }
                do {
                    while true {
                        guard case .string(let text) = try await ws.receive() else { continue }
                        if text == "pong" {
                            if !Task.isCancelled { isLive = true }
                            attempt = 0
                        } else if text.contains("\"changed\"") {
                            onChanged?()
                        }
                    }
                } catch {}
                pinger.cancel()
                ws.cancel(with: .goingAway, reason: nil)
            }
            if Task.isCancelled { return }
            isLive = false
            try? await Task.sleep(for: Self.delay(attempt: attempt))
            attempt += 1
        }
    }

    /// https://host -> wss://host/live (same base the HTTP sync uses).
    nonisolated static func liveURL(_ server: String) -> URL? {
        guard let base = URL(string: server), base.scheme != nil,
              var c = URLComponents(url: base.appendingPathComponent("live"), resolvingAgainstBaseURL: false) else { return nil }
        c.scheme = c.scheme == "http" ? "ws" : "wss"
        return c.url
    }
}
