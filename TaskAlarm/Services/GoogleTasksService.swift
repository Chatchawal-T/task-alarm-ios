import Foundation

enum GoogleTasksAPIError: LocalizedError {
    case httpError(Int, String)

    var errorDescription: String? {
        switch self {
        case .httpError(let code, let body):
            return "Google API Error (\(code)): \(body)"
        }
    }
}

final class GoogleTasksService {
    static let shared = GoogleTasksService()
    private init() {}

    private let baseURL = "https://tasks.googleapis.com/tasks/v1"
    private let calendarBaseURL = "https://www.googleapis.com/calendar/v3"

    // MARK: - Task Lists

    func fetchTaskLists(accessToken: String) async throws -> [GoogleTaskList] {
        let url = URL(string: "\(baseURL)/users/@me/lists?maxResults=100")!
        let data = try await authorizedRequest(url: url, method: "GET", accessToken: accessToken)
        let decoded = try JSONDecoder().decode(GoogleTaskListsResponse.self, from: data)
        return decoded.items ?? []
    }

    // MARK: - Fetch Tasks (with Pagination)

    func fetchTasks(listId: String, includeCompleted: Bool = true, accessToken: String) async throws -> [GoogleTaskItem] {
        var allItems: [GoogleTaskItem] = []
        var pageToken: String? = nil
        let encodedList = listId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "@default"

        repeat {
            var comps = URLComponents(string: "\(baseURL)/lists/\(encodedList)/tasks")!
            var query: [URLQueryItem] = [
                URLQueryItem(name: "maxResults", value: "100"),
                URLQueryItem(name: "showCompleted", value: includeCompleted ? "true" : "false"),
                URLQueryItem(name: "showHidden", value: includeCompleted ? "true" : "false")
            ]
            if let pageToken {
                query.append(URLQueryItem(name: "pageToken", value: pageToken))
            }
            comps.queryItems = query

            let data = try await authorizedRequest(url: comps.url!, method: "GET", accessToken: accessToken)
            let decoded = try JSONDecoder().decode(GoogleTasksResponse.self, from: data)
            if let items = decoded.items {
                allItems.append(contentsOf: items)
            }
            pageToken = decoded.nextPageToken
        } while pageToken != nil

        return allItems
    }

    // MARK: - Create Task Directly in Google Tasks

    func createTask(
        listId: String,
        title: String,
        userNotes: String,
        alarmDate: Date?,
        accessToken: String
    ) async throws -> GoogleTaskItem {
        let encodedList = listId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "@default"
        let url = URL(string: "\(baseURL)/lists/\(encodedList)/tasks")!

        let finalNotes = AlarmTimeParser.upsertAlarmTag(in: userNotes, alarmDate: alarmDate)
        var payload: [String: Any] = [
            "title": title,
            "status": "needsAction"
        ]
        if !finalNotes.isEmpty {
            payload["notes"] = finalNotes
        }
        if let alarmDate {
            payload["due"] = AlarmTimeParser.formatGoogleDueDate(alarmDate)
        }

        let body = try JSONSerialization.data(withJSONObject: payload)
        let data = try await authorizedRequest(url: url, method: "POST", body: body, accessToken: accessToken)
        return try JSONDecoder().decode(GoogleTaskItem.self, from: data)
    }

    // MARK: - Update Task Title / Notes / Alarm Time

    func updateTask(
        listId: String,
        taskId: String,
        title: String,
        userNotes: String,
        alarmDate: Date?,
        accessToken: String
    ) async throws -> GoogleTaskItem {
        let encodedList = listId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "@default"
        let encodedTask = taskId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? taskId
        let url = URL(string: "\(baseURL)/lists/\(encodedList)/tasks/\(encodedTask)")!

        let finalNotes = AlarmTimeParser.upsertAlarmTag(in: userNotes, alarmDate: alarmDate)
        var payload: [String: Any] = [
            "title": title,
            "notes": finalNotes
        ]
        if let alarmDate {
            payload["due"] = AlarmTimeParser.formatGoogleDueDate(alarmDate)
        } else {
            payload["due"] = NSNull()
        }

        let body = try JSONSerialization.data(withJSONObject: payload)
        let data = try await authorizedRequest(url: url, method: "PATCH", body: body, accessToken: accessToken)
        return try JSONDecoder().decode(GoogleTaskItem.self, from: data)
    }

