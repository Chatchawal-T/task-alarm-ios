import Foundation
import BackgroundTasks
import SwiftUI

@MainActor
final class SyncCoordinator: ObservableObject {
    static let shared = SyncCoordinator()
    static let bgTaskIdentifier = "com.idcreative.taskalarm.refresh"

    @Published var taskLists: [GoogleTaskList] = []
    @Published var selectedListId: String {
        didSet { UserDefaults.standard.set(selectedListId, forKey: "selected_google_tasklist_id") }
    }
    @Published var tasks: [AlarmTask] = []
    @Published var isSyncing: Bool = false
    @Published var lastSyncDate: Date?
    @Published var statusBannerMessage: String?
    @Published var errorMessage: String?

    // Preferences
    @Published var useDefaultMorningForDateOnly: Bool {
        didSet { UserDefaults.standard.set(useDefaultMorningForDateOnly, forKey: "pref_default_morning_0900") }
    }
    @Published var useCustomSirenSound: Bool {
        didSet { UserDefaults.standard.set(useCustomSirenSound, forKey: "pref_custom_siren_sound") }
    }
    @Published var enableBackupCascade: Bool {
        didSet { UserDefaults.standard.set(enableBackupCascade, forKey: "pref_backup_cascade") }
    }
    @Published var matchCalendarEvents: Bool {
        didSet { UserDefaults.standard.set(matchCalendarEvents, forKey: "pref_match_calendar_events") }
    }

    let auth = GoogleAuthManager.shared
    let alarmEngine = AlarmEngine.shared
    private let api = GoogleTasksService.shared

    private init() {
        self.selectedListId = UserDefaults.standard.string(forKey: "selected_google_tasklist_id") ?? "@default"
        if UserDefaults.standard.object(forKey: "pref_default_morning_0900") == nil {
            self.useDefaultMorningForDateOnly = true
        } else {
            self.useDefaultMorningForDateOnly = UserDefaults.standard.bool(forKey: "pref_default_morning_0900")
        }
        self.useCustomSirenSound = UserDefaults.standard.bool(forKey: "pref_custom_siren_sound")
        if UserDefaults.standard.object(forKey: "pref_backup_cascade") == nil {
            self.enableBackupCascade = true
        } else {
            self.enableBackupCascade = UserDefaults.standard.bool(forKey: "pref_backup_cascade")
        }
        if UserDefaults.standard.object(forKey: "pref_match_calendar_events") == nil {
            self.matchCalendarEvents = true
        } else {
            self.matchCalendarEvents = UserDefaults.standard.bool(forKey: "pref_match_calendar_events")
        }
        if let ts = UserDefaults.standard.object(forKey: "last_sync_timestamp") as? Double {
            self.lastSyncDate = Date(timeIntervalSince1970: ts)
        }
    }

    // MARK: - Full Two-Way Sync + Alarm Scheduling

