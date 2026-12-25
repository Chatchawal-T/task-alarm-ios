import Foundation
import UserNotifications
import CryptoKit

struct ScheduledAlarmRecord: Codable, Hashable {
    let taskId: String
    let taskTitle: String
    let alarmUUID: UUID
    let fireDate: Date
    let usedNativeAlarmKit: Bool
}

@MainActor
final class AlarmEngine: ObservableObject {
    static let shared = AlarmEngine()

    private let registryKey = "taskalarm_scheduled_registry_v1"

    @Published private(set) var nativeAlarmKitAuthorized: Bool = false
    @Published private(set) var notificationsAuthorized: Bool = false
    @Published private(set) var activeRecords: [String: ScheduledAlarmRecord] = [:]

    var isNativeAlarmKitActive: Bool {
        if #available(iOS 26.0, *) {
            return AlarmKitBridge.isSupportedBySDK && nativeAlarmKitAuthorized
        }
        return false
    }

    var engineStatusLabel: String {
        if isNativeAlarmKitActive {
            return "AlarmKit นาฬิกาปลุกเต็มจอ (ดังทะลุโหมดปิดเสียง/ห้ามรบกวน)"
        } else if notificationsAuthorized {
            return "โหมดเสียงไซเรนแจ้งเตือนต่อเนื่อง 5 รอบ"
        } else {
            return "รออนุญาตสิทธิ์เสียงปลุก"
        }
    }

    private init() {
        loadRegistry()
    }

    // MARK: - Permissions

    func requestAllPermissions() async {
        // 1. UserNotifications (for backup cascade & iOS < 26 fallback)
        let center = UNUserNotificationCenter.current()
        if let granted = try? await center.requestAuthorization(options: [.alert, .sound, .badge]) {
            self.notificationsAuthorized = granted
        } else {
            let settings = await center.notificationSettings()
            self.notificationsAuthorized = (settings.authorizationStatus == .authorized)
        }

        // 2. Native iOS 26+ AlarmKit (True Loud System Alarm)
        if #available(iOS 26.0, *), AlarmKitBridge.isSupportedBySDK {
            let ok = await AlarmKitBridge.requestAuthorization()
            self.nativeAlarmKitAuthorized = ok
        }
    }

    func refreshPermissionStates() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        self.notificationsAuthorized = (settings.authorizationStatus == .authorized)
        if #available(iOS 26.0, *), AlarmKitBridge.isSupportedBySDK {
            self.nativeAlarmKitAuthorized = AlarmKitBridge.isAuthorized()
        }
    }

    // MARK: - Reconcile All Google Tasks with iPhone System Alarms

    func reconcileAlarms(
        tasks: [(id: String, title: String, alarmDate: Date?, isCompleted: Bool)],
        useCustomSiren: Bool,
        enableBackupCascade: Bool
    ) async {
        let now = Date()
        var nextRecords: [String: ScheduledAlarmRecord] = [:]
        let incomingIds = Set(tasks.map { $0.id })

        // 1. Cancel alarms for tasks removed from Google Tasks
        for (oldTaskId, oldRecord) in activeRecords where !incomingIds.contains(oldTaskId) {
            await cancelRecord(oldRecord)
        }

        // 2. Schedule or update upcoming uncompleted tasks
        for item in tasks {
            guard !item.isCompleted,
                  let fireDate = item.alarmDate,
                  fireDate.timeIntervalSince(now) > 5 else {
                // Completed, no alarm time, or already in the past -> cancel if previously scheduled
                if let existing = activeRecords[item.id] {
                    await cancelRecord(existing)
                }
                continue
            }

            let targetUUID = Self.deterministicUUID(taskId: item.id, fireDate: fireDate)

            // Skip re-scheduling if identical UUID + title already active
            if let existing = activeRecords[item.id],
               existing.alarmUUID == targetUUID,
               existing.taskTitle == item.title,
               existing.usedNativeAlarmKit == isNativeAlarmKitActive {
                nextRecords[item.id] = existing
                continue
            }

            // Cancel outdated schedule for this task if time changed
            if let existing = activeRecords[item.id] {
                await cancelRecord(existing)
            }

            var usedAlarmKit = false
            if #available(iOS 26.0, *), isNativeAlarmKitActive {
                do {
                    try await AlarmKitBridge.scheduleFixedAlarm(
                        id: targetUUID,
                        title: item.title,
                        fireDate: fireDate,
                        useCustomSiren: useCustomSiren
                    )
                    usedAlarmKit = true
                } catch {
                    usedAlarmKit = false
                }
            }

            // Schedule loud siren notification cascade either as fallback or optional backup
            if !usedAlarmKit || enableBackupCascade {
                await scheduleSirenCascade(
                    taskId: item.id,
                    title: item.title,
                    fireDate: fireDate,
                    repeatCount: usedAlarmKit ? 2 : 5
                )
            }

            nextRecords[item.id] = ScheduledAlarmRecord(
                taskId: item.id,
                taskTitle: item.title,
                alarmUUID: targetUUID,
                fireDate: fireDate,
                usedNativeAlarmKit: usedAlarmKit
            )
        }

        self.activeRecords = nextRecords
        saveRegistry()
    }

    func cancelSingleTaskAlarm(taskId: String) async {
        guard let record = activeRecords[taskId] else { return }
        await cancelRecord(record)
        activeRecords.removeValue(forKey: taskId)
        saveRegistry()
    }

    func cancelEverything() async {
        if #available(iOS 26.0, *), AlarmKitBridge.isSupportedBySDK {
            AlarmKitBridge.cancelAllAlarms()
        }
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
        activeRecords.removeAll()
        saveRegistry()
    }

    // MARK: - 10-Second Loud Alarm Test

    func triggerTestAlarm(secondsFromNow: TimeInterval = 10, useCustomSiren: Bool) async -> String {
        await requestAllPermissions()
        let fireDate = Date().addingTimeInterval(secondsFromNow)
        let testId = UUID()
        let title = "ทดสอบเสียงปลุกดัง Google Tasks"

        if #available(iOS 26.0, *), isNativeAlarmKitActive {
            do {
                try await AlarmKitBridge.scheduleFixedAlarm(
                    id: testId,
                    title: title,
                    fireDate: fireDate,
                    useCustomSiren: useCustomSiren
                )
                return "ตั้งปลุกทดสอบด้วย AlarmKit แล้ว! ล็อกหน้าจอและเปิดโหมดปิดเสียงรอได้เลย อีก \(Int(secondsFromNow)) วินาทีจะดังเต็มจอครับ"
            } catch {
                // Fall through to notification siren
            }
        }

        await scheduleSirenCascade(
            taskId: "test_alarm",
            title: title,
            fireDate: fireDate,
            repeatCount: 2
        )
        return "ตั้งเตือนไซเรนทดสอบแล้ว! ล็อกหน้าจอรออีก \(Int(secondsFromNow)) วินาทีครับ"
    }

    // MARK: - Private Helpers

    private func cancelRecord(_ record: ScheduledAlarmRecord) async {
        if #available(iOS 26.0, *), AlarmKitBridge.isSupportedBySDK {
            AlarmKitBridge.cancelAlarm(id: record.alarmUUID)
        }
        let ids = (0..<6).map { "taskalarm.\(record.taskId).\($0)" }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
    }

    private func scheduleSirenCascade(
        taskId: String,
        title: String,
        fireDate: Date,
        repeatCount: Int
    ) async {
        guard notificationsAuthorized else { return }
        let center = UNUserNotificationCenter.current()
        let oldIds = (0..<6).map { "taskalarm.\(taskId).\($0)" }
        center.removePendingNotificationRequests(withIdentifiers: oldIds)

        for idx in 0..<max(1, min(repeatCount, 5)) {
            let offsetDate = fireDate.addingTimeInterval(TimeInterval(idx * 30))
            guard offsetDate > Date() else { continue }

            let content = UNMutableNotificationContent()
            content.title = idx == 0 ? "⏰ ถึงเวลางาน: \(title)" : "🔔 เตือนซ้ำ (\(idx + 1)): \(title)"
            content.body = "งานจาก Google Tasks ถึงกำหนดแล้ว แตะเพื่อเปิดหรือติ๊กเสร็จ"
            content.sound = UNNotificationSound(named: UNNotificationSoundName("loud_alarm.wav"))
            content.interruptionLevel = .timeSensitive
            content.userInfo = ["taskId": taskId]

            let comps = Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute, .second],
                from: offsetDate
            )
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            let req = UNNotificationRequest(
                identifier: "taskalarm.\(taskId).\(idx)",
                content: content,
                trigger: trigger
            )
            try? await center.add(req)
        }
    }

    static func deterministicUUID(taskId: String, fireDate: Date) -> UUID {
        let stamp = Int(fireDate.timeIntervalSince1970)
        let digest = Array(SHA256.hash(data: Data("\(taskId)|\(stamp)".utf8)))
        var b: uuid_t = (
            digest[0], digest[1], digest[2], digest[3],
            digest[4], digest[5], digest[6], digest[7],
            digest[8], digest[9], digest[10], digest[11],
            digest[12], digest[13], digest[14], digest[15]
        )
        // Set RFC 4122 version 5 & variant bits
        b.6 = (b.6 & 0x0F) | 0x50
        b.8 = (b.8 & 0x3F) | 0x80
        return UUID(uuid: b)
    }

    private func loadRegistry() {
        guard let data = UserDefaults.standard.data(forKey: registryKey),
              let decoded = try? JSONDecoder().decode([String: ScheduledAlarmRecord].self, from: data) else {
            return
        }
        self.activeRecords = decoded
    }

    private func saveRegistry() {
        guard let data = try? JSONEncoder().encode(activeRecords) else { return }
        UserDefaults.standard.set(data, forKey: registryKey)
    }
}