    // MARK: - Complete / Uncomplete Task

    func setTaskCompleted(
        listId: String,
        taskId: String,
        completed: Bool,
        accessToken: String
    ) async throws -> GoogleTaskItem {
        let encodedList = listId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "@default"
        let encodedTask = taskId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? taskId
        let url = URL(string: "\(baseURL)/lists/\(encodedList)/tasks/\(encodedTask)")!

        var payload: [String: Any] = [
            "status": completed ? "completed" : "needsAction"
        ]
        if !completed {
            payload["completed"] = NSNull()
        }

        let body = try JSONSerialization.data(withJSONObject: payload)
        let data = try await authorizedRequest(url: url, method: "PATCH", body: body, accessToken: accessToken)
        return try JSONDecoder().decode(GoogleTaskItem.self, from: data)
    }

    // MARK: - Delete Task

    func deleteTask(listId: String, taskId: String, accessToken: String) async throws {
        let encodedList = listId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "@default"
        let encodedTask = taskId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? taskId
        let url = URL(string: "\(baseURL)/lists/\(encodedList)/tasks/\(encodedTask)")!
        _ = try await authorizedRequest(url: url, method: "DELETE", accessToken: accessToken)
    }

    // MARK: - Fetch Upcoming Calendar Event Start Times (Across All User Calendars incl. ID Creative Udonthani)

    func fetchCalendarEventStartLookup(accessToken: String, calendar: Calendar = .current) async -> [String: Date] {
        var lookup: [String: Date] = [:]
        guard let listURL = URL(string: "\(calendarBaseURL)/users/me/calendarList?maxResults=50"),
              let listData = try? await authorizedRequest(url: listURL, method: "GET", accessToken: accessToken),
              let calList = try? JSONDecoder().decode(GoogleCalendarListResponse.self, from: listData),
              let calendars = calList.items else {
            return lookup
        }

        let now = Date().addingTimeInterval(-3600)
        let horizon = Date().addingTimeInterval(30 * 24 * 3600)
        let iso = ISO8601DateFormatter()
        let timeMin = iso.string(from: now)
        let timeMax = iso.string(from: horizon)

        for cal in calendars {
            // Skip holiday / birthday read-only public calendars
            if cal.id.contains("#holiday@") || cal.id.contains("#contacts@") { continue }
            guard let encodedCalId = cal.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { continue }
            var comps = URLComponents(string: "\(calendarBaseURL)/calendars/\(encodedCalId)/events")
            comps?.queryItems = [
                URLQueryItem(name: "timeMin", value: timeMin),
                URLQueryItem(name: "timeMax", value: timeMax),
                URLQueryItem(name: "singleEvents", value: "true"),
                URLQueryItem(name: "maxResults", value: "150")
            ]
            guard let eventsURL = comps?.url,
                  let eventsData = try? await authorizedRequest(url: eventsURL, method: "GET", accessToken: accessToken),
                  let decoded = try? JSONDecoder().decode(GoogleCalendarEventsResponse.self, from: eventsData),
                  let events = decoded.items else {
                continue
            }

            for ev in events {
                guard let summary = ev.summary,
                      let dtString = ev.start?.dateTime,
                      let startDate = AlarmTimeParser.parseISO8601Date(dtString) else {
                    continue
                }
                let dc = calendar.dateComponents([.year, .month, .day], from: startDate)
                let dayKey = String(format: "%04d-%02d-%02d", dc.year ?? 0, dc.month ?? 0, dc.day ?? 0)
                let normTitle = AlarmTimeParser.normalizeTitle(summary)
                if !normTitle.isEmpty {
                    lookup["\(dayKey)|\(normTitle)"] = startDate
                }
            }
        }

        return lookup
    }

    // MARK: - HTTP Helper

    private func authorizedRequest(
        url: URL,
        method: String,
        body: Data? = nil,
        accessToken: String
    ) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = body
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        }

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            return data
        }
        guard (200...299).contains(http.statusCode) else {
            let text = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw GoogleTasksAPIError.httpError(http.statusCode, text)
        }
        return data
    }
}