    @discardableResult
    func syncNow(silent: Bool = false) async -> Int {
        guard auth.isSignedIn else {
            if !silent {
                errorMessage = "กรุณาเชื่อมต่อบัญชี Google ในหน้าตั้งค่าก่อนครับ"
            }
            return 0
        }
        guard !isSyncing else { return alarmEngine.activeRecords.count }

        isSyncing = true
        if !silent { errorMessage = nil }
        defer { isSyncing = false }

        await alarmEngine.refreshPermissionStates()

        do {
            let token = try await auth.validAccessToken()

            // 1. Fetch task lists
            if let lists = try? await api.fetchTaskLists(accessToken: token), !lists.isEmpty {
                self.taskLists = lists
                if selectedListId != "@default" && !lists.contains(where: { $0.id == selectedListId }) {
                    self.selectedListId = lists.first?.id ?? "@default"
                }
            }

            // 2. Fetch tasks in selected list (My Tasks by default)
            let rawTasks = try await api.fetchTasks(listId: selectedListId, includeCompleted: true, accessToken: token)

            // 3. Fetch upcoming Google Calendar event times (incl. ID Creative Udonthani) if enabled
            let calendarLookup: [String: Date] = matchCalendarEvents
                ? await api.fetchCalendarEventStartLookup(accessToken: token)
                : [:]

            // 4. Resolve exact alarm dates
            var resolvedTuples: [(raw: GoogleTaskItem, date: Date?, source: AlarmTimeSource, dueDay: DateComponents?)] = []
            for item in rawTasks {
                let res = AlarmTimeParser.resolveAlarm(
                    for: item,
                    calendarEventsByDayAndTitle: calendarLookup,
                    useDefaultMorningForDateOnly: useDefaultMorningForDateOnly
                )
                resolvedTuples.append((item, res.date, res.source, res.dueDay))
            }

            // 5. Reconcile with iPhone AlarmKit / Siren Engine
            await alarmEngine.reconcileAlarms(
                tasks: resolvedTuples.map { ($0.raw.id, $0.raw.title, $0.date, $0.raw.isCompleted) },
                useCustomSiren: useCustomSirenSound,
                enableBackupCascade: enableBackupCascade
            )

            let activeIds = Set(alarmEngine.activeRecords.keys)
            let mappedTasks: [AlarmTask] = resolvedTuples.map { entry in
                AlarmTask(
                    raw: entry.raw,
                    dueCalendarDay: entry.dueDay,
                    alarmDate: entry.date,
                    timeSource: entry.source,
                    isScheduledInSystem: activeIds.contains(entry.raw.id)
                )
            }

            self.tasks = Self.sortTasks(mappedTasks)
            let now = Date()
            self.lastSyncDate = now
            UserDefaults.standard.set(now.timeIntervalSince1970, forKey: "last_sync_timestamp")

            scheduleNextBackgroundRefresh()
            return activeIds.count
        } catch {
            if !silent {
                self.errorMessage = error.localizedDescription
            }
            return alarmEngine.activeRecords.count
        }
    }

    // MARK: - Task Mutations (Synced Directly to Google Tasks)

    func addNewTask(title: String, notes: String, hasAlarm: Bool, alarmDate: Date) async {
        do {
            let token = try await auth.validAccessToken()
            _ = try await api.createTask(
                listId: selectedListId,
                title: title,
                userNotes: notes,
                alarmDate: hasAlarm ? alarmDate : nil,
                accessToken: token
            )
            await syncNow()
            statusBannerMessage = hasAlarm
                ? "เพิ่มงานใน Google Tasks และตั้งปลุกเรียบร้อยครับ"
                : "เพิ่มงานใน Google Tasks เรียบร้อยครับ"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func updateExistingTask(task: AlarmTask, title: String, notes: String, hasAlarm: Bool, alarmDate: Date) async {
        do {
            let token = try await auth.validAccessToken()
            _ = try await api.updateTask(
                listId: selectedListId,
                taskId: task.id,
                title: title,
                userNotes: notes,
                alarmDate: hasAlarm ? alarmDate : nil,
                accessToken: token
            )
            await syncNow()
            statusBannerMessage = "อัปเดตงานและเวลาปลุกแล้วครับ"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func toggleCompleted(_ task: AlarmTask) async {
        let targetState = !task.isCompleted
        do {
            let token = try await auth.validAccessToken()
            _ = try await api.setTaskCompleted(
                listId: selectedListId,
                taskId: task.id,
                completed: targetState,
                accessToken: token
            )
            if targetState {
                await alarmEngine.cancelSingleTaskAlarm(taskId: task.id)
            }
            await syncNow(silent: true)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteTask(_ task: AlarmTask) async {
        do {
            let token = try await auth.validAccessToken()
            try await api.deleteTask(listId: selectedListId, taskId: task.id, accessToken: token)
            await alarmEngine.cancelSingleTaskAlarm(taskId: task.id)
            await syncNow(silent: true)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Background Refresh Scheduling

    func scheduleNextBackgroundRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: Self.bgTaskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    // MARK: - Sorting

    private static func sortTasks(_ items: [AlarmTask]) -> [AlarmTask] {
        items.sorted { a, b in
            if a.isCompleted != b.isCompleted {
                return !a.isCompleted
            }
            switch (a.alarmDate, b.alarmDate) {
            case let (da?, db?):
                if da != db { return da < db }
                return a.title < b.title
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return a.title < b.title
            }
        }
    }
}
