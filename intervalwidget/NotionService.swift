//
//  NotionService.swift
//  intervalwidget
//
//  Created by Anh-Truc Lam on 05.04.26.
//

import Foundation

struct NotionService {
    static let apiKey = "" // revoked, Notion is being replaced by a local store
    static let databaseID = "7b5d8ae1bbc546e087757062b8493c49"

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

    // MARK: - Create (returns page ID for later update)

    static func createEntry(task: String, estimatedMinutes: Int, isQueued: Bool = false) async throws -> String {
        let url = URL(string: "https://api.notion.com/v1/pages")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("2022-06-28", forHTTPHeaderField: "Notion-Version")

        var props: [String: Any] = [
            "Task": ["title": [["text": ["content": task]]]],
            "Estimated Time": ["number": estimatedMinutes],
            "Actual Time": ["number": 0]
        ]

        if isQueued {
            props["Finished"] = ["select": ["name": "Queued"]]
        } else {
            // Direct start — set Started date to now
            let fmt = ISO8601DateFormatter()
            fmt.formatOptions = [.withInternetDateTime]
            props["Started"] = ["date": ["start": fmt.string(from: Date())]]
        }

        let body: [String: Any] = [
            "parent": ["database_id": databaseID],
            "properties": props
        ]

        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            throw NSError(domain: "NotionService", code: 1,
                         userInfo: [NSLocalizedDescriptionKey: "Failed to create in Notion"])
        }

        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let pageId = json?["id"] as? String else {
            throw NSError(domain: "NotionService", code: 3,
                         userInfo: [NSLocalizedDescriptionKey: "No page ID returned"])
        }
        return pageId
    }

    // MARK: - Update (actual time + finished + comments)

    static func updateEntry(pageId: String, actualSeconds: Int, finished: Bool, comments: String) async throws {
        let url = URL(string: "https://api.notion.com/v1/pages/\(pageId)")!
        var request = URLRequest(url: url)
        request.httpMethod = "PATCH"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("2022-06-28", forHTTPHeaderField: "Notion-Version")

        let body: [String: Any] = [
            "properties": [
                "Actual Time": ["number": Double(actualSeconds) / 60.0],
                "Finished": ["select": ["name": finished ? "Yes" : "No"]],
                "Comments": ["rich_text": [["text": ["content": comments]]]]
            ]
        ]

        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (_, response) = try await URLSession.shared.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            throw NSError(domain: "NotionService", code: 2,
                         userInfo: [NSLocalizedDescriptionKey: "Failed to update in Notion"])
        }
    }

    // MARK: - Mark as started (queue → running)

    static func markStarted(pageId: String) async throws {
        let url = URL(string: "https://api.notion.com/v1/pages/\(pageId)")!
        var request = URLRequest(url: url)
        request.httpMethod = "PATCH"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("2022-06-28", forHTTPHeaderField: "Notion-Version")

        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime]
        let body: [String: Any] = [
            "properties": [
                "Started": ["date": ["start": fmt.string(from: Date())]],
                "Finished": ["select": ["name": "No"]]
            ]
        ]

        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (_, response) = try await URLSession.shared.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            throw NSError(domain: "NotionService", code: 5,
                         userInfo: [NSLocalizedDescriptionKey: "Failed to mark started in Notion"])
        }
    }

    // MARK: - Cancel entry (stores time but hides from completed list)

    static func pauseEntry(pageId: String, actualSeconds: Int) async throws {
        let url = URL(string: "https://api.notion.com/v1/pages/\(pageId)")!
        var request = URLRequest(url: url)
        request.httpMethod = "PATCH"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("2022-06-28", forHTTPHeaderField: "Notion-Version")

        let body: [String: Any] = [
            "properties": [
                "Actual Time": ["number": Double(actualSeconds) / 60.0],
                "Finished": ["select": ["name": "Paused"]]
            ]
        ]

        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (_, response) = try await URLSession.shared.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            throw NSError(domain: "NotionService", code: 6,
                         userInfo: [NSLocalizedDescriptionKey: "Failed to cancel in Notion"])
        }
    }

    // MARK: - Archive (delete) entry

    static func archiveEntry(pageId: String) async throws {
        let url = URL(string: "https://api.notion.com/v1/pages/\(pageId)")!
        var request = URLRequest(url: url)
        request.httpMethod = "PATCH"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("2022-06-28", forHTTPHeaderField: "Notion-Version")

        let body: [String: Any] = ["archived": true]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (_, response) = try await URLSession.shared.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            throw NSError(domain: "NotionService", code: 4,
                         userInfo: [NSLocalizedDescriptionKey: "Failed to archive in Notion"])
        }
    }

    // MARK: - Fetch today's entries

    static func fetchTodayEntries() async throws -> [HistoryEntry] {
        let url = URL(string: "https://api.notion.com/v1/databases/\(databaseID)/query")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("2022-06-28", forHTTPHeaderField: "Notion-Version")

        let today = ISO8601DateFormatter.string(from: Date(),
                                                 timeZone: .current,
                                                 formatOptions: [.withFullDate])
        let body: [String: Any] = [
            "filter": [
                "and": [
                    [
                        "property": "Started At",
                        "created_time": ["on_or_after": today]
                    ],
                    [
                        "property": "Finished",
                        "select": ["does_not_equal": "Queued"]
                    ]
                ]
            ],
            "sorts": [["property": "Started At", "direction": "ascending"]]
        ]

        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            throw NSError(domain: "NotionService", code: 2,
                         userInfo: [NSLocalizedDescriptionKey: "Failed to fetch from Notion"])
        }

        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let results = json?["results"] as? [[String: Any]] ?? []

        return results.compactMap { page in
            guard let id = page["id"] as? String,
                  let properties = page["properties"] as? [String: Any] else { return nil }

            let task = (((properties["Task"] as? [String: Any])?["title"] as? [[String: Any]])?.first?["plain_text"] as? String) ?? ""
            let estMin = (properties["Estimated Time"] as? [String: Any])?["number"] as? Int ?? 0
            // Stored as decimal minutes (e.g. 1.5 = 90s), cast as Double then convert to seconds
            let actualMins = (properties["Actual Time"] as? [String: Any])?["number"] as? Double ?? 0.0
            let actualSecs = Int((actualMins * 60).rounded())
            let finishedStatus = ((properties["Finished"] as? [String: Any])?["select"] as? [String: Any])?["name"] as? String ?? ""
            let finished = finishedStatus == "Yes"
            let isPaused = finishedStatus == "Paused"
            let comments = (((properties["Comments"] as? [String: Any])?["rich_text"] as? [[String: Any]])?.first?["plain_text"] as? String) ?? ""
            let createdAt = ISO8601DateFormatter().date(from: page["created_time"] as? String ?? "") ?? Date()

            // Parse "Started" date (explicit start time)
            var startedAt: Date? = nil
            if let startedDateStr = ((properties["Started"] as? [String: Any])?["date"] as? [String: Any])?["start"] as? String {
                let fmt = ISO8601DateFormatter()
                fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                startedAt = fmt.date(from: startedDateStr)
                if startedAt == nil {
                    fmt.formatOptions = [.withInternetDateTime]
                    startedAt = fmt.date(from: startedDateStr)
                }
            }

            return HistoryEntry(
                id: id, task: task,
                estimatedMinutes: estMin,
                actualSeconds: actualSecs,
                finished: finished,
                isPaused: isPaused,
                comments: comments,
                createdAt: createdAt,
                startedAt: startedAt
            )
        }
    }
}
